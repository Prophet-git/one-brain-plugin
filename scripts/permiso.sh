#!/bin/sh
# Aprobar permisos desde el celular, desde el plugin (PermissionRequest con matcher Bash, registrado
# en hooks/hooks.json, timeout 300 s; #14 de la vuelta 7).
#
# Corre core/en-vivo/permiso.sh (copia byte a byte de scripts/en-vivo/permiso.sh que hace
# npm run ob:generar) con la URL de One Brain resuelta como en en-vivo.sh, y deja pasar su stdout:
# es la decisión para Claude Code. Sin la llave de un agente no hace nada: en la sesión de una
# persona, Claude Code pregunta en la terminal como siempre.
#
# Nunca frena a Claude con un allow propio: si algo falla, sale 0 sin escribir nada.
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
HOOK="$DIR/../core/en-vivo/permiso.sh"
[ -f "$HOOK" ] || exit 0
[ -n "${ONEBRAIN_AGENTE_TOKEN:-}" ] || exit 0
url="${ONEBRAIN_URL:-${ONE_BRAIN_URL:-}}"
if [ -z "$url" ] && [ -f "$HOME/.config/one-brain/servidor" ]; then
  url=$(head -n 1 "$HOME/.config/one-brain/servidor" | tr -d '[:space:]')
  case "$url" in http://*|https://*) ;; *) url= ;; esac
fi
ONEBRAIN_URL="${url:-https://onebrain.prophet.lat}"
export ONEBRAIN_URL
sh "$HOOK" 2>/dev/null || true
exit 0
