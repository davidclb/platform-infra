# shellcheck shell=bash disable=SC2139,SC1090  # expand-at-definition is intended; completion is generated
# /etc/profile.d/homelab.sh — shell environment for the k3s VMs (master + worker).
# Managed by OpenTofu (terraform/files/homelab-profile.sh, injected by cloud-init).
# Do not edit on the VM: the next rebuild overwrites it. Change it in Git.

# bash + interactive shells only (profile.d is also read by sh/dash and by `ssh host cmd`)
[ -n "${BASH_VERSION:-}" ] || return 0
case $- in *i*) ;; *) return 0 ;; esac

# --- History: big, timestamped, shared between sessions (useful for the ops journal)
export HISTSIZE=50000 HISTFILESIZE=100000
export HISTTIMEFORMAT='%F %T  '
export HISTCONTROL=ignoreboth
shopt -s histappend
export EDITOR=vim

alias ll='ls -alF'
alias ..='cd ..'

# --- Node role: k3s server (master) or k3s agent (worker). Nothing until Ansible has installed k3s.
if [ -f /etc/systemd/system/k3s.service ]; then
  K3S_ROLE=server; K3S_UNIT=k3s
elif [ -f /etc/systemd/system/k3s-agent.service ]; then
  K3S_ROLE=agent; K3S_UNIT=k3s-agent
else
  K3S_ROLE=none
fi
export K3S_ROLE

if [ "$K3S_ROLE" != none ]; then
  alias k3slogs="sudo journalctl -u $K3S_UNIT -f"
  alias k3sstatus="systemctl status $K3S_UNIT --no-pager"
  alias crictl='sudo k3s crictl'            # containers on this node (works on master and worker)
fi

# --- kubectl (master only: the API kubeconfig lives there)
# /etc/rancher/k3s/k3s.yaml is root-only (0600). It is copied to ~/.kube/config (0600, owned by
# the user) instead of loosening it with --write-kubeconfig-mode 644. It is re-copied when k3s
# rewrites it (cert rotation, reinstall).
if [ "$K3S_ROLE" = server ] && command -v kubectl >/dev/null 2>&1; then
  if [ ! -s "$HOME/.kube/config" ] || sudo -n test /etc/rancher/k3s/k3s.yaml -nt "$HOME/.kube/config"; then
    mkdir -p "$HOME/.kube" && chmod 700 "$HOME/.kube"
    sudo -n install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml "$HOME/.kube/config" 2>/dev/null
  fi
  export KUBECONFIG="$HOME/.kube/config"

  alias k=kubectl
  if [ -r /usr/share/bash-completion/bash_completion ]; then
    source <(kubectl completion bash)
    complete -o default -F __start_kubectl k
  fi

  alias kgp='kubectl get pods -A'
  alias kgn='kubectl get nodes -o wide'
  alias kbad='kubectl get pods -A --no-headers | grep -vE "Running|Completed"'
  alias kev='kubectl get events -A --sort-by=.lastTimestamp | tail -25'
  alias kks='kubectl -n flux-system get kustomizations'
  alias khr='kubectl get helmreleases -A'
  alias kapps='kubectl -n argocd get applications'
  alias kflux='kubectl -n flux-system annotate gitrepository flux-system reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite'
fi

# --- Prompt: user@host [role] dir, in red on the master (the API lives there)
if [ "$K3S_ROLE" = server ]; then _c='\[\e[1;31m\]'; else _c='\[\e[1;32m\]'; fi
PS1="${_c}\u@\h\[\e[0m\] [${K3S_ROLE}] \[\e[1;34m\]\w\[\e[0m\]\$ "
unset _c
