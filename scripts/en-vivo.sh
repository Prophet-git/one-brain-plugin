#!/bin/sh
# Card viva desde el plugin (PreToolUse, PostToolUse y Stop; registrado en hooks/hooks.json).
#
# Corre el mismo hook que deja la app de Mac y la línea de ob (core/en-vivo/hook.sh, copia byte a
# byte de scripts/en-vivo/hook.sh que hace npm run ob:generar). Ese hook no tiene URL por defecto a
# propósito; acá se resuelve como el resto del plugin: ONEBRAIN_URL, ONE_BRAIN_URL, el servidor de
# la llave (~/.config/one-brain/servidor) y, si no hay nada, la de producción (capture-lib.sh).
#
# Sin la llave de un agente (ONEBRAIN_AGENTE_TOKEN) ni una tarea en la copia (.onebrain-tarea) el hook
# sale sin hacer nada: en la sesión de una persona no manda nada. Y si la app o la línea de ob ya lo registraron en settings.json para
# ese evento, éste no corre, para que cada evento llegue una sola vez.
#
# Nunca frena a Claude: sale 0 y no escribe nada.
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
HOOK="$DIR/../core/en-vivo/hook.sh"
[ -f "$HOOK" ] || exit 0
# Sin la variable, un trabajador de Orca (su copia tiene .onebrain-tarea) usa la llave del Claude del
# dueño, guardada en ~/.config/one-brain/agente-claude-token (3-dic-2026: los trabajadores no movían la
# card). Sólo si el archivo es del usuario y nadie más lo lee (600). La llave no se imprime nunca.
if [ -z "${ONEBRAIN_AGENTE_TOKEN:-}" ]; then
  LLAVE_ARCHIVO="$HOME/.config/one-brain/agente-claude-token"
  [ -n "${ONEBRAIN_TAREA:-}" ] || [ -f "${CLAUDE_PROJECT_DIR:-.}/.onebrain-tarea" ] || exit 0
  [ -f "$LLAVE_ARCHIVO" ] || exit 0
  command -v python3 >/dev/null 2>&1 || exit 0
  python3 -I -c 'import os, sys; st = os.stat(sys.argv[1]); sys.exit(0 if st.st_uid == os.getuid() and not st.st_mode & 0o077 else 1)' "$LLAVE_ARCHIVO" || exit 0
  ONEBRAIN_AGENTE_TOKEN=$(head -n 1 "$LLAVE_ARCHIVO" | tr -d '[:space:]')
  [ -n "$ONEBRAIN_AGENTE_TOKEN" ] || exit 0
  export ONEBRAIN_AGENTE_TOKEN
fi
AJUSTES="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
ENTRADA=$(cat)
# Por evento: si settings.json ya registra el hook de la app o de ob PARA ESTE evento, éste no corre.
# La app de Mac todavía registra sólo PreToolUse, PostToolUse y Stop: el Notification del permiso
# (#3 de la vuelta 7) lo manda el plugin hasta que la app lo sume.
if [ -f "$AJUSTES" ] && grep -q '\.config/one-brain/en-vivo/hook\.sh' "$AJUSTES" 2>/dev/null; then
  command -v python3 >/dev/null 2>&1 || exit 0
  printf '%s' "$ENTRADA" | python3 -I -c '
import json, sys
try:
    ev = json.load(sys.stdin).get("hook_event_name")
    h = json.load(open(sys.argv[1])).get("hooks", {}).get(ev, [])
except Exception:
    sys.exit(0)
marca = ".config/one-brain/en-vivo/hook.sh"
sys.exit(0 if any(marca in str(x.get("command", "")) for g in h for x in g.get("hooks", [])) else 1)
' "$AJUSTES" && exit 0
fi
url="${ONEBRAIN_URL:-${ONE_BRAIN_URL:-}}"
if [ -z "$url" ] && [ -f "$HOME/.config/one-brain/servidor" ]; then
  url=$(head -n 1 "$HOME/.config/one-brain/servidor" | tr -d '[:space:]')
  case "$url" in http://*|https://*) ;; *) url= ;; esac
fi
ONEBRAIN_URL="${url:-https://onebrain.prophet.lat}"
export ONEBRAIN_URL
printf '%s' "$ENTRADA" | sh "$HOOK" >/dev/null 2>&1 || true
exit 0
