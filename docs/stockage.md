# Stockage et partage des fichiers

[Accueil](../README.md) · [Documentation](../README.md#documentation-technique) · [Études de cas](../README.md#études-de-cas) · [Configurations](../configs/README.md)

Centraliser mes fichiers sur TrueNAS me permet d’y accéder aussi bien depuis mon poste de travail que depuis mes conteneurs Docker, sans dupliquer les données. Pour y arriver, je fais cohabiter SMB et NFS sur les mêmes dossiers. Le vrai point délicat n’a pas été de partager les fichiers, mais de faire en sorte que chaque machine et chaque application y accèdent avec les bons droits.

## Choix de ZFS sur un disque unique

Même avec un seul disque, je voulais pouvoir revenir à une version précédente d’un répertoire et appliquer des règles différentes aux fichiers personnels et aux bibliothèques. Avec les datasets ZFS, je peux gérer séparément ces ensembles de données et revoir leur organisation sans refaire le découpage physique du disque.

ZFS calcule aussi des sommes de contrôle qui lui permettent de détecter à la relecture si le contenu d’un bloc a changé de façon inattendue. En revanche, s’il ne reste aucune autre copie valide, détecter l’erreur ne suffit pas à réparer les données. J’envisage d’ajouter un second disque pour passer à un miroir ZFS, mais j’ai repoussé cet achat pour des raisons de budget.

## Accès SMB pour les postes et NFS pour les VM

Depuis les postes de la maison, j’accède aux fichiers en SMB sur le réseau local, tandis que dans les VM Debian, je monte les répertoires dont j’ai besoin en NFS. Si l’application tourne dans Docker, je lui donne ensuite accès au répertoire déjà monté dans la VM.

```mermaid
flowchart TD
    PC["Poste du LAN"] -->|SMB| NAS["TrueNAS SCALE"]
    C["Conteneur"] -->|Répertoire monté| VM["VM Debian"]
    VM -->|NFS| NAS
    NAS --> Z["Pool ZFS · un disque SATA de 14 To"]
    Z --> U["Dossiers personnels"]
    Z --> M["Bibliothèque média"]
    Z --> P["Photos et données applicatives"]
    Z --> T["Téléchargements"]
```

J’ai regroupé les données par usage sur le schéma, mais je choisis séparément ce que je partage en SMB et ce que j’exporte en NFS. Comme je précise pour chaque export NFS quelles machines clientes sont autorisées, je peux par exemple donner à une VM un accès en lecture sur une bibliothèque et réserver l’écriture à d’autres usages.

J’ai branché le disque directement sur la carte mère et [attribué le contrôleur SATA complet à TrueNAS](architecture.md#attribution-du-contrôleur-sata-à-truenas) pour pouvoir notamment suivre depuis le NAS les informations SMART qui me renseignent sur la santé du disque.

## Organisation des données en datasets ZFS

Dans l’arborescence, un *dataset* ressemble à un répertoire. ZFS le gère pourtant comme un système de fichiers distinct, avec ses propres propriétés et ses propres instantanés. J’ai découvert une conséquence de ce découpage lors de la préparation d’une restauration.

Après avoir exporté un dataset parent en NFS, je voyais bien le nom d’un répertoire enfant depuis Debian, mais il paraissait vide alors que je retrouvais tous mes fichiers dans TrueNAS. En fait, l’enfant était lui-même un dataset et, dans cette configuration, le montage du parent ne me donnait pas accès à son contenu.

Une fois le dataset enfant exporté et monté directement, j’ai retrouvé depuis Debian un fichier de test que j’avais créé sur TrueNAS et j’ai pu vérifier l’écriture avec le compte de service.

J’ai gardé des découpages différents selon les usages.

| Données | Organisation retenue | Pourquoi |
|---|---|---|
| Fichiers personnels | Un dataset par personne sous un parent commun | Je peux gérer les droits séparément et prendre des instantanés récursifs depuis le parent. |
| Médias | Un dataset avec des dossiers par catégorie | Films et séries ont les mêmes besoins de partage et de lecture. |
| Photos | Données gérées par Immich et bibliothèques externes séparées | Je peux laisser l’application lire une collection existante sans lui donner le droit de la modifier. |
| Téléchargements | Dataset distinct | Je peux autoriser les écritures nécessaires sans ouvrir toute la bibliothèque en écriture. |

J’avais initialement créé quatre datasets enfants pour les différentes catégories de médias. Comme ils partageaient les mêmes règles et les mêmes besoins d’accès, je les ai regroupés dans un seul dataset avec quatre dossiers. Un seul montage NFS suffit désormais pour toute la bibliothèque.

Pour Immich, je garde la base PostgreSQL active sur le disque de la VM, tandis que le dossier `backups` prévu pour les exports de la base se trouve dans le répertoire de données monté en NFS. Voir ce dossier ne me dit toutefois pas de quand datent les [exports sauvegardés](sauvegardes.md#base-postgresql-et-exports-sql-dimmich).

L’[étude de cas sur la migration](etudes-de-cas/migration-stockage.md) détaille les copies et la bascule entre les deux arborescences.

## Diagnostic des refus d’accès

Par défaut, mes exports NFS fonctionnent en mode `sec=sys` : TrueNAS se fie simplement aux identifiants numériques d’utilisateur (UID) et de groupe (GID) transmis par la VM Debian pour autoriser ou refuser un accès. Je m’assure donc que ces numéros correspondent entre les deux machines pour les comptes techniques concernés.

Quand un accès échoue, je commence par vérifier le montage actif et l’identité utilisée en lançant ces trois commandes dans le dossier concerné, avec le compte à tester :

```sh
findmnt -T .
id
ls -ldn .
```

`findmnt -T .` m’indique quel montage contient le répertoire courant. Avec `id`, je retrouve les identifiants de mon compte et de ses groupes. Enfin, `ls -ldn .` affiche les permissions du dossier lui-même avec les UID et GID numériques, ce qui facilite la comparaison avec TrueNAS. Si le partage utilise des listes de contrôle d’accès (ACL) NFSv4, je complète en vérifiant les entrées détaillées dans TrueNAS.

### Accès aux fichiers d’un partage SMB

Sur un partage SMB, j’avais accordé le droit de lecture (`r`) à un groupe en oubliant le droit de traversée (`x`). Les membres pouvaient lister les noms de fichiers, mais pas y accéder. L’ajout du droit `x` a réglé le problème. J’ai également activé le bit *setgid* sur ce dossier afin que tous les nouveaux fichiers héritent automatiquement de son groupe.

### Échec du montage NFS dans Docker

Pendant la restauration d’Immich, le compte applicatif accédait bien aux fichiers, mais Docker échouait au moment de préparer le montage. Comme le même problème se reproduisait avec un simple conteneur Alpine, j’ai écarté la configuration d’Immich pour me concentrer sur le partage NFS.

En réalité, TrueNAS rétrogradait les requêtes du compte administrateur de la VM vers un utilisateur anonyme qui n’avait pas le droit de traverser le dossier. J’ai utilisé le réglage *Maproot* sur l’export NFS pour associer ces requêtes au compte technique prévu pour ces données, tout en conservant la bibliothèque externe en lecture seule.

## Mesure du débit TCP entre le poste et TrueNAS

En cherchant pourquoi une copie SMB semblait plafonner autour de 1 Gbit/s, je me suis aperçu que le bridge Linux de mon poste était encore associé à l’ancien port Ethernet alors que j’avais changé de prise. Après avoir corrigé cette association, j’ai lancé un test `iperf3` de dix secondes entre mon poste et TrueNAS et j’ai mesuré **2,35 Gbit/s en réception**.

Cette mesure concerne le débit TCP entre les deux machines. Je n’ai pas refait la copie SMB dans les mêmes conditions après la correction.
