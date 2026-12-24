# Exemples de configuration

[Accueil](../README.md) · [Documentation](../README.md#documentation-technique) · [Études de cas](../README.md#études-de-cas)

Ces fichiers sont adaptés de mon installation et anonymisés. J’ai entièrement reconstruit les deux exemples réseau avec un adressage fictif.

Les exemples utilisent trois plages privées fictives (`10.41.0.0/24`, `10.42.0.0/24`, `10.43.0.0/24`) ainsi que des domaines en `.invalid`. Les alias SSH reprennent les rôles des VM.

## Déploiement avec Docker Compose

| Fichier | Rôle |
|---|---|
| [authentik-compose.yaml](docker/authentik-compose.yaml) | PostgreSQL, serveur Authentik, worker et outposts LDAP et proxy. |
| [swag-crowdsec-compose.yaml](docker/swag-crowdsec-compose.yaml) | Proxy HTTPS, certificats et intégration de CrowdSec. |
| [app.subdomain.conf.example](swag/app.subdomain.conf.example) | Hôte virtuel SWAG avec destination fictive et en-têtes HTTP. |

[Authentification avec Authentik](../docs/authentification.md) · [Sécurité et accès depuis Internet](../docs/securite.md) · [Échec du démarrage de Nginx après une mise à jour de SWAG](../docs/etudes-de-cas/panne-dns-docker.md)

## Maintenance des VM Debian avec Ansible

| Fichier | Rôle |
|---|---|
| [inventory.example.yml](ansible/inventory.example.yml) | Inventaire des VM avec le bastion dans un groupe séparé. |
| [update.yml](ansible/playbooks/update.yml) | Mise à jour des paquets, une VM à la fois. |
| [reboot-required.yml](ansible/playbooks/reboot-required.yml) | Redémarrage des seules VM qui le demandent. |

[Administration des VM Debian](../docs/administration.md)

## Collecte et analyse des événements Authentik

| Fichier | Rôle |
|---|---|
| [10-remote-authentik.conf](rsyslog/10-remote-authentik.conf) | Réception Syslog et extraction du message JSON. |
| [acquis.example.yaml](crowdsec/acquis.example.yaml) | Déclaration du journal Authentik dans CrowdSec. |
| [authentik-custom.yaml](crowdsec/authentik-custom.yaml) | Extraction de l’adresse cliente, de l’identifiant et du type d’échec. |
| [profile.example.yaml](crowdsec/profile.example.yaml) | Bannissement d’une adresse individuelle et notification Discord. |

[Intégration des événements Authentik à CrowdSec](../docs/etudes-de-cas/authentik-crowdsec.md)

## Configuration des interfaces réseau sous Proxmox et Debian

| Fichier | Rôle |
|---|---|
| [interfaces.example](network/interfaces.example) | Bridge privé et sortie IPv4 avec NAT sur Proxmox. |
| [20-private.network](network/20-private.network) | Adressage de la carte privée sous Debian avec systemd-networkd. |

[Segmentation et isolation des réseaux sous Proxmox](../docs/etudes-de-cas/segmentation-reseau.md)

## Gestion du démarrage de Docker avec systemd

| Fichier | Rôle |
|---|---|
| [wait-for-gpu.sh](systemd/wait-for-gpu.sh) | Vérification de la présence du GPU et de ses permissions. |
| [docker-override.conf](systemd/docker-override.conf) | Exécution du contrôle avant le démarrage de Docker. |

[Accès au GPU Intel au démarrage de Jellyfin sous Docker](../docs/etudes-de-cas/demarrage-gpu-jellyfin.md)