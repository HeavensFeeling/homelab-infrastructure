# Échec du démarrage de Nginx après une mise à jour de SWAG

[Accueil](../../README.md) · [Documentation](../../README.md#documentation-technique) · [Études de cas](../../README.md#études-de-cas) · [Configurations](../../configs/README.md) · [Réseau](../reseau.md)

J’utilise un module déclaré dans Docker Compose pour intégrer CrowdSec à SWAG, ce qui me permet de conserver l’image officielle sans maintenir ma propre version. En contrepartie, une partie de l’installation se fait au démarrage du conteneur.

Après une mise à jour, Nginx s’est mis à redémarrer en boucle avec une erreur Lua que j’avais déjà rencontrée par le passé.

## Analyse de l’erreur Lua dans Nginx

Je venais de lancer `docker compose pull` puis `docker compose up -d` et, à chaque redémarrage de Nginx, je retrouvais le même message dans les journaux.

```text
nginx: unknown directive "lua_package_path"
```

J’avais déjà rencontré cette erreur quelques mois auparavant, quand le pare-feu bloquait les connexions HTTP sortantes nécessaires au téléchargement de paquets Alpine. Il m’avait alors suffi de réautoriser ce trafic pour que l’installation aboutisse.

Cette fois, avant de reprendre les règles du pare-feu, j’ai regardé les messages qui précédaient le premier échec de Nginx. La directive Lua était le dernier élément d’une série de problèmes.

| Observation | Ce qu’elle m’a appris |
|---|---|
| SWAG n’arrivait pas à télécharger le module CrowdSec. | L’initialisation échouait avant la lecture de la configuration Nginx. |
| CrowdSec signalait des délais d’attente sur le résolveur DNS intégré à Docker. | Une seconde application avait du mal à résoudre des noms sur la même VM. |
| Nginx rejetait la directive Lua. | La configuration attendait une fonction fournie par un module dont l’installation n’avait pas abouti. |

Retirer la directive m’aurait laissé avec une intégration incomplète. J’ai donc cherché pourquoi les conteneurs ne parvenaient plus à résoudre les noms dont ils avaient besoin.

## Vérification de la résolution DNS dans Debian et Docker

Sous Debian, j’avais bien configuré les serveurs DNS sur l’interface de sortie via `systemd-resolved` (le service chargé de traduire les noms de domaine en adresses IP). Pensant que Docker s’appuyait dessus, j’ai vérifié si la configuration active correspondait à celle que lisent réellement les programmes de la VM :

```sh
resolvectl status
ls -l /etc/resolv.conf
cat /etc/resolv.conf
```

Deux indices ont mis le décalage en évidence :
- `resolvectl` affichait le mode `foreign`, ce qui signifie que `/etc/resolv.conf` n’était pas géré par `systemd-resolved`.
- `/etc/resolv.conf` était encore un fichier texte statique datant de l’installation, avec d’anciens serveurs DNS alors que sur une autre VM fonctionnelle, il s’agissait d’un lien symbolique pointant vers le fichier géré par `systemd-resolved`.

Dans mes conteneurs, `/etc/resolv.conf` indiquait le résolveur interne de Docker. Quand une application cherchait à joindre un serveur de téléchargement, elle interrogeait donc Docker, qui devait ensuite transmettre la demande à un serveur DNS externe. Comme je n’avais pas défini de serveurs DNS dans `/etc/docker/daemon.json`, il me fallait remonter à la configuration de la VM pour comprendre cette seconde étape.

```mermaid
flowchart LR
    subgraph V["Sur la VM Debian"]
        direction TB
        F["Ancien fichier statique"] --> O["Anciens DNS"]
        L["Lien symbolique (après)"] --> S["systemd-resolved"]
    end
    subgraph C["Dans les conteneurs"]
        direction TB
        A["Application"] --> R["Résolveur interne Docker"]
        R --> E["Avant : délais dépassés"]
        R --> B["Après : installation réussie"]
        B -.-> U["DNS finaux non vérifiés"]
    end
```

## Ajustement de la configuration DNS et relance de SWAG

Plutôt que de dupliquer ma liste de serveurs DNS dans la configuration de Docker, j’ai corrigé le décalage directement sur la VM : j’ai sauvegardé l’ancien `/etc/resolv.conf`, puis je l’ai remplacé par un lien symbolique vers `/run/systemd/resolve/stub-resolv.conf` (le fichier généré par `systemd-resolved` pour indiquer son résolveur local aux programmes de la VM).

J’ai ensuite redémarré `systemd-resolved` puis les conteneurs, avant de recréer uniquement SWAG pour relancer son script d’installation au démarrage :

```sh
docker compose up -d --force-recreate --no-deps swag
```

* `--force-recreate` oblige Docker à repartir d’un conteneur neuf (indispensable ici pour relancer l’installation du module CrowdSec, même si l’image n’a pas changé).
* `--no-deps` évite de redémarrer les autres services liés dans la même stack.

## Vérification du fonctionnement et limites du diagnostic

Après la relance de SWAG, j’ai comparé les journaux et l’état des composants avec ceux observés pendant la panne.

| Contrôle | Avant | Après |
|---|---|---|
| `/etc/resolv.conf` (VM) | Fichier statique (`foreign`) | Lien symbolique vers `systemd-resolved` |
| Initialisation de SWAG | Téléchargement en échec | 33 paquets installés, module Lua actif |
| CrowdSec | Délais d’attente DNS | API locale fonctionnelle et module de blocage prêt |

Comme j’ai redémarré `systemd-resolved` et les conteneurs à la suite, je n’ai pas isolé l’effet de chaque intervention. Les téléchargements fonctionnaient de nouveau, mais je n’ai pas relevé les serveurs DNS finalement utilisés par Docker ni vérifié si toutes les requêtes passaient en DNS sur TLS.

Comme deux pannes différentes m’ont donné exactement la même erreur Lua dans Nginx, je commence aujourd’hui par remonter au **premier téléchargement qui échoue** dans les journaux : c’est là qu’on voit si le conteneur échoue à traduire un nom de domaine (DNS) ou si la connexion sortante est bloquée (pare-feu).
