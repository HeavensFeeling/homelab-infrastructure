# Mon homelab sous Proxmox et Debian

Je suis étudiant en informatique et j’héberge chez moi les fichiers, les photos et les médias que j’utilise au quotidien. Sur mon ancien serveur OpenMediaVault, tous les services partageaient le même environnement. Je me sentais un peu à l’étroit pour faire mes essais. Au moment d’ouvrir des accès depuis Internet, je m’interrogeais aussi sur les conséquences qu’une faille dans une application pourrait avoir sur les autres services hébergés au même endroit.

J’ai donc décidé d’essayer Proxmox pour apprendre à organiser mon serveur autrement. J’ai pu confier le contrôleur SATA à TrueNAS et le circuit graphique Intel à une VM Debian, tout en séparant les applications, l’administration et les sauvegardes. Une bonne partie du travail a ensuite consisté à décider ce que ces machines devaient partager.

**[Architecture du serveur](docs/architecture.md) · [Études de cas](#études-de-cas) · [Configurations](configs/README.md)**

## Architecture générale et choix techniques

```mermaid
flowchart TB
    H["Proxmox VE · 32 Go de RAM"]
    H --> N["TrueNAS SCALE"]
    H --> V["Huit VM Debian"]
    N --> D["Disque SATA · 14 To"]
    V --> A["Applications et identité"]
    A --> S["Immich, Jellyfin, FileBrowser Quantum, Authentik, etc."]
    V --> B["Administration et réseau"]
    V --> K["Sauvegarde avec Kopia"]
    K --> U["Disque USB · 2 To"]

```

J’ai regroupé les rôles de mes neuf VM actives pour qu’on puisse voir à la fois où tournent les différents composants et à quelles VM j’ai rattaché les disques.

| Choix | Pourquoi je l’ai fait | Ce que ça implique |
|---|---|---|
| Intel Core Ultra 5 250K Plus | Avec 18 cœurs, je peux partager les traitements CPU entre les VM même pendant les imports photo, tandis que Quick Sync prend en charge la conversion vidéo. | J’ai réservé le GPU à une seule VM. |
| TrueNAS virtualisé et ZFS | Je gère les fichiers et leurs instantanés au même endroit, avec accès direct aux informations de santé du disque. | Mon pool de données repose sur un seul disque. |
| Debian 13 et Docker Compose | Je clone une base commune avec cloud-init, puis je regroupe les conteneurs d’une application dans sa VM. | Chaque VM prend de la mémoire et demande un suivi des mises à jour. |
| Bridges Linux et routage sur Proxmox | Je choisis quelles VM partagent un réseau sans faire transiter les fichiers par le bastion SSH. | Sur une seule interface physique à 2,5 Gbit/s, je gère aujourd’hui 19 bridges et leurs règles. |

## Documentation technique

| Page | Contenu |
|---|---|
| [Architecture du serveur](docs/architecture.md) | Configuration matérielle, répartition des VM et attribution des périphériques physiques. |
| [Réseau et routage](docs/reseau.md) | Organisation des bridges Linux, adressage, routage IPv4 et isolation des réseaux. |
| [Sécurité et accès depuis Internet](docs/securite.md) | Traitement des requêtes HTTPS, filtrage réseau et détection des comportements suspects. |
| [Authentification avec Authentik](docs/authentification.md) | Gestion des identités, intégration OIDC, LDAPS et Forward Auth. |
| [Stockage et partage des fichiers](docs/stockage.md) | Organisation des datasets ZFS, partages SMB et NFS, gestion des permissions. |
| [Sauvegardes et restauration](docs/sauvegardes.md) | Instantanés ZFS, sauvegardes avec Kopia, tests de restauration et limites actuelles. |
| [Administration des VM Debian](docs/administration.md) | Déploiement des VM, accès SSH et automatisation de la maintenance avec Ansible. |
| [Évolution de l’infrastructure](docs/evolution.md) | Chronologie du projet, alternatives envisagées et évolutions prévues. |

## Études de cas

J’ai regroupé ici cinq situations qui m’ont amené à revoir certains choix techniques ou à approfondir le fonctionnement des outils que j’utilise.

1. [Segmentation et isolation des réseaux sous Proxmox](docs/etudes-de-cas/segmentation-reseau.md). Lors de la réorganisation de mon réseau, j’ai constaté que deux VM raccordées à des bridges distincts pouvaient encore communiquer.
2. [Intégration des événements Authentik à CrowdSec](docs/etudes-de-cas/authentik-crowdsec.md). J’ai cherché à exploiter les événements de connexion d’Authentik pour détecter les tentatives répétées et recevoir une notification en cas de bannissement.
3. [Accès au GPU Intel au démarrage de Jellyfin sous Docker](docs/etudes-de-cas/demarrage-gpu-jellyfin.md). Après certains redémarrages, le transcodage matériel devenait indisponible alors qu’il fonctionnait normalement lors de mes premiers essais.
4. [Migration du stockage et réorganisation des datasets ZFS](docs/etudes-de-cas/migration-stockage.md). Je voulais migrer mes fichiers et revoir leur organisation sans perdre les chemins utilisés par les applications ni interrompre inutilement les services.
5. [Échec du démarrage de Nginx après une mise à jour de SWAG](docs/etudes-de-cas/panne-dns-docker.md). Après une mise à jour, Nginx redémarrait en boucle en signalant une directive Lua inconnue. J’avais déjà rencontré cette erreur quelques mois auparavant.

## Exemples de configuration

Dans le [guide des configurations](configs/README.md), je précise ce que j’ai repris de mon installation, ce que j’ai adapté et ce qui est fictif. J’y ai notamment regroupé les Compose [Authentik](configs/docker/authentik-compose.yaml) et [SWAG avec CrowdSec](configs/docker/swag-crowdsec-compose.yaml), le [parser local](configs/crowdsec/authentik-custom.yaml), le [playbook de mise à jour](configs/ansible/playbooks/update.yml) et le [contrôle du GPU](configs/systemd/wait-for-gpu.sh).

J’ai anonymisé les configurations et gardé privés les noms de domaine, l’adressage réel et les détails de l’exposition des applications sur Internet.

## Utilisation de l’IA

Tout au long du projet, j’ai utilisé l’IA pour discuter de mes choix d’architecture et de sécurité, prendre en main certains outils et explorer différentes pistes de dépannage, notamment pour le démarrage du GPU de Jellyfin. J’ai également créé le parser CrowdSec pour Authentik et la configuration rsyslog avec son aide.

Je m’en suis aussi servi pour organiser mes notes et m'aider à rédiger cette documentation.
