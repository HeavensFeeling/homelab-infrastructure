# Sécurité et accès depuis Internet

[Accueil](../README.md) · [Documentation](../README.md#documentation-technique) · [Études de cas](../README.md#études-de-cas) · [Configurations](../configs/README.md)

Je voulais gérer mes certificats et le filtrage au même endroit, donc j’ai gardé un point d’entrée HTTPS commun. J’ai envisagé de passer par un tunnel Cloudflare, puis j’ai finalement conservé une redirection sur la box en filtrant les sources à l’arrivée sur la VM. En contrepartie, je dois tenir à jour les plages autorisées et vérifier ce qui atteint réellement le serveur.

## Traitement d’une requête HTTPS entrante

```mermaid
flowchart TD
    C["Navigateur"] -->|HTTPS| CF{"Cloudflare · filtrage"}
    CF -->|Refus| F["Événement Cloudflare"]
    CF -->|HTTPS| B["Box · TCP 443"]
    B --> P{"Pare-feu · source autorisée ?"}
    P -->|Non| X["Paquet bloqué"]
    P -->|Oui| N["SWAG · TLS et adresse cliente"]
    N --> D{"Bouncer et AppSec"}
    L["Décisions LAPI"] -.-> D
    D -->|Refus| R["Blocage"]
    D -->|Autorisé| T["Application"]
```

Le *bouncer* de SWAG consulte les décisions de bannissement disponibles dans la LAPI, l’API locale de CrowdSec. En parallèle, AppSec inspecte la requête en cours. CrowdSec continue aussi d’analyser les journaux pour détecter les comportements suspects et déclencher de nouveaux bannissements.

### Proxy Cloudflare et redirection HTTPS

Comme j’utilise Cloudflare en mode proxy, le navigateur se connecte d’abord à Cloudflare, qui ouvre à son tour une connexion vers mon serveur. J’en ai profité pour déplacer le filtrage géographique de Nginx vers Cloudflare. Depuis, quand une requête est refusée à cette étape, je la retrouve dans les événements Cloudflare et elle n’apparaît plus dans les journaux de SWAG.

À l’installation, j’ai choisi le mode Full (strict) pour ces deux connexions chiffrées en TLS. Le navigateur vérifie le certificat présenté par Cloudflare, tandis que Cloudflare vérifie celui de mon serveur notamment sa validité et le nom couvert.

Sur ma box, la seule redirection est **TCP 443**. Dans le pare-feu de la VM qui reçoit ces connexions, j’utilise un ensemble de plages IPv4 Cloudflare comme sources autorisées pour cette règle.

Au début, j’avais renseigné ces plages dans le champ de destination. C’est en reprenant le trajet de la requête que j’ai compris mon erreur, puisque sur cette partie du trajet, c’est Cloudflare qui ouvre la connexion vers mon serveur.

### Gestion des certificats TLS avec SWAG

SWAG regroupe Nginx et les outils qui obtiennent puis renouvellent automatiquement mes certificats HTTPS. J’utilise la validation **DNS-01** pour obtenir un certificat générique (qui couvre tous mes sous-domaines d’un coup) sans avoir à ouvrir le port 80 sur ma box.

Concrètement, plutôt que de laisser l’autorité de certification interroger mon serveur sur Internet comme le ferait la méthode HTTP-01, SWAG prouve que je contrôle le domaine en créant temporairement un enregistrement TXT via l’API Cloudflare. En contrepartie, le renouvellement automatique dépend de cet accès à l’API DNS.

Dans le [Compose adapté](../configs/docker/swag-crowdsec-compose.yaml), ce fonctionnement correspond aux variables `VALIDATION=dns`, `DNSPLUGIN=cloudflare` et `SUBDOMAINS=wildcard`. Sur la VM, Docker publie les ports TCP 80, TCP 443 et UDP 443. Seul TCP 443 est redirigé par la box.

### Routage des requêtes et en-têtes HTTP dans Nginx

Les fichiers du dossier `proxy-confs` indiquent à Nginx comment orienter chaque sous-domaine. Quand une requête arrive pour `app.example.invalid`, Nginx choisit d’abord le bloc `server` correspondant au nom de domaine, puis le bloc `location` qui correspond au chemin demandé dans l’URL. Dans [cet exemple anonymisé](../configs/swag/app.subdomain.conf.example), la directive `proxy_pass` utilise trois variables pour définir le protocole, l’adresse et le port de destination. Le nom de domaine et la destination sont fictifs.

Je distingue les en-têtes transmis à l’application de ceux renvoyés au navigateur. Les premiers permettent notamment de conserver le nom de domaine demandé et le protocole utilisé par le client.

Dans les réponses, je masque `X-Powered-By` et je configure les en-têtes de sécurité selon les besoins de chaque application. HSTS permet par exemple de demander au navigateur d’utiliser systématiquement HTTPS, tandis que `X-Content-Type-Options` limite la réinterprétation du type de contenu annoncé.

En comparant les réponses HTTP, j’ai aussi repéré quelques en-têtes envoyés deux fois. J’ai retiré les ajouts côté Nginx lorsque l’application les fournissait déjà.

## Identification de l’adresse IP cliente derrière Cloudflare

Au début, je ne voyais quasiment que des adresses Cloudflare dans les journaux de Nginx. C’était logique puisque c’est Cloudflare qui se connecte à mon serveur, mais ça ne m’aidait pas à distinguer les vrais visiteurs ni à savoir quelle adresse bloquer en cas de problème.

J’ai donc activé le module `swag-cloudflare-real-ip` de SWAG pour récupérer l’adresse cliente d’origine transmise par Cloudflare. Le principe repose sur une liste de confiance : Nginx n’accepte cette information que si la connexion provient bien des plages IP officielles de Cloudflare, ce qui évite qu’un client puisse usurper une fausse adresse dans un en-tête.

## Détection et application des décisions CrowdSec

J’ai gardé CrowdSec et SWAG sur la même VM pour que les deux conteneurs partagent un réseau Docker dédié. Les ports de l’API CrowdSec restent ainsi limités à ce réseau interne, et les journaux sont montés en lecture seule côté CrowdSec.

1. **Acquisition.** CrowdSec lit les sources déclarées et associe une étiquette à chaque type de journal. Monter un dossier ne suffit donc pas à activer son analyse.
2. **Lecture des événements.** Un parser extrait les champs utiles, comme l’adresse cliente et la nature de l’événement. J’ai d’ailleurs dû en [adapter un pour les événements d’identité](etudes-de-cas/authentik-crowdsec.md).
3. **Scénarios et profils.** Un scénario regroupe des événements répétés pour produire une alerte, puis un profil décide de la réponse, par exemple un bannissement temporaire accompagné d’une notification Discord.
4. **Application.** L’API locale (LAPI) transmet les décisions au *bouncer* intégré à Nginx, qui se charge de refuser toute nouvelle requête provenant d’une adresse bannie.

En complément, AppSec inspecte directement les requêtes en cours. Le fichier Compose déclare l’adresse du composant AppSec ainsi que des collections de règles génériques et de correctifs virtuels (qui filtrent des requêtes exploitant une faille connue, sans attendre de mise à jour du logiciel concerné). Dans la configuration retenue, le mode `passthrough` laisse passer la requête si le contrôle AppSec rencontre une défaillance.

Pour vérifier jusqu’où le traitement a réellement fonctionné, je m’appuie sur trois contrôles distincts :

| Observation | Ce qu’elle permet de vérifier |
|---|---|
| Un événement est reconnu dans les journaux | Le format est compris et les champs utiles sont extraits. |
| Une décision de bannissement apparaît | Un scénario a bien réagi aux événements reçus. |
| Une requête est effectivement refusée | Le *bouncer* applique bien la décision sur ce trajet. |

Après la [panne de résolution DNS dans Docker](etudes-de-cas/panne-dns-docker.md), j’ai d’abord rétabli la communication entre SWAG et CrowdSec, puis vérifié séparément le fonctionnement d’AppSec.

Lorsqu’un bannissement est prononcé, je reçois une notification sur Discord. C’est aujourd’hui mon seul système d’alerte, puisque je n’ai pas encore de supervision dédiée sur le serveur.

## Organisation du pare-feu Proxmox

Dans Proxmox, je place chaque règle au niveau qui correspond à ce que je veux contrôler :

| Niveau | Usage dans mon installation |
|---|---|
| Datacenter | J’y définis les listes d’adresses et les groupes de règles réutilisables, notamment pour le DNS, tout en gardant une politique générale permissive. |
| Nœud Proxmox | J’y filtre le trafic routé entre réseaux et les connexions destinées à l’hôte lui-même. |
| VM | J’y précise les communications nécessaires à chaque machine, en tenant compte de l’interface et du sens du trafic. |

Le moteur de filtrage de Proxmox s’appuie sur nftables. Le [cas du routage entre deux réseaux privés](reseau.md#isolation-des-réseaux-de-sortie) explique pourquoi j’ai ajouté des règles au niveau du nœud alors que les VM disposaient déjà de leurs propres règles.

## Limites actuelles et vérifications prévues

* **Isolation après migration.** J’ai réactivé les pare-feu individuels, mais certaines règles de sortie font encore référence aux anciennes interfaces par défaut. Je dois comparer les règles actives aux routes actuelles, puis tester les flux autorisés comme les blocages attendus.
* **IPv6.** Mon réseau est conçu en IPv4, mais j’ai repéré sur le bastion une adresse IPv6 de portée globale que je n’avais pas configurée volontairement. Je n’ai pas encore vérifié le routage ni le filtrage associés, donc cette adresse ne suffit pas à savoir si le bastion est joignable depuis Internet.
* **Sorties Internet.** Pour l’instant, mes règles laissent les applications établir la plupart de leurs connexions Web sortantes. Le projet de filtrage centralisé par destination reste en pause.