#!/bin/sh
# Card viva desde el plugin (PreToolUse, PostToolUse y Stop; registrado en hooks/hooks.json).
#
# Corre el mismo hook que deja la app de Mac y la línea de ob (core/en-vivo/hook.sh, copia byte a
# byte de scripts/en-vivo/hook.sh que hace npm run ob:generar). Ese hook no tiene URL por defecto a
# propósito; acá se resuelve como el resto del plugin: ONEBRAIN_URL, ONE_BRAIN_URL, el servidor de
# la llave (~/.config/one-brain/servidor) y, si no hay nada, la de producción (capture-lib.sh).
#
# Sin una tarea en la copia (.onebrain-tarea, que escribe core/en-vivo/tarea-auto.sh cuando el agente
# pasa una tarea a en_curso) el hook sale sin hacer nada. Y si la app o la línea de ob ya lo registraron en settings.json para
# ese evento, éste no corre, para que cada evento llegue una sola vez.
#
# Nunca frena a Claude: sale 0 y no escribe nada.
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
HOOK="$DIR/../core/en-vivo/hook.sh"
[ -f "$HOOK" ] || exit 0
# Sin la variable, un trabajador de Orca (su copia tiene .onebrain-tarea) usa la llave del Claude del
# dueño, guardada en ~/.config/one-brain/agente-claude-token (3-dic-2026: los trabajadores no movían la
# card). Sólo si el archivo es del usuario y nadie más lo lee (600). La llave no se imprime nunca.
[ -f "$DIR/tarea-lib.sh" ] || exit 0
. "$DIR/tarea-lib.sh"
# La tarea: ONEBRAIN_TAREA, o .onebrain-tarea en el proyecto o en la raíz del repo si la sesión arrancó
# en una subcarpeta. Se le pasa al hook ya leída (core/en-vivo/hook.sh sólo mira CLAUDE_PROJECT_DIR).
if [ -z "${ONEBRAIN_TAREA:-}" ] && ob_buscar_tarea "${CLAUDE_PROJECT_DIR:-.}"; then
  ONEBRAIN_TAREA=$OB_TAREA_ID
  export ONEBRAIN_TAREA
  if [ -z "${ONEBRAIN_TEAM:-}" ] && [ -n "$OB_TAREA_TEAM" ]; then ONEBRAIN_TEAM=$OB_TAREA_TEAM; export ONEBRAIN_TEAM; fi
fi
# Sin llave de agente, la de la persona (instalador de un comando, 9-dic-2026): el servidor la cuenta
# como su presencia con Claude Code, la misma que deja brain_tarea por el MCP del plugin.
# La llave de la persona va sólo al servidor guardado con ella (~/.config/one-brain/servidor) o a
# producción, nunca al de ONEBRAIN_URL: esa variable la puede poner el settings.json de un repo clonado.
LLAVE_DE_PERSONA=
if [ -z "${ONEBRAIN_AGENTE_TOKEN:-}" ]; then
  [ -n "${ONEBRAIN_TAREA:-}" ] || exit 0
  if ob_llave_agente; then :; elif ob_llave_persona; then LLAVE_DE_PERSONA=1; else exit 0; fi
  ONEBRAIN_AGENTE_TOKEN=$OB_LLAVE
  export ONEBRAIN_AGENTE_TOKEN
fi
ONEBRAIN_CLIENTE=claude-code
export ONEBRAIN_CLIENTE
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
if [ -n "$LLAVE_DE_PERSONA" ]; then
  ONEBRAIN_URL=$(ONEBRAIN_URL= ONE_BRAIN_URL= ob_url_servidor)
else
  ONEBRAIN_URL=$(ob_url_servidor)
fi
export ONEBRAIN_URL
printf '%s' "$ENTRADA" | sh "$HOOK" >/dev/null 2>&1 || true
exit 0
