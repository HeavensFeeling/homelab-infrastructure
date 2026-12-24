# Accès au GPU Intel au démarrage de Jellyfin sous Docker

[Accueil](../../README.md) · [Documentation](../../README.md#documentation-technique) · [Études de cas](../../README.md#études-de-cas) · [Configurations](../../configs/README.md) · [Architecture](../architecture.md)

Je voulais que Jellyfin puisse utiliser l’accélération matérielle du GPU Intel, y compris après un redémarrage du serveur. J’avais envisagé un conteneur LXC, mais j’ai finalement conservé la même organisation que pour mes autres applications, avec Debian dans une VM et Docker Compose à l’intérieur.

Proxmox devait donc attribuer le GPU à la VM, puis Docker le rendre accessible au conteneur. Le transcodage fonctionnait lors de mes premiers essais, mais j’ai commencé à rencontrer des problèmes après certains redémarrages.

## Fonctionnement initial et symptômes au redémarrage

Dans la VM, le pilote `i915` était chargé et `vainfo` listait les profils vidéo disponibles. J’avais aussi obtenu environ 140 images par seconde sur un essai de transcodage d’une vidéo HEVC 4K vers AV1 avec un débit cible de 20 Mbit/s. Ce test me donnait un point de comparaison pour la suite.

Après un redémarrage, j’ai rencontré deux symptômes que j’ai d’abord eu tendance à confondre.

| Symptôme | Ce que j’ai trouvé |
|---|---|
| Le conteneur reste arrêté avec le code 128. | Docker ne trouve pas `/dev/dri/renderD128` au moment de préparer le conteneur. |
| Le conteneur démarre, mais le transcodage matériel échoue. | Le périphérique existe des deux côtés avec des droits différents. |

## Première tentative de synchronisation au démarrage

Mon premier script attendait que `/dev/dri/renderD128` apparaisse sous forme de périphérique caractère. C’est ce que vérifie le test `[ -c "$DEVICE" ]`. Le service systemd attendait d’abord le démarrage de Docker, puis répétait ce test pendant une minute au maximum. Dès que le fichier était présent, il lançait `docker compose up -d`.

*(Je testais directement le fichier avec `[ -c ]` plutôt que de dépendre de l’unité systemd du périphérique, car celle-ci restait marquée comme inactive sur cette VM alors que le fichier existait déjà.)*

Cette approche posait toutefois deux problèmes :
- **Double gestion du démarrage :** mon service lançait Compose, mais Docker pouvait aussi relancer le conteneur de son côté via la politique `unless-stopped`.
- **Contrôle incomplet :** le script vérifiait seulement que le périphérique *existait*, pas que Jellyfin avait réellement le droit de l’utiliser.

## Comparaison du périphérique dans la VM et le conteneur

Lors du second incident, un simple redémarrage du conteneur suffisait à rétablir le transcodage matériel. Pour comprendre ce qui changeait, j’ai comparé l’état de `/dev/dri/renderD128` des deux côtés pendant que la panne était encore active :

```sh
stat -c '%U %G %a' /dev/dri/renderD128
docker exec jellyfin stat -c '%U %G %a' /dev/dri/renderD128
docker exec jellyfin id
```

Avec `stat`, je récupère le propriétaire (`%U`), le groupe (`%G`) et les permissions numériques (`%a`) du périphérique. La commande `id` me permet ensuite de vérifier les groupes auxquels appartient le compte utilisé dans le conteneur.

| Observation pendant la panne | VM Debian | Conteneur |
|---|---|---|
| Identifiants du périphérique (majeur:mineur) | `226:128` | `226:128` |
| Propriétaire et groupe | `root:render` | `root:root` |
| Permissions (mode) | `660` | `600` |

Les identifiants `226:128` confirment qu’il s’agit bien du même matériel des deux côtés : le problème ne venait donc pas d’un mauvais montage. En revanche, les permissions ne correspondent pas :
- Dans la VM, le périphérique appartient au groupe `render` avec le mode `660`, ce qui permet à un membre de ce groupe d’y accéder.
- Dans le conteneur, il était encore en `root:root` et mode `600` (lecture et écriture réservées à `root` uniquement).

Même si le processus Jellyfin faisait bien partie du groupe `render`, il se voyait donc refuser l’accès au GPU. C’est pour cette raison que `vainfo` (l’outil de test de l’accélération vidéo) échouait dès l’ouverture du périphérique.

### Chronologie de l’initialisation du GPU et de Docker

Sur un démarrage observé dans les journaux, le pilote Intel commençait à s’initialiser alors que Docker était déjà en train de démarrer. L’ancien script validait ensuite la présence du fichier `/dev/dri/renderD128` juste avant de lancer Compose :

```mermaid
sequenceDiagram
    participant D as Docker
    participant G as Pilote Intel / udev
    participant S as Ancien script
    participant J as Jellyfin
    Note over D: Début du démarrage
    Note over G: Initialisation du GPU en cours
    Note over D: Docker prêt
    S->>G: Vérifie si le fichier existe
    G-->>S: Présent (droits non vérifiés)
    S->>D: Lancement de Compose
    D->>J: Démarrage du conteneur
    Note over G,J: udev applique les droits root:render (660) — moment exact inconnu
```

Je pense que Docker préparait le conteneur avant qu’`udev`, le service Linux chargé de gérer les périphériques, ait fini d’attribuer le groupe `render` et les permissions `660`. Cela expliquerait pourquoi un redémarrage manuel du conteneur rétablissait le transcodage. Les journaux ne donnent pas l’instant exact du changement de permissions.

### Nouvelle séquence de démarrage

J’ai finalement déplacé le contrôle dans une surcharge systemd du service Docker. La directive `ExecStartPre` permet d’exécuter mon script avant le démarrage du service. Docker attend ainsi que le périphérique soit présent avec les permissions attendues avant de pouvoir restaurer les conteneurs.

```mermaid
sequenceDiagram
    participant S as systemd
    participant V as Contrôle ExecStartPre
    participant D as Docker
    participant J as Jellyfin
    S->>V: Lancer la vérification
    loop Tant que les droits manquent, pendant une minute au plus
        V->>V: Vérifier le périphérique, le groupe et le mode
    end
    alt Périphérique prêt
        V-->>S: Succès
        S->>D: Démarrer le démon
        D->>J: Restaurer le conteneur précédemment actif
    else Délai dépassé
        V-->>S: Échec
        Note over S,D: Démarrage interrompu pour cette tentative
    end
```

Le script boucle chaque seconde (pendant une minute au maximum) et ne rend la main à Docker que lorsque le fichier existe avec les bons droits :

```sh
# Dans la boucle, vérifier le type avant de lire les droits.
if [ -c "$device" ] && current=$(stat -c '%u:%g:%a' "$device"); then
    # 0 = root, $render_gid = groupe render, 660 = lecture/écriture pour root et render.
    if [ "$current" = "0:$render_gid:660" ]; then
        exit 0
    fi
fi
```

*(Dans ma VM, le GID du groupe était codé en dur ; la version publiée dans [wait-for-gpu.sh](../../configs/systemd/wait-for-gpu.sh) le récupère dynamiquement au démarrage, et le nom du script a été raccourci dans [docker-override.conf](../../configs/systemd/docker-override.conf).)*

Une fois les droits confirmés, Docker démarre normalement et restaure Jellyfin, ce qui m’a permis de désactiver l’ancien service Compose.

Si le GPU reste indisponible après une minute, le script échoue et bloque le démarrage de Docker. J’accepte cette dépendance sur une VM dédiée à la vidéo, mais elle serait gênante sur une VM hébergeant d’autres applications.

## Vérification du redémarrage automatique de Jellyfin

Sur un premier redémarrage après la modification Docker répondait bien mais Jellyfin était resté arrêté. L’ancien service systemd contenait une instruction `ExecStop` qui lançait `docker compose stop` : le désactiver au démarrage (`disable`) ne l’empêchait pas de rester actif jusqu’à l’extinction de la VM. Il a donc pu arrêter explicitement le conteneur, un état que Docker respecte avec la politique `unless-stopped`. Sans les journaux de cet arrêt, cela reste toutefois une hypothèse.

J’ai depuis validé le correctif sur plusieurs redémarrages. En cas de nouvelle panne, je garde trois contrôles distincts :

- **Reprise automatique :** Docker a-t-il démarré et relancé le conteneur (pas d’échec du script `ExecStartPre` ni d’erreur 128) ?
- **Accès au périphérique :** le processus Jellyfin peut-il ouvrir `/dev/dri/renderD128` avec ses droits habituels ?
- **Transcodage réel :** une vidéo nécessitant une conversion utilise-t-elle effectivement l’accélération matérielle ?