# Évolution de l’infrastructure

[Accueil](../README.md) · [Documentation](../README.md#documentation-technique) · [Études de cas](../README.md#études-de-cas) · [Configurations](../configs/README.md)

En janvier 2026, je cherchais surtout comment remplacer mon installation OpenMediaVault pour pouvoir séparer mes fichiers des applications. Je ne pensais pas passer autant de temps à suivre le trajet d’un paquet entre deux VM ou à vérifier les permissions d’un périphérique graphique au démarrage.

## Chronologie du projet en 2026

| Période | Ce que j’ai changé | Ce qui a motivé la suite |
|---|---|---|
| Janvier à mi-mai | J’ai préparé la migration, puis installé Proxmox, TrueNAS et un modèle Debian. | Je voulais confier les disques au NAS tout en gardant le GPU disponible pour une autre VM. |
| Mai | J’ai migré mes données et installé les applications dans des VM séparées. | Il fallait retrouver les bons chemins et les bons droits sur des fichiers déjà existants. |
| Mai et juin | J’ai intégré Authentik, puis relié ses événements à CrowdSec. | Je voulais comprendre les refus de connexion et retrouver les événements utiles au même endroit. |
| Juin | Je suis passé de Duplicati à Kopia. | Je voulais savoir comment retrouver mes fichiers si je devais recréer la VM de sauvegarde. |
| Juillet et août | J’ai adopté Ansible pour la maintenance et simplifié les datasets média. | Les mêmes opérations revenaient sur plusieurs VM et plusieurs montages. |
| Octobre | J’ai revu les informations conservées dans les journaux HTTP. | Des paramètres confidentiels apparaissaient dans les URL enregistrées. |
| Décembre | J’ai repris le démarrage de la VM média et le découpage du réseau. | Certains problèmes apparaissaient seulement après un redémarrage ou lorsque je désactivais temporairement le filtrage. J’ai aussi commencé à étudier la centralisation des sorties HTTPS et DNS. |

## Choix techniques et alternatives envisagées

### Choix du serveur multimédia

J’ai d’abord essayé [Kyoo](https://github.com/zoriya/Kyoo), un serveur multimédia open source développé par Zoriya. Plusieurs choix techniques m’intéressaient, notamment son architecture répartie entre plusieurs services, PostgreSQL, la prise en charge native d’OIDC et le transcodage dynamique. J’appréciais aussi de pouvoir conserver ma propre arborescence de fichiers.

Lors de mon essai, la lecture et le transcodage matériel fonctionnaient déjà sur certains fichiers, mais des images manquaient dans l’interface et j’avais des problèmes avec le lecteur. Pour comprendre la cause, j’ai comparé les réponses HTTP et les erreurs de PostgreSQL, et testé le lecteur dans plusieurs navigateurs. Comme une partie de ces symptômes apparaissait aussi sur la démonstration du projet, j’ai pu rapidement évaluer ce qui relevait de mon installation ou de la jeunesse du logiciel.

J’ai donc basculé vers Jellyfin pour profiter d’une solution plus mûre au quotidien, tout en conservant la même VM, les montages NFS et l’accès au GPU. Je continue de suivre l’évolution de Kyoo et j’envisage de le réessayer lorsque les problèmes rencontrés auront été corrigés.

### Ressources mémoire pour Immich

Avec les 16 Go de RAM de départ, j’ai envisagé de déplacer Immich sur un mini-PC. Avant de me décider, j’ai regardé la mémoire disponible dans les VM pendant les scans. Sur la VM média, `free -h` n’affichait que 167 Mio libres, mais il restait 3,6 Gio disponibles parce qu’une partie de la mémoire utilisée comme cache pouvait être récupérée.

Comme cette mesure concernait une seule VM, je ne pouvais pas en déduire combien de mémoire il me restait à attribuer sur l’hôte. J’ai finalement installé Immich dans sa propre VM sur le même serveur, qui dispose aujourd’hui de 32 Go de RAM, sans ajouter de second nœud.

### Accès distant avec WireGuard

Quand j’ai mis en place un accès distant avec WireGuard, je voulais que l’adresse IP de chaque client VPN reste visible sur le réseau domestique. J’ai donc choisi de router ce trafic proprement, sans traduire son adresse source (NAT).

Pour que les réponses reviennent, les machines de la maison devaient simplement savoir par où joindre le sous-réseau VPN. Le hic, c’est que la route statique configurée sur ma box SFR ne fonctionne pas comme attendu, un classique de leurs équipements opérateur aussi verrouillés qu’approximatifs sur la partie routage. En ajoutant temporairement une route de retour sur une machine du LAN, le trafic passait pourtant immédiatement dans les deux sens : la configuration WireGuard n’était donc pas en cause.

Plutôt que de bricoler en maintenant une route manuelle sur chaque machine du réseau pour compenser les lacunes de la box SFR, j’ai préféré arrêter la VM et laisser ce projet de côté en attendant un vrai routeur compétent.

### Envoi de courriels depuis Authentik

J’ai étudié la mise en place d’un relais SMTP pour les courriels d’Authentik, notamment sa configuration côté serveur et worker. Je n’en avais finalement pas besoin pour mon usage et j’ai laissé cette fonctionnalité de côté.

## Vérifications et évolutions prévues

Sur l’installation actuelle, trois chantiers restent ouverts :

- **Réseau.** Les routes et règles de NAT sont validées depuis la migration. Il reste à comparer les flux réels avec les [règles de filtrage](securite.md#limites-actuelles-et-vérifications-prévues) et à éclaircir la configuration IPv6 observée sur le bastion.
- **Restauration.** Après les premiers essais sous Kopia, je prévois de tester une restauration complète sur un partage en vérifiant les permissions, de contrôler les [exports SQL d’Immich](sauvegardes.md#base-postgresql-et-exports-sql-dimmich) et d’étendre la couverture à la base d’Authentik ainsi qu’aux données locales de FileBrowser.
- **Sorties Internet.** Avant de choisir un outil de filtrage centralisé (HTTPS/DNS), je veux d’abord cartographier les connexions sortantes nécessaires aux mises à jour et au fonctionnement normal des applications.