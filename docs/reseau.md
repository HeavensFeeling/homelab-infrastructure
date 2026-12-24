# Réseau et routage

[Accueil](../README.md) · [Documentation](../README.md#documentation-technique) · [Études de cas](../README.md#études-de-cas) · [Configurations](../configs/README.md)

Mon serveur ne dispose que d’une seule prise Ethernet en service, mais fait tourner **19 bridges Linux**. Pour comprendre pourquoi j’en ai créé autant, le plus simple est de comparer deux opérations courantes : une VM qui lit un fichier sur le NAS et cette même VM qui télécharge une mise à jour n’ont aucune raison d’emprunter le même chemin.

J’ai donc opté pour des bridges distincts afin de garder les transferts de fichiers en local sur l’hôte, sans les faire dépendre du bastion. Ce dernier est réservé aux connexions SSH, tandis que Proxmox assure le routage IPv4 et le NAT vers l’extérieur. De son côté, chaque VM ne garde qu’une seule route par défaut, et ses interfaces privées joignent directement leurs voisines.

## Organisation des bridges Linux

Un bridge Linux fonctionne ici comme un commutateur Ethernet virtuel : j’y rattache les cartes réseau virtuelles des machines qui doivent communiquer, sans passer par des VLAN.

| Usage | Nombre | Configuration sur Proxmox |
|---|---:|---|
| Réseau domestique | 1 | Le bridge est lié à l’interface physique et porte l’adresse d’administration de l’hôte. |
| Liens privés entre VM | 12 | Aucun port physique ni IPv4 côté hôte ; les VM gèrent elles-mêmes leur adressage. |
| Réseaux de sortie | 6 | Chaque bridge porte une IPv4 sur Proxmox qui sert de passerelle aux VM rattachées. |

Au départ, plusieurs VM partageaient un même réseau privé. Avec le temps, j’ai préféré isoler chaque relation utile sur un bridge dédié tout en gardant la possibilité qu’un même lien porte plusieurs flux entre deux machines (par exemple des événements et du trafic applicatif).

Le gros avantage, c’est la lisibilité : en regardant les interfaces d’une VM, je vois tout de suite avec qui elle échange. En contrepartie, chaque modification demande plus de rigueur pour garder une configuration cohérente entre les interfaces déclarées dans Proxmox, les fichiers `systemd-networkd` de Debian et les règles du pare-feu.

## Exemple de plan d’adressage IPv4

Ces plages sont fictives. Elles reprennent le [fichier réseau Proxmox](../configs/network/interfaces.example) et la [carte privée Debian](../configs/network/20-private.network). Les deux cartes de la VM de travail ont ici des usages distincts.

| Bridge | VM de travail | Autre extrémité | Route par défaut |
|---|---|---|---|
| `vmbr90`, lien de stockage | `10.41.0.10/24` | NAS fictif en `10.41.0.20/24` | Aucune sur cette carte |
| `vmbr91`, sortie | `10.42.0.10/24` | Proxmox en `10.42.0.1/24` | Via `10.42.0.1` |

Pour joindre le NAS en `10.41.0.20`, la VM utilise directement sa carte de stockage, puisque les deux machines appartiennent au même sous-réseau `10.41.0.0/24`. Pour les destinations sans route plus précise, elle passe par sa passerelle par défaut. Dans cet exemple, seul le réseau `10.42.0.0/24` figure dans l’ensemble des réseaux de sortie filtrés par le pare-feu.

## Séparation du trafic de stockage et des accès Internet

Le schéma reprend les deux chemins de l’exemple précédent.

```mermaid
flowchart TD
    V["VM de travail"]
    V -->|Lecture NFS| S["Bridge privé"]
    S --> N["NAS"]
    V -->|Mise à jour| E["Bridge de sortie"]
    E --> P["Proxmox · routage et NAT"]
    P -->|Bridge du LAN| B["Routeur domestique"]
```

Quand je lis un fichier, ma VM vise directement le sous-réseau de TrueNAS via sa carte dédiée. Les trames restent sur le bridge privé, donc sur l’hôte, et Proxmox se contente de commuter sans faire de routage IP sur ce lien.

Quand je télécharge une mise à jour, la cible n’est pas dans un réseau directement connecté. La VM passe alors par sa route par défaut vers Proxmox, qui route vers le LAN et applique un `MASQUERADE` en sortie (le NAT réécrit l’adresse source privée avec celle de l’hôte côté LAN).

Côté Debian, je gère tout ça avec `systemd-networkd` en gardant la route par défaut uniquement sur l’interface de sortie. Comme ça, ajouter une carte pour une nouvelle relation ne détourne pas mon trafic de mise à jour.

Il m’est déjà arrivé de perdre une adresse statique après un redémarrage parce qu’un ancien fichier généré par Netplan (un utilitaire qui traduit une configuration YAML en fichiers réseau au démarrage) prenait le dessus sur mon fichier `systemd-networkd`. Un coup d’œil à `networkctl status` m’a permis de voir quel fichier était réellement appliqué ; depuis, je contrôle toujours ce fichier en plus de l’IP et des routes.

## Isolation des réseaux de sortie

Pendant la migration, j’avais temporairement coupé le pare-feu de quelques VM pour mieux observer le comportement du réseau. En faisant des tests, je me suis rendu compte qu’une VM arrivait à pinger une autre machine placée sur un réseau de sortie pourtant différent.

Je m’étais surtout focalisé sur la séparation des bridges. Mais comme Proxmox portait une adresse sur chacun de ces réseaux et que j’avais activé le transfert IPv4 pour donner accès à Internet, l’hôte jouait en fait le rôle de routeur entre les deux. Le trafic passait donc directement par lui, sans jamais ressortir vers le routeur domestique.

```mermaid
flowchart LR
    A["VM A"] --> X["Bridge A"]
    X --> P["Routage IPv4 de Proxmox"]
    P --> Y["Bridge B"]
    Y --> B["VM B"]
```

Un bridge sépare bien les échanges Ethernet, mais dès qu’un hôte route entre plusieurs réseaux, il faut aussi filtrer explicitement ce qu’il accepte de transmettre. Je détaille ce choix entre réseau partagé, routeur central et liens dédiés dans l’[étude de cas sur la segmentation réseau](etudes-de-cas/segmentation-reseau.md).

### Filtrage du trafic avec les IPSet Proxmox

J’ai regroupé les six sous-réseaux de sortie dans un *IPSet*, une liste d’adresses réutilisable dans le pare-feu Proxmox. Les quatre règles suivantes utilisent cette liste comme source.

| Destination | Traitement sur l’hôte | Décision configurée |
|---|---|---|
| Une VM d’un autre réseau de sortie | `FORWARD` | Bloquer le transit entre ces réseaux |
| Une machine du LAN | `FORWARD` | Bloquer le transit vers le LAN |
| L’adresse d’administration de Proxmox | `INPUT` | Bloquer l’accès à cette adresse |
| Une adresse de Proxmox sur les réseaux de sortie | `INPUT` | Bloquer l’accès aux services de l’hôte sur ces adresses |

La distinction entre `INPUT` et `FORWARD` m’a été utile ici. Si la VM contacte la passerelle elle-même, le paquet s’adresse à Proxmox. Si elle utilise cette passerelle pour atteindre une destination extérieure, le paquet traverse Proxmox.

## Administration des VM par le bastion SSH

Pour accéder aux VM Debian en SSH depuis le LAN, je passe systématiquement par un bastion. Mon poste utilise l’option `ProxyJump` de SSH pour rebondir vers la machine cible, et Ansible s’appuie sur cette même configuration.

```mermaid
flowchart LR
    PC["Poste avec SSH et Ansible"] -->|SSH sur le LAN| J["Bastion"]
    J -->|Connexion vers la cible| VM["VM Debian"]
```

Le bastion dispose d’une interface sur chacun des six réseaux de sortie tout en gardant sa propre route par défaut sur le LAN, alors que les autres VM passent par Proxmox pour sortir sur Internet. Concrètement, si le bastion tombe, je perds mon point d’entrée SSH habituel, mais le routage assuré par l’hôte continue de fonctionner normalement.

Cette organisation ne concerne que l’administration SSH : les postes de la maison gardent bien sûr leur accès direct aux partages SMB et aux autres services prévus pour le LAN.