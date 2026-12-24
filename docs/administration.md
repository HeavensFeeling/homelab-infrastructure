# Administration des VM Debian

[Accueil](../README.md) · [Documentation](../README.md#documentation-technique) · [Études de cas](../README.md#études-de-cas) · [Configurations](../configs/README.md)

Quand je crée une VM, je pars toujours du même modèle Debian dans Proxmox. Une fois la machine en service, je l’entretiens depuis mon poste CachyOS avec Ansible, ce qui m’évite de répéter les mêmes manipulations à chaque mise à jour.

## Déploiement initial des VM Debian

1. Je clone le modèle Debian 13 et j’adapte la mémoire, les disques et les cartes réseau au rôle de la VM.
2. Je laisse cloud-init préparer la machine au premier démarrage, notamment le compte et l’accès par clé publique. Pour la configuration réseau permanente, j’utilise les fichiers `.network` de Debian et je vérifie lequel a été retenu, parce qu’une ancienne configuration générée a déjà pris le dessus sur la mienne.
3. Je définis un alias SSH sur mon poste, je vérifie le passage par le bastion et je reprends cet alias dans l’inventaire Ansible.

Je garde la création des VM et le déploiement des applications à part. Pour la maintenance, j’utilise des playbooks, des fichiers YAML où je décris les tâches qu’Ansible doit exécuter. Comme Ansible se connecte en SSH et lance ses modules à la demande avec Python sur les VM, je n’ai pas d’agent à laisser tourner sur chacune d’elles.

## Accès SSH par le bastion

```mermaid
flowchart TD
    P["Poste personnel · Ansible"] -->|SSH| B["Bastion"]
    B -->|ProxyJump| A["VM Debian A"]
    B -->|ProxyJump| C["VM Debian B"]
    B -->|ProxyJump| D["VM Debian C"]
```

Pour joindre les trois machines de cet exemple, je définis dans ma configuration SSH un alias par VM et le passage par le [bastion SSH](reseau.md#administration-des-vm-par-le-bastion-ssh), qui relaie mes connexions. Comme je reprends ces alias dans l’inventaire Ansible, je n’ai qu’un endroit où corriger une adresse quand elle change.

Pour éviter de saisir la phrase de passe de ma clé à chaque connexion, j’utilise `ssh-agent`, qui garde ma clé déverrouillée en mémoire pendant la session. En cas de problème, `ssh-add -l` me permet de vérifier que mon terminal accède bien à l’agent et aux clés chargées.

Pour éviter de couper l’accès aux autres VM en plein milieu d’une opération, le bastion est isolé dans son propre groupe au sein de [l’inventaire](../configs/ansible/inventory.example.yml). Comme les playbooks ciblent uniquement le groupe `debian_vms`, le bastion n’est jamais mis à jour ni redémarré par erreur.

## Gestion des mises à jour et des redémarrages avec Ansible

J’ai réparti la maintenance courante entre deux playbooks configurés avec `serial: 1` pour traiter les VM une par une et limiter les interruptions simultanées.

### 1. Mise à jour des paquets

Dans `update.yml`, je confie la mise à niveau au module APT d’Ansible, puis je vérifie en fin d’exécution si Debian a créé `/var/run/reboot-required` pour signaler qu’un redémarrage est nécessaire.

```yaml
- name: Actualiser le cache APT et mettre le système à niveau
  ansible.builtin.apt:
    update_cache: true
    upgrade: dist
    cache_valid_time: 3600
    autoremove: true
  register: apt_upgrade
```

Avec `cache_valid_time: 3600`, Ansible réutilise le cache APT s’il date de moins d’une heure. L’option `autoremove` permet également de supprimer les dépendances devenues inutiles.

Avant une mise à jour, je peux utiliser `--check --diff` pour examiner les changements prévus par les modules compatibles. C’est notamment ce qui m’a permis de repérer la suppression prévue d’un ancien noyau.

### 2. Redémarrage des VM concernées

Lorsque je suis prêt à interrompre les services, `reboot-required.yml` vérifie la présence du fichier, affiche les paquets listés dans `/var/run/reboot-required.pkgs`, puis redémarre uniquement les VM concernées.

```yaml
- name: Redémarrer la VM
  ansible.builtin.reboot:
    msg: "Redémarrage après mises à jour système"
    reboot_timeout: 600
  when: reboot_required.stat.exists
```

## Validation des playbooks et déploiement de clés SSH

J’ai testé les deux playbooks sur une VM qui venait de recevoir un nouveau noyau. Le premier a détecté le besoin de redémarrer après la mise à jour du noyau, puis le second a redémarré la VM.

J’ai également utilisé le module `authorized_key` pour déployer la clé publique de mon PC portable sur les neuf VM Debian de l’inventaire de l’époque. L’objectif était de pouvoir administrer l’ensemble du parc à distance grâce au VPN, une VM qui a depuis été [abandonnée](evolution.md#accès-distant-avec-wireguard).

## Ordre de démarrage et dépendances des VM

J’ai configuré l’ordre de démarrage des VM dans Proxmox et testé un redémarrage complet du serveur physique. À l’intérieur d’une VM, d’autres dépendances entrent en jeu. Kopia attend le [montage du disque USB](sauvegardes.md#déploiement-du-service-kopia) et Docker attend [les permissions du GPU](architecture.md#accès-au-gpu-dans-la-vm-jellyfin) dans la VM média.

Pour l’instant, je réserve Ansible à la maintenance des VM Debian et je mets à jour les applications Docker Compose séparément. Si un montage ou un conteneur ne revient pas après un redémarrage, je n’ai pas de supervision dédiée pour m’en avertir.
