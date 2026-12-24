# Authentification avec Authentik

[Accueil](../README.md) · [Documentation](../README.md#documentation-technique) · [Études de cas](../README.md#études-de-cas) · [Configurations](../configs/README.md)

À mesure que j’ajoutais des services sur le serveur, recréer et maintenir les mêmes comptes dans chaque application devenait vite pénible. J’ai donc mis en place Authentik pour centraliser les identités et les groupes au même endroit, tout en gardant assez de souplesse pour raccorder des outils qui ne parlent pas forcément le même protocole.

## Comparaison des mécanismes d’authentification

Pour savoir comment relier une nouvelle application, je commence par regarder qui gère concrètement l’ouverture de session. Quelle que soit la provenance de la connexion (depuis le LAN ou depuis l’extérieur), la logique d’échange d’identité reste la même :

| Situation | Mon choix | Ce que l’application doit encore faire |
|---|---|---|
| Elle sait déléguer la connexion à un fournisseur d’identité. | OpenID Connect (OIDC) en priorité | Vérifier le jeton d’identité, associer le compte puis ouvrir sa session. |
| Elle sait interroger un annuaire et garde son propre formulaire. | LDAP sur TLS (LDAPS) | Rechercher le compte, vérifier les identifiants auprès de l’annuaire et gérer la session. |
| Je veux filtrer l’accès en amont, avant même d’atteindre l’application. | Forward Auth | Gérer sa propre connexion si elle ne sait pas exploiter l’identité transmise. |

De mon côté, je décide surtout quel groupe a le droit d’entrer dans chaque application, puis je laisse le service gérer ce que chaque utilisateur peut voir ou modifier une fois connecté. J’ai vérifié qu’un compte extérieur aux groupes autorisés ne pouvait pas se connecter. Je contrôle ensuite les droits sur les dossiers et les données directement dans chaque application.

## Architecture Docker d’Authentik

Dans mon [Compose Authentik](../configs/docker/authentik-compose.yaml), j’ai relié les cinq conteneurs à un même réseau Docker interne. Seuls le serveur et les deux *outposts*, les composants qui font le lien avec les clients LDAP et le proxy, sont aussi raccordés au second réseau Docker.

| Composant | Rôle et dépendances |
|---|---|
| PostgreSQL | Conserve l’état d’Authentik dans un volume local. Je ne publie aucun port de la base sur la VM. |
| Serveur | Traite les requêtes Web et l’API. Il envoie aussi ses journaux à rsyslog. |
| Worker | Exécute les tâches de fond. Il partage avec le serveur l’image, les paramètres de base et les données, et dispose aussi du répertoire des certificats. |
| Outpost LDAP | Présente l’annuaire aux clients LDAPS et communique avec le serveur par l’API interne. |
| Outpost proxy | Répond aux contrôles Forward Auth. Il distingue l’adresse interne du serveur de celle à laquelle renvoyer le navigateur. |

J’aurais pu laisser Authentik créer les outposts en lui donnant accès au socket Docker, le point de communication avec le moteur Docker. Comme cet accès permet aussi de créer des conteneurs et d’y monter des répertoires de la VM, j’ai préféré déclarer moi-même ces deux composants pour éviter de donner autant de droits au worker. En contrepartie, je dois maintenir leurs définitions et mettre leurs versions à jour en même temps que celle du serveur.

Pour aller plus loin dans cette logique, j’utilise aussi l’image **distroless** d’Authentik, disponible depuis la version **2026.11**. Comme elle ne contient que l’application et ses dépendances strictement nécessaires (sans shell ni gestionnaire de paquets), elle permet de réduire la surface d’attaque des conteneurs.

## Déroulement d’une authentification OIDC

Quand une application prend en charge OpenID Connect (OIDC), je peux lui laisser ouvrir sa propre session à partir de l’identité qu’Authentik a vérifiée. Le navigateur sert d’intermédiaire pour lui rapporter un code temporaire, qu’elle échange ensuite directement avec Authentik comme dans ce schéma simplifié.

```mermaid
sequenceDiagram
    participant N as Navigateur
    participant A as Application
    participant I as Authentik
    N->>A: Demande de connexion
    A-->>N: Redirection vers Authentik
    N->>I: Demande d’autorisation
    I->>I: Vérification de la session et des accès
    I-->>N: Redirection avec un code temporaire
    N->>A: Retour avec le code
    A->>I: Échange du code contre des jetons
    I-->>A: Jeton d’identité et jeton d’accès
    A->>A: Validation de l’identité
    A-->>N: Ouverture de la session applicative
```

### Exemple de configuration OIDC

Pour raccorder une application fictive nommée `atelier`, il faut surtout aligner deux adresses : côté Authentik, j’indique l’adresse exacte vers laquelle renvoyer le navigateur après la connexion ; côté application, je précise l’émetteur dont elle accepte les jetons.

```text
Émetteur attendu    https://auth.example.invalid/application/o/atelier/
Retour autorisé     https://app.example.invalid/oidc/callback
Scopes demandés     openid email profile
```

L’adresse de retour doit correspondre au caractère près, sinon la connexion est refusée. Quant aux *scopes*, ils précisent simplement ce que l’application demande à Authentik : une authentification OIDC (`openid`) ainsi que l’adresse e-mail et les informations de profil autorisées.

Authentik publie également un document de découverte OIDC, accessible via `.well-known/openid-configuration`. L’application peut y retrouver les adresses nécessaires à la connexion, les algorithmes de signature disponibles et l’emplacement des clés publiques utilisées pour vérifier les jetons.

Pour sécuriser l’échange, Authentik utilise **RS256** : il signe le jeton d’identité avec sa clé privée, ce qui permet à l’application de vérifier la signature grâce à la clé publique correspondante, sans avoir à partager de secret commun. En complément, elle contrôle aussi l’émetteur, le destinataire et la date d’expiration du jeton.

### Erreurs de redirection, de signature et d’accès au profil

Pour chaque erreur, j’ai commencé par identifier l’étape à laquelle la connexion s’interrompait.

| Symptôme | Ce que j’ai vérifié | Correction apportée |
|---|---|---|
| Authentik refuse l’adresse de retour | L’adresse calculée par l’application différait de celle enregistrée dans Authentik. | J’ai aligné l’adresse de référence de l’application et l’URI de redirection autorisée. |
| L’application refuse le jeton d’identité | Elle attendait une signature RS256 et recevait du HS256. | J’ai sélectionné une clé de signature RSA dans le fournisseur OIDC d’Authentik. |
| La récupération du profil renvoie `insufficient_scope` | Le fournisseur n’avait aucun attribut sélectionné pour les autorisations demandées. | J’ai ajouté les correspondances pour `openid`, `email` et `profile`. |

## Vérification des identifiants avec LDAPS

Pour une application qui dispose d’un module LDAP, j’ai choisi de garder son propre formulaire de connexion. Elle passe par l’outpost LDAP d’Authentik pour retrouver le compte dans l’annuaire et faire vérifier les identifiants, le tout sur une connexion protégée par TLS.

```mermaid
sequenceDiagram
    participant A as Application
    participant L as Outpost LDAP
    participant I as Authentik
    A->>L: Ouverture de la connexion LDAPS
    L-->>A: Présentation du certificat
    A->>A: Vérification du nom et de la confiance
    A->>L: Recherche du compte avec un compte de service
    L-->>A: Entrée LDAP et groupes
    A->>L: Demande de connexion de l’utilisateur
    L->>I: Vérification des identifiants
    I-->>L: Résultat
    L-->>A: Connexion acceptée ou refusée
```

### Résolution interne, certificat TLS et attributs LDAP

Pendant un dépannage, le port LDAPS répondait bien, mais la connexion échouait malgré tout. Le problème venait du nom de domaine utilisé et de la confiance accordée au certificat TLS depuis l’intérieur du conteneur.

Comme un conteneur Docker ne lit pas simplement le fichier `/etc/hosts` de la VM, j’ai déclaré le nom interne dédié à LDAPS directement dans le Compose avec `extra_hosts`, et j’y ai monté le certificat de confiance correspondant.

Une fois la connexion TLS rétablie, j’ai ajusté la recherche des comptes dans l’annuaire. Comme l’attribut `uid` contenait un identifiant technique peu pratique, j’utilise `sAMAccountName` pour faire correspondre le nom saisi à la connexion, et `memberOf` pour filtrer l’accès par groupe.

## Forward Auth et sessions applicatives

Avec le *Forward Auth*, le reverse proxy, qui reçoit les requêtes avant l’application, demande à l’outpost s’il peut les transmettre. Si Authentik exige une session, le navigateur est d’abord invité à s’authentifier.

Une fois ce contrôle passé, l’application peut encore demander une connexion LDAP. Elle a reçu une requête autorisée, mais elle n’a pas encore ouvert de session pour l’utilisateur. C’est le cas où j’ai rencontré deux écrans successifs, même en utilisant le même compte.

## Durée des sessions et second facteur

Il m’arrivait de devoir me reconnecter au bout d’environ une journée alors que j’avais réglé la validité d’un jeton du fournisseur proxy sur quinze jours. En reprenant les réglages un à un, je me suis rendu compte que plusieurs durées entraient en jeu et qu’elles ne commençaient ni ne se terminaient au même moment.

| Réglage relevé lors du diagnostic | Effet |
|---|---|
| Étape de connexion Authentik, `seconds=0` | Session liée au navigateur, sans durée persistante de quinze jours. |
| Reconnaissance de l’appareil, 30 jours | Authentik peut reconnaître cet appareil sans que la session de connexion soit encore active. |
| Fournisseur proxy, 15 jours | Validité de son propre jeton. |
| Un fournisseur OIDC, 5 minutes pour l’accès et 30 jours pour le renouvellement | Le client peut demander un nouvel accès s’il a obtenu un jeton de renouvellement encore valide. |

J’ai réglé la session Authentik à quinze jours dans `default-authentication-login`. Chaque application conserve sa propre durée de session. Je n’ai pas encore suivi le résultat sur quinze jours complets ni isolé la cause exacte des reconnexions quotidiennes.

J’ai aussi configuré un second facteur par code temporaire (TOTP), que je laisse facultatif. Pour les partages SMB, je continue à gérer les comptes localement dans TrueNAS.
