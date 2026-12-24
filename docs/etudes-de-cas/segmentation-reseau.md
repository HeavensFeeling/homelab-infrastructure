# Segmentation et isolation des réseaux sous Proxmox

[Accueil](../../README.md) · [Documentation](../../README.md#documentation-technique) · [Études de cas](../../README.md#études-de-cas) · [Configurations](../../configs/README.md) · [Plan réseau](../reseau.md)

Je voulais que mes VM puissent continuer à accéder au NAS même lorsque j’arrêtais le bastion SSH pour une opération de maintenance. J’ai donc revu la façon dont les machines communiquaient entre elles et accédaient à Internet.

Pendant la migration, un test assez simple m’a surpris. Depuis une VM, j’arrivais encore à joindre une autre machine placée sur un réseau que je pensais avoir isolé.

## Comparaison des options de segmentation

Au départ, plusieurs VM partageaient un bridge privé, l’équivalent d’un commutateur Ethernet virtuel. Pour ajouter une VM, il me suffisait de lui donner une carte sur ce réseau, mais je devais alors penser aux échanges à interdire avec chacune de ses voisines.

J’ai envisagé trois façons de faire évoluer ce réseau.

| Option | Ce que j’y gagnais | Ce qui me gênait |
|---|---|---|
| Conserver le réseau commun et filtrer sur les VM | Peu d’interfaces à maintenir | Une erreur de filtrage pouvait affecter plusieurs relations à la fois. |
| Faire passer les échanges par une VM centrale | Un seul endroit pour suivre le trafic entre réseaux | Les transferts vers le NAS auraient aussi dépendu de cette VM. |
| Créer des liens privés selon les besoins | Je peux relier deux VM sans ajouter une troisième machine sur leur réseau. | Chaque nouveau lien demande deux cartes virtuelles et leur configuration. |

J’ai finalement retenu la troisième option pour que chaque VM qui a besoin de lire des fichiers dispose d’un lien privé avec le NAS. Je réserve donc le bastion à l’administration SSH, tandis que Proxmox assure le routage vers Internet.

```mermaid
flowchart LR
    subgraph AV["Avant · réseau commun"]
        direction TB
        A1["VM A"] --- C["Bridge partagé"]
        B1["VM B"] --- C
        C --- N1["NAS"]
    end
    subgraph AP["Après · accès au stockage"]
        direction TB
        A2["VM A"] --- X["Bridge privé A"]
        B2["VM B"] --- Y["Bridge privé B"]
        X --- N2["NAS"]
        Y --- N2
    end
```

## Communication inattendue entre deux réseaux de sortie

Pendant la migration, j’ai temporairement désactivé les pare-feu de certaines VM. En faisant un ping depuis l’un des réseaux de sortie, j’ai réussi à joindre une VM d’un autre réseau de sortie alors que les deux cartes étaient raccordées à des bridges différents.

J’ai repris la table de routage de l’hôte et vérifié le transfert IPv4.

```sh
ip -4 route
sysctl net.ipv4.ip_forward
iptables -t nat -S POSTROUTING
```

Avec `ip -4 route`, j’ai retrouvé les réseaux directement accessibles depuis Proxmox. Le paramètre `net.ipv4.ip_forward` m’indiquait si l’hôte pouvait transmettre des paquets entre ses interfaces. Enfin, j’ai consulté la chaîne `POSTROUTING` pour voir quelles règles de NAT s’appliquaient aux paquets en sortie.

J’avais bien activé le transfert IPv4 et, comme Proxmox avait une adresse sur chacun des réseaux de sortie, il connaissait les deux réseaux. Quand la VM A envoyait le paquet à sa passerelle habituelle, Proxmox pouvait donc le transmettre directement sur le réseau de B.

La règle `MASQUERADE` réécrivait l’adresse source des paquets qui sortaient vers le LAN, mais mon ping ne passait même pas par cette sortie. J’avais bien séparé les réseaux Ethernet tout en laissant un chemin entre eux au niveau IP.

## Filtrage du transit et des accès à l’hôte

J’ai regroupé les sous-réseaux de sortie dans un *IPSet*, une liste d’adresses que je peux réutiliser dans le pare-feu Proxmox. Une règle `FORWARD` bloque le transit lorsque la source et la destination appartiennent toutes les deux à cette liste. Pour intégrer un nouveau réseau, je peux simplement compléter l’IPSet.

En parallèle, les règles `FORWARD` ne filtrent que le trafic qui traverse Proxmox et ne protègent donc pas l’hôte lui-même. Bloquer l’accès vers le LAN n’empêchait pas une VM de joindre l’interface d’administration ou le SSH du serveur. J’ai donc complété la configuration avec des règles `INPUT` pour restreindre directement l’accès aux adresses de Proxmox.

## Contrôle des routes et des règles de NAT après migration

Pour conserver un lien déjà dédié au transfert de journaux entre deux VM, j’ai d’abord migré les autres machines et les sorties Internet, avant de retirer au bridge son rôle de passerelle. Les deux VM restantes ont ainsi pu garder leurs adresses sur ce lien privé.

| Contrôle | Résultat observé |
|---|---|
| Adresses et routes des VM concernées | Nouvelles routes par défaut présentes sur les trois VM déplacées |
| Adresse du bridge après rechargement réseau | Ancienne adresse IPv4 de Proxmox retirée |
| Règles de NAT après rechargement | Ancienne règle de sortie toujours active |
| Lecture de `POSTROUTING` après nettoyage manuel | Six règles restantes, conformes à la cible |

Dans mon [fichier d’interfaces d’exemple](../../configs/network/interfaces.example), la commande `iptables -C` vérifie si une règle existe déjà avant de l’ajouter, tandis que `-D` demande sa suppression à la désactivation du bridge.

Pendant la migration, l’adresse du bridge avait bien disparu après le rechargement, mais l’ancienne règle de NAT était toujours présente. J’ai dû la retirer manuellement. Depuis, je compare directement les interfaces, les routes et les règles chargées avec la configuration attendue.