# Architecture du serveur

[Accueil](../README.md) · [Documentation](../README.md#documentation-technique) · [Études de cas](../README.md#études-de-cas) · [Configurations](../configs/README.md)

Sur mon ancien serveur OpenMediaVault, le stockage et les applications partageaient le même environnement. En préparant la migration, j’avais deux contraintes principales. Je voulais que TrueNAS puisse lire les informations de santé de mon disque et que Jellyfin puisse utiliser l’unique circuit graphique de la machine.

J’ai choisi Proxmox VE pour pouvoir attribuer ces deux périphériques à des VM différentes. Je peux aussi réinstaller une VM applicative sans avoir à refaire la configuration de TrueNAS.

## Répartition des traitements entre CPU et GPU

J’ai choisi le Core Ultra 5 250K Plus principalement pour ses 18 cœurs et son circuit graphique intégré. Les 18 cœurs me laissent de la marge pour faire tourner plusieurs VM en même temps, même sous charge. Le circuit graphique prend en charge Quick Sync, que j’utilise pour le transcodage vidéo dans la VM dédiée à Jellyfin.

Comme j’ai choisi d’attribuer ce circuit graphique à une seule VM, Immich réalise tous ses traitements sur le CPU, y compris lors des gros imports. Le processeur est ainsi partagé entre toutes les machines, tandis que l’accélération matérielle reste entièrement réservée à Jellyfin.

## Configuration matérielle

| Composant | Mon installation | Usage |
|---|---|---|
| Carte mère | B860M Pro RS | Connexion SATA du disque principal |
| Processeur | Intel Core Ultra 5 250K Plus | VM et traitements sur CPU |
| Circuit graphique intégré | Intel Quick Sync | Transcodage vidéo dans la VM média |
| Mémoire | 32 Go | Partagée entre Proxmox et les VM |
| SSD NVMe | WD Blue SN570 de 1 To à l’installation | Proxmox et disques virtuels locaux sur LVM-Thin |
| Disque SATA | Toshiba MG07 de 14 To | Pool ZFS de TrueNAS |
| Disque USB | 2 To, formaté en XFS | Dépôt de sauvegarde Kopia |
| Réseau | Une interface Ethernet 2,5 Gbit/s | Liaison physique au réseau domestique |

```mermaid
flowchart TB
    P["Proxmox VE"]
    P --> NAS["VM TrueNAS SCALE"]
    P --> MED["VM Debian média"]
    P --> BK["VM Debian de sauvegarde"]
    P --> O["Six autres VM Debian"]
    NAS -->|Contrôleur SATA attribué à la VM| HDD["Disque de données"]
    MED -->|Accès PCI direct| GPU["GPU Intel intégré"]
    BK -->|Disque présenté à la VM| USB["Disque USB"]
```

Je garde les systèmes des VM sur les disques virtuels du SSD. Ainsi, je peux démarrer TrueNAS avant les applications qui utilisent ses partages sans que le démarrage du NAS dépende lui-même de ces partages.

## Répartition des services entre les VM

Je sépare les applications dès qu’elles ont des besoins matériels, des accès aux données ou des cycles de maintenance différents. Pour les applications conteneurisées, je regroupe les différents composants d’un même service dans un fichier Docker Compose. Voici la répartition des neuf VM actives :

| Fonction | VM actives | Ce que j’y fais tourner |
|---|---:|---|
| Stockage | 1 | TrueNAS SCALE, ZFS, NFS et SMB |
| Applications | 4 | Gestion de fichiers avec FileBrowser Quantum, photos avec Immich, vidéo avec Jellyfin et services internes |
| Identité | 1 | Authentik, sa base de données et ses composants d’intégration |
| Traitement des requêtes et des journaux | 1 | SWAG, CrowdSec et rsyslog |
| Administration | 1 | Bastion SSH |
| Sauvegarde | 1 | Kopia installé directement sur Debian |

Je regroupe toutefois les conteneurs qui forment une même application. La VM photo héberge ainsi le serveur Immich, le traitement des images, le cache et PostgreSQL. Je peux mettre à jour tout cet ensemble sans impacter les autres VM.

Ce cloisonnement a un coût en mémoire. Avec les 16 Go de départ, je devais serrer certaines allocations et j’ai même envisagé d’ajouter un second serveur pour les photos. J’ai finalement préféré rester sur une seule machine et passer à 32 Go de RAM.

### Modèle Debian 13 et initialisation avec cloud-init

Plutôt que de réinstaller Debian à la main à chaque nouveau service, j’ai préparé un modèle Debian 13 avec *cloud-init*, un outil qui applique les paramètres propres à la machine dès son premier démarrage. Depuis Proxmox, je clone ce modèle, j’ajuste les ressources et j’injecte ma clé publique SSH. Je pars ainsi à chaque fois d’une base propre et identique, sans traîner les données ou la configuration d’une autre VM (le modèle reste éteint et ne compte pas dans les neuf VM actives).

Une fois la machine démarrée, je configure ses interfaces avec `systemd-networkd` et je l’intègre à mon [organisation d’administration](administration.md). Selon son rôle, je la raccorde aux [réseaux privés](reseau.md) qui lui permettent de joindre TrueNAS, le bastion ou les autres VM. Je prépare ensuite les montages nécessaires (NFS ou GPU) et je l’ajoute à l’inventaire Ansible.

## Attribution du contrôleur SATA à TrueNAS

Lors de mon premier essai, j’ai présenté le disque de 14 To à TrueNAS par son identifiant côté Proxmox. Dans la VM, `smartctl` indiquait un disque QEMU et les informations SMART étaient indisponibles. J’avais bien la capacité attendue, mais je ne pouvais pas suivre directement la santé du disque depuis le NAS.

J’ai vérifié que le contrôleur SATA était dans un groupe IOMMU séparé. Ce regroupement indique quels périphériques je peux isoler du reste de la machine pour les confier à une VM. J’ai ensuite attribué le contrôleur complet à TrueNAS par *PCI passthrough*, ce qui m’a évité d’acheter une carte HBA dédiée, une carte d’extension qui m’aurait fourni un contrôleur supplémentaire pour les disques. Après ce changement, `smartctl` a reconnu le modèle Toshiba et j’ai pu consulter ses compteurs et sa température.

Ce choix a une conséquence pour les futurs ajouts de disques. Tout disque branché sur ce contrôleur sera géré par TrueNAS. Le SSD NVMe qui héberge Proxmox utilise une autre connexion.

### Répartition des données entre les VM et le NAS

Je garde les systèmes des VM et les bases de données applicatives sur leurs disques virtuels locaux, et je monte les gros répertoires de fichiers depuis TrueNAS en NFS. Depuis les postes du réseau domestique, j’accède aux partages en SMB.

Pour Immich par exemple, PostgreSQL tourne sur le disque local de la VM, mais l’application voit aussi un dossier sur le NAS où elle dépose un export SQL de la base. Un instantané ZFS peut donc sauvegarder un export déjà écrit, sans pour autant capturer directement la base en cours d’utilisation. Je détaille ce mécanisme dans [ce que je peux récupérer](sauvegardes.md#base-postgresql-et-exports-sql-dimmich).

## Accès au GPU dans la VM Jellyfin

Proxmox transmet le GPU à la VM, puis le pilote Debian crée un périphérique que Docker monte dans le conteneur. En creusant des démarrages aléatoires, j’ai appris à distinguer trois états au boot : le périphérique peut être encore absent, présent mais avec des droits provisoires, ou réellement utilisable par le groupe de rendu.

J’ai donc ajouté une vérification des droits avant le lancement de Docker. Sur cette VM dédiée au transcodage, je préfère que Docker reste bloqué si le GPU n’est pas prêt plutôt que de démarrer dans un état dégradé. J’ai depuis vérifié le fonctionnement sur plusieurs redémarrages. Je détaille les deux incidents et la mise en place de ce contrôle dans l’[étude de cas sur le démarrage de Jellyfin](etudes-de-cas/demarrage-gpu-jellyfin.md).

## Dépendances et points de défaillance

J’ai testé un redémarrage complet de la machine avec l’ordre de démarrage configuré dans Proxmox. Deux dépendances restent importantes au quotidien.

- Les applications qui montent des fichiers en NFS dépendent de la disponibilité de TrueNAS. Un démarrage de VM réussi ne garantit pas que sa bibliothèque est lisible.
- Toutes les VM partagent le même hôte physique et le pool ZFS repose sur un seul disque. Une panne de l’hôte interrompt tous les services. Une panne du disque peut emporter les données et leurs instantanés locaux.
