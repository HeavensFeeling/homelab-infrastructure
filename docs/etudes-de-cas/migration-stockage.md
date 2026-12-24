# Migration du stockage et réorganisation des datasets ZFS

[Accueil](../../README.md) · [Documentation](../../README.md#documentation-technique) · [Études de cas](../../README.md#études-de-cas) · [Configurations](../../configs/README.md) · [Stockage](../stockage.md)

En quittant OpenMediaVault pour TrueNAS, je voulais conserver mes bibliothèques et les chemins déjà utilisés par les applications. Je devais aussi décider comment donner accès au disque physique à TrueNAS et comment organiser les données dans ZFS sans interrompre les services pendant toute la migration.

## Attribution du disque physique à TrueNAS

J’avais envisagé d’installer TrueNAS directement sur le serveur. Comme je voulais aussi attribuer l’unique GPU à une VM média, j’ai finalement installé Proxmox sur le SSD NVMe et virtualisé TrueNAS. Il restait à décider comment lui donner accès au disque SATA de 14 To.

Lors de mon premier essai, j’ai utilisé l’identifiant stable du disque physique pour l’attacher à la VM. La capacité était correcte, mais quand j’ai lancé `smartctl` dans TrueNAS, je n’ai pas retrouvé les informations de santé du disque.

| Ce que voyait TrueNAS | Disque présenté par QEMU | Contrôleur SATA attribué à la VM |
|---|---|---|
| Modèle | Disque virtuel QEMU | Toshiba MG07 |
| Informations SMART | Indisponibles | Disponibles et activées |
| État de santé | Impossible à lire par cette méthode | Test global réussi lors du contrôle |

Avant de retenir la seconde configuration, j’ai vérifié que le contrôleur était dans un groupe IOMMU séparé, ce qui me permettait de l’isoler du reste du matériel pour le confier à TrueNAS. Je peux ainsi suivre la santé du disque depuis la VM, mais je dois garder en tête que tout autre disque branché sur ce contrôleur lui sera aussi attribué (ce qui n’est pas pour me déplaire).

## Transfert initial des données vers TrueNAS

À cette étape, le serveur disposait de 16 Go de RAM. Pour récupérer les médias depuis un ancien disque USB, j’ai utilisé mon poste Linux plutôt que de démarrer une VM supplémentaire pour le transfert. J’y ai monté le partage SMB du NAS et lancé `rsync` depuis le disque source.

Avec cet outil, je pouvais suivre la progression et conserver les fichiers partiellement transférés. J’ai aussi vérifié côté NAS le groupe attribué à un fichier copié, parce que le voir apparaître sur mon poste ne me disait pas encore si le futur service de lecture pourrait y accéder.

## Organisation des bibliothèques en datasets ZFS

Au départ, j’avais créé un dataset ZFS distinct pour chacune des quatre catégories de ma bibliothèque. Contrairement à un simple sous-dossier, un dataset est un **système de fichiers indépendant** : cela permet de lui appliquer ses propres quotas, règles de droits, compressions et instantanés. J’y voyais de la souplesse au début, mais à l’usage, j’appliquais exactement les mêmes réglages aux quatre catégories.

Sur un autre partage, j’avais déjà rencontré une difficulté avec cette organisation. Depuis Debian, le montage NFS du dataset parent affichait le nom du répertoire enfant, mais son contenu paraissait vide. Dans ma configuration, j’avais dû exporter et monter directement le dataset enfant pour retrouver ses fichiers.

Pour les médias, je voulais conserver mes quatre dossiers tout en simplifiant les montages dans mes VM. J’ai donc regroupé l’ensemble dans un seul dataset ZFS contenant quatre dossiers ordinaires, ce qui me permet de monter toute la bibliothèque en une seule fois :

```mermaid
flowchart LR
    subgraph AV["Avant"]
        direction TB
        A["Dataset média"] --> B["Quatre datasets enfants"]
        B --> C["Montages distincts dans la VM"]
    end
    subgraph AP["Après"]
        direction TB
        D["Dataset média"] --> E["Quatre dossiers ordinaires"]
        D --> F["Un montage NFS en lecture seule"]
    end
```
## Stratégie de migration et limitation des interruptions

Arrêter les applications pendant toute la copie aurait entraîné une indisponibilité trop longue. J’ai donc utilisé temporairement davantage d’espace sur le pool ZFS pour effectuer la première copie pendant que les applications fonctionnaient encore.

1. **Copie initiale à chaud :** duplication des données dans un répertoire temporaire du dataset parent, *en dehors* des anciens datasets enfants.
2. **Synchronisation finale :** vérification de cette première copie, arrêt des services concernés, puis relance de la copie pour récupérer uniquement les dernières modifications.
3. **Libération des chemins :** renommage des anciens datasets avec `zfs rename` pour dégager leurs emplacements tout en gardant les originaux intacts.
4. **Remplacement :** déplacement des nouveaux dossiers aux emplacements attendus et test de la bibliothèque avec le nouveau montage NFS.
5. **Nettoyage :** suppression des anciens datasets une fois tout validé.

*Copier d’abord les fichiers dans un dossier temporaire du parent (et non directement dans `/medias/films`) évite de réécrire dans l’ancien dataset enfant tant qu’il occupe encore ce nom.*

Pour la copie, j’ai utilisé `rsync` avec les options suivantes (chemins fictifs) :

```sh
rsync -rltH --no-owner --no-group --no-perms /source/categorie/ /destination/categorie/
```

* La **barre finale (`/`)** sur la source indique que je copie le *contenu* du dossier (et non le dossier lui-même).
* `-rltH` conserve la récursivité (`r`), les liens symboliques (`l`), les dates de modification (`t`) et les liens physiques (`H`).
* `--no-owner --no-group --no-perms` évite d’importer les anciens propriétaires, groupes et permissions, pour les gérer proprement au niveau de la destination.

Depuis le dossier de la bibliothèque, `findmnt -T .` me permet de vérifier quel partage NFS est réellement utilisé. Je contrôle ensuite que le compte de l’application peut toujours ouvrir un fichier.

## Impact de la migration sur les applications

La VM média monte désormais la bibliothèque en lecture seule et la présente au conteneur sous un seul chemin. Même si j’ai supprimé les quatre datasets enfants dans ZFS, je retrouve chacune des catégories sous forme de dossier.

En restaurant les bibliothèques externes d’Immich, j’ai toutefois rencontré le problème inverse. En ajoutant un montage commun, les mêmes photos se sont retrouvées accessibles sous de nouveaux chemins dans le conteneur : comme Immich s’appuie sur le chemin des fichiers pour les indexer, le scan les a considérées comme nouvelles et les a affichées en double. J’ai donc repris la restauration en conservant exactement les chemins déjà connus de l’application.