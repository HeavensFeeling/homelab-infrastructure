# Intégration des événements Authentik à CrowdSec
[Accueil](../../README.md) · [Documentation](../../README.md#documentation-technique) · [Études de cas](../../README.md#études-de-cas) · [Configurations](../../configs/README.md) · [Authentification](../authentification.md)

J’utilisais déjà CrowdSec pour analyser mes journaux HTTP, mais je voulais aussi distinguer les échecs de connexion des tentatives avec un identifiant inconnu. Authentik disposait de ces informations dans ses propres événements. Il me restait à les transmettre à CrowdSec, installé sur une autre VM, et à recevoir une notification lorsqu’elles conduisaient à un bannissement.

## Collecte des événements et choix des scénarios

Comme je voulais garder une seule instance de CrowdSec et qu’elle tournait sur une autre VM, il me fallait un moyen de lui envoyer les événements. J’ai choisi le pilote de journalisation Syslog de Docker pour les transmettre sur le réseau privé à rsyslog, qui se charge de les recevoir.

Pour l’analyse, la collection `firix/authentik` fournissait déjà des scénarios pour les échecs répétés et les essais sur plusieurs identifiants. J’ai concentré mes modifications sur le *parser*, la partie qui traduit une ligne de journal en champs utilisables par ces scénarios. J’ai conservé ce parser dans un fichier local pour pouvoir mettre à jour la collection sans écraser mes modifications.

```mermaid
flowchart TD
    A["Événement JSON Authentik"] -->|Syslog sur TCP| R["rsyslog"]
    R -->|Message seul| F["Fichier dédié"]
    F --> P["Parser local CrowdSec"]
    P --> S["Scénarios de la collection"]
    S -->|Seuil atteint| D["Décision de bannissement"]
    D --> B["Application du blocage"]
    D --> N["Notification Discord"]
```

Le flux Syslog TCP transite en clair : il est donc strictement confiné au réseau privé et filtré pour ne circuler qu’entre les deux VM concernées.

## Analyse du format des messages Syslog

Le parser JSON de CrowdSec s’attend à lire un objet commençant directement par `{`. Or, une ligne reçue via Syslog (RFC 5424) est précédée d’un en-tête (priorité, date, hôte, programme), ce qui fait échouer la lecture.

**Avant (ligne Syslog reçue par rsyslog) :**

```text
<14>1 2026-01-01T10:00:00Z emetteur-test authentik-server - - - {"action": "login_failed", "context": {"username": "compte-test"}, "client_ip": "10.43.0.50", "timestamp": "2026-01-01T10:00:00"}
```

**Après (JSON brut écrit dans le fichier) :**

```json
{"action": "login_failed", "context": {"username": "compte-test"}, "client_ip": "10.43.0.50", "timestamp": "2026-01-01T10:00:00"}
```

Plutôt que de découper la ligne dans CrowdSec, je laisse rsyslog faire le tri. Dans [la règle rsyslog](../../configs/rsyslog/10-remote-authentik.conf), je filtre sur le tag `authentik-server` du [pilote Docker](../../configs/docker/authentik-compose.yaml) et je ne conserve que les actions `login_failed` et `invalid_identifier`.

Le filtre `contains` de rsyslog recherche une suite de caractères. J’ai donc dû prévoir les deux écritures rencontrées, `"action": "login_failed"` et `"action":"login_failed"`, qui représentent la même information en JSON. J’ai appliqué la même logique à `invalid_identifier`.

Le modèle `OnlyMsg` n’extrait ensuite que la propriété `msg` (le JSON seul), suivie d’un saut de ligne pour séparer chaque événement :

```text
template(name="OnlyMsg" type="list") {
    property(name="msg")
    constant(value="\n")
}
```

Le fichier généré est monté en lecture seule dans CrowdSec, où la [configuration d’acquisition](../../configs/crowdsec/acquis.example.yaml) lui associe le label `type: authentik` pour déclencher le [parser local](../../configs/crowdsec/authentik-custom.yaml).

## Extraction et normalisation des champs Authentik

En comparant les événements, j’ai remarqué qu’Authentik ne plaçait pas toujours l’identifiant au même endroit. Pour `invalid_identifier`, l’identifiant inconnu se trouve directement dans `identifier`. Pour `login_failed`, le nom associé à l’échec de connexion se trouve dans `context.username`.

Le parser local normalise ces deux cas vers un champ unique `username`, tout en conservant un type distinct pour permettre aux scénarios CrowdSec de les comptabiliser séparément :

| Action Authentik | Champ d’origine | Type transmis à CrowdSec |
|---|---|---|
| `login_failed` | `context.username` | `authentik_failed_auth` |
| `invalid_identifier` | `identifier` | `authentik_invalid_username` |

Dans les deux cas, l’adresse à surveiller est extraite du champ `client_ip` présent dans le JSON, et non de la connexion TCP qui transporte le flux Syslog. Cette dernière provenant toujours du démon Docker de la VM Authentik, l’utiliser regrouperait tous les essais sous une même adresse et conduirait à bannir ma propre machine. L’application doit donc elle-même recevoir une adresse cliente fiable en amont.

## Absence de notification Discord après un bannissement

Une fois le parser en place, j’ai réussi à déclencher un bannissement et à retrouver la décision dans CrowdSec. Pourtant, aucune alerte n’arrivait sur Discord, alors que le test d’envoi direct de la notification fonctionnait parfaitement.

Le test direct vérifiait uniquement l’envoi du message à Discord. En comparant les profils CrowdSec, j’ai remarqué que la notification était activée pour les bannissements de plages d’adresses (`Range`), alors que mon test concernait une adresse individuelle (`Ip`).

J’ai donc ajouté `discord` aux notifications du [profil pour les adresses individuelles](../../configs/crowdsec/profile.example.yaml), dont le filtre cible les alertes nécessitant une action avec une portée `Ip` (pour un bannissement de quatre heures). Dès le rechargement, l’alerte liée au bannissement est bien arrivée sur Discord.

Pour diagnostiquer rapidement où la chaîne s’interrompt dans le conteneur CrowdSec, je garde trois commandes sous la main :

```sh
cscli metrics
cscli alerts list
cscli decisions list
```

`cscli metrics` confirme la lecture et le parsing des lignes, puis les deux autres commandes permettent de vérifier la création de l’alerte et de la décision. Recevoir la notification Discord prouve ensuite que le profil a bien réagi, même s’il reste à vérifier côté proxy que la requête du client est effectivement bloquée.