#!/bin/sh
# Attend que le GPU soit prêt avec les bons droits, sans les modifier.
device=/dev/dri/renderD128

# Retrouver le groupe local au lieu de publier un GID propre à la VM.
render_gid=$(getent group render | cut -d: -f3)
case "$render_gid" in
    ''|*[!0-9]*) echo "Groupe render introuvable ou invalide." >&2; exit 1 ;;
esac
expected="0:$render_gid:660"

# L'existence du périphérique ne garantit pas encore ses permissions.
attempt=0
while [ "$attempt" -lt 60 ]; do
    if [ -c "$device" ] && current=$(stat -c '%u:%g:%a' "$device"); then
        if [ "$current" = "$expected" ]; then
            echo "GPU prêt, permissions vérifiées."
            exit 0
        fi
    fi
    attempt=$((attempt + 1))
    sleep 1
done

echo "GPU absent ou permissions incorrectes après une minute." >&2
exit 1
