# Sauvegardes et restauration

[Accueil](../README.md) · [Documentation](../README.md#documentation-technique) · [Études de cas](../README.md#études-de-cas) · [Configurations](../configs/README.md)

Si je supprime un fichier par erreur, je peux aller chercher une version précédente dans un instantané ZFS, qui garde l’état des fichiers à un moment donné sur le NAS, ou restaurer une copie depuis le disque USB avec Kopia. Si c’est le disque du NAS qui tombe en panne, il ne me reste que la seconde possibilité, pour les données que j’ai effectivement copiées.

```mermaid
flowchart TD
    D["Données sur TrueNAS"] -->|Tâches périodiques| Z["Instantanés ZFS sur le même disque"]
    D -->|Sources sélectionnées en NFS| K["Kopia dans une VM Debian"]
    K -->|Sauvegarde manuelle| U["Dépôt chiffré sur disque USB"]
    U -->|Restauration testée| R["Dossier temporaire dans la VM"]
```

## Instantanés ZFS et durées de conservation

Dans TrueNAS, j’ai réglé la durée de conservation des instantanés en fonction des données et de la fréquence à laquelle j’en prends.

| Données | Quotidiens | Hebdomadaires | Mensuels |
|---|---:|---:|---:|
| Dossiers personnels | 14 jours | 8 semaines | 12 mois |
| Données Immich sur ZFS | 30 jours | 12 semaines | 12 mois |

Comme chaque personne a son propre dataset, un système de fichiers distinct dans ZFS, j’ai rendu la tâche récursive pour les dossiers personnels. Si je prenais un instantané du parent seul, je laisserais de côté le contenu de tous les datasets enfants.

## Migration de Duplicati vers Kopia

Avec Duplicati, chaque tâche reposait sur une base SQLite locale dont la reconstruction pouvait prendre du temps. J’ai préféré Kopia pour sa rapidité et parce qu’il conserve directement dans le dépôt les informations nécessaires pour retrouver les sauvegardes. Je peux ainsi rattacher le disque à une nouvelle installation avec le mot de passe du dépôt. Je n’ai pas encore testé cette reprise sur une VM entièrement neuve.

Depuis, j’ai supprimé les anciennes sauvegardes Duplicati et je centralise tout dans un seul dépôt Kopia, chiffré et dédupliqué, sur un disque USB de 2 To formaté en XFS. Les sources y sont séparées par dossier personnel pour retrouver facilement ce que je veux restaurer.

Kopia découpe les fichiers en blocs et réutilise ceux qui sont déjà présents dans le dépôt. Deux sauvegardes successives peuvent ainsi présenter une arborescence complète sans recopier tous les fichiers inchangés.

À la création du dépôt, j’avais relevé le réglage `Latest 10`, qui concerne les dix instantanés les plus récents. D’autres critères de conservation étaient également actifs. Je dois encore vérifier la politique actuelle pour chaque source.

### Déploiement du service Kopia

J’ai installé Kopia directement dans Debian avec APT et je le fais tourner sous un compte dédié qui a accès aux montages NFS de la VM. Comme l’interface Web écoute uniquement sur la boucle locale de cette VM, j’y accède depuis mon poste en ouvrant un tunnel SSH qui passe par le bastion.

Dans l’unité systemd, j’ai ajouté une dépendance au montage du disque USB. Voici la directive avec un chemin d’exemple.

```ini
[Unit]
RequiresMountsFor=/exemple/disque-usb
```

Le service démarre automatiquement une fois le disque monté, mais je lance encore les sauvegardes manuellement.

## Tests de restauration

J’ai validé la chaîne de sauvegarde de façon progressive, d’abord sur un dossier de test isolé, puis en restaurant un sous-dossier réel depuis l’interface Web vers un répertoire temporaire de la VM afin de comparer les résultats sans toucher aux données d’origine.

| Élément observé | Résultat de l’essai |
|---|---|
| Fichiers | Présents et complets dans le dossier restauré |
| Dates de modification | Conservées à l’identique |
| Propriétaire et groupe | Réattribués au compte de service Kopia |
| Droits du dossier | Différents de la source |
| ACL d’origine | Non appliquées sur la copie locale |

Lors de cet essai, j’avais désactivé la restauration du propriétaire et utilisé un compte de service aux droits limités. La destination était également un dossier local. Il me reste à vérifier la restauration des ACL directement sur un partage de test, puis à contrôler l’intégrité des fichiers et les droits d’accès depuis un poste du LAN avec les comptes habituels.

## Base PostgreSQL et exports SQL d’Immich

Les données d’Immich sont réparties entre la VM et le NAS, ce qui détermine ce qui est réellement sauvegardé :

| Élément | Emplacement | Sauvegarde |
|---|---|---|
| Base PostgreSQL active | Disque local de la VM | Non capturée par les instantanés du NAS. |
| Photos et vidéos | Dataset Immich et bibliothèques externes sur le NAS | Couverture selon les datasets et les sources de sauvegarde concernés. |
| Export SQL (*dump*) | `UPLOAD_LOCATION/backups` sur le NAS | Conservé par ZFS et copié par Kopia lorsqu’il est présent dans la source au moment de la sauvegarde. |

Immich génère ses exports SQL dans le dossier `backups` sur le NAS. Les instantanés ZFS conservent les exports présents à leur création, tandis que Kopia les copie sur le disque USB lorsque je lance une sauvegarde. Les trois opérations peuvent donc avoir des dates différentes.

Pour reconstruire la photothèque, il me faudrait un export valide, les médias correspondants, les chemins des bibliothèques externes et la configuration Compose. Je dois encore vérifier la date du dernier export exploitable, la sauvegarde des paramètres locaux et la restauration complète depuis Kopia.

## Couverture des sauvegardes et règle 3-2-1

Je prends comme repère trois copies des données, sur deux types de supports, dont une copie hors site. Pour les fichiers copiés par Kopia, je dispose de l’original sur le NAS et d’une copie sur un autre disque dur. Les instantanés ZFS partagent le disque de l’original. Ils ne constituent donc pas une troisième copie indépendante.

Comme le disque USB reste branché au même serveur, je n’ai ni copie déconnectée ni copie hors site. Je ne sauvegarde pas encore la base d’Authentik ni les données locales de FileBrowser, donc même si je récupérais les répertoires partagés, il me manquerait la configuration de ces deux applications.
