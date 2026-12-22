#!/bin/sh
# Lo vivo desde el plugin (PreToolUse, PostToolUse, Stop, SessionEnd y el aviso de permiso; registrado en
# hooks/hooks.json).
#
# Corre el mismo hook que deja la app de Mac y la línea de ob (core/en-vivo/hook.sh, copia byte a
# byte de scripts/en-vivo/hook.sh que hace npm run ob:generar). Ese hook no tiene URL por defecto a
# propósito; acá la da ob_url_de_llave (tarea-lib.sh): el servidor guardado con la llave o producción.
#
# Con una tarea en la copia (.onebrain-tarea, que escribe core/en-vivo/tarea-auto.sh cuando el agente pasa
# una tarea a en_curso) mueve su card. Sin tarea, avisa que la persona trabaja en el proyecto de ese repo,
# si es de su team (tarea 11f37ee6): qué sale y qué no, en la cabecera del hook. Si la app o la línea de ob
# ya lo registraron en settings.json para ese evento y tienen con qué mandarlo, éste no corre, para que
# cada evento llegue una sola vez.
#
# Nunca frena a Claude: sale 0 y no escribe nada.
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
HOOK="$DIR/../core/en-vivo/hook.sh"
[ -f "$HOOK" ] || exit 0
COMANDO=$(CDPATH= cd -- "$DIR/../comandos" 2>/dev/null && pwd)/onebrain-presencia
ENTRADA=$(cat)
# La orden de onebrain-presencia. Va como argumento: los hooks no pasan ninguno, y una variable la puede
# poner el settings.json de un repo.
ORDEN=
case "${1:-}" in ver|apagar|prender) ORDEN=$1 ;; esac
VIEJA="$HOME/.config/one-brain/en-vivo/hook.sh"
case "$ORDEN$ENTRADA" in
  *'"hook_event_name":"SessionStart"'*|ver*|apagar*|prender*)
    # El aviso nombra ~/.local/bin/onebrain-presencia: que ya esté (session-start.sh corre a la vez).
    [ -x "$HOME/.local/bin/onebrain-presencia" ] || sh "$DIR/link-bins.sh" >/dev/null 2>&1
    # La copia del hook que dejó la app o la línea de ob puede ser de antes de que se pudiera apagar: se
    # cambia por ésta. Sólo si está; un enlace de la persona no se toca.
    if [ -f "$VIEJA" ] && [ ! -L "$VIEJA" ] && ! cmp -s "$HOOK" "$VIEJA"; then
      cp "$HOOK" "$VIEJA.$$" 2>/dev/null && chmod 755 "$VIEJA.$$" && mv -f "$VIEJA.$$" "$VIEJA" 2>/dev/null
      rm -f "$VIEJA.$$" 2>/dev/null
    fi ;;
  *'"hook_event_name":"UserPromptSubmit"'*)
    # Sólo importa si hay un aviso en pantalla esperando que la persona escriba.
    # En las dos carpetas: el hook no usa un XDG_STATE_HOME que puso el repo.
    [ -n "$(ls -A "${XDG_STATE_HOME:-$HOME/.local/state}/one-brain/avisos" 2>/dev/null)" ] \
      || [ -n "$(ls -A "$HOME/.local/state/one-brain/avisos" 2>/dev/null)" ] || exit 0 ;;
esac
# La sesión que se cierra: los hooks de SessionEnd comparten 1,5 s y el timeout que pone un plugin no los
# estira (code.claude.com/docs/en/hooks.md#sessionend-input). El aviso sigue en otra sesión de procesos,
# suelto, y éste sale ya.
case "$ENTRADA" in
  *'"hook_event_name":"SessionEnd"'*)
    if [ -z "${ONEBRAIN_SUELTO:-}" ]; then
      command -v python3 >/dev/null 2>&1 || exit 0
      printf '%s' "$ENTRADA" | ONEBRAIN_SUELTO=1 python3 -I -c '
import subprocess, sys
p = subprocess.Popen(["sh", sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
p.stdin.write(sys.stdin.buffer.read())
p.stdin.close()
' "$DIR/en-vivo.sh" >/dev/null 2>&1
      exit 0
    fi ;;
esac
# Sin la variable, un trabajador de Orca (su copia tiene .onebrain-tarea) usa la llave del Claude del
# dueño, guardada en ~/.config/one-brain/agente-claude-token (3-dic-2026: los trabajadores no movían la
# card). Sólo si el archivo es del usuario y nadie más lo lee (600). La llave no se imprime nunca.
[ -f "$DIR/tarea-lib.sh" ] || exit 0
. "$DIR/tarea-lib.sh"
# Con la llave en un archivo, ONEBRAIN_TAREA y ONEBRAIN_TEAM no cuentan: las puede poner el settings.json de
# un repo clonado, y elegirían por la persona a qué tarea va lo que hace.
[ -n "${ONEBRAIN_AGENTE_TOKEN:-}" ] || unset ONEBRAIN_TAREA ONEBRAIN_TEAM
# La tarea: ONEBRAIN_TAREA, o .onebrain-tarea en el proyecto o en la raíz del repo si la sesión arrancó
# en una subcarpeta. Se le pasa al hook ya leída (core/en-vivo/hook.sh sólo mira CLAUDE_PROJECT_DIR).
if [ -z "${ONEBRAIN_TAREA:-}" ] && ob_buscar_tarea "${CLAUDE_PROJECT_DIR:-.}"; then
  ONEBRAIN_TAREA=$OB_TAREA_ID
  export ONEBRAIN_TAREA
  if [ -z "${ONEBRAIN_TEAM:-}" ] && [ -n "$OB_TAREA_TEAM" ]; then ONEBRAIN_TEAM=$OB_TAREA_TEAM; export ONEBRAIN_TEAM; fi
fi
# Sin tarea, con el aviso de antes de la tool alcanza: el de después sale acá mismo, sin prender python
# en cada tool de cada sesión.
if [ -z "${ONEBRAIN_TAREA:-}" ]; then
  case "$ENTRADA" in *'"hook_event_name":"PostToolUse"'*) exit 0 ;; esac
fi
# Sin llave de agente, la de la persona (instalador de un comando, 9-dic-2026): el servidor la cuenta
# como su presencia con Claude Code, la misma que deja brain_tarea por el MCP del plugin.
# Lo que va sin tarea es de la persona: lleva su llave, que además ve todos sus teams. Con una llave en la
# variable no: es la de un bot con nombre propio, y la persona no está ahí.
# Una orden de onebrain-presencia es de la persona, aunque la sesión tenga otra llave en la variable: al
# apagar, esa llave dice primero que terminó su turno en la tarea, y sigue la de la persona.
if [ -n "$ORDEN" ] && [ -n "${ONEBRAIN_AGENTE_TOKEN:-}" ]; then
  if [ "$ORDEN" = apagar ] && [ -n "${ONEBRAIN_TAREA:-}" ] && URL_DE_LLAVE=$(ob_url_de_llave); then
    printf '{"hook_event_name":"Stop"}' | ONEBRAIN_URL=$URL_DE_LLAVE ONEBRAIN_CLIENTE=claude-code sh "$HOOK" "" "$COMANDO" >/dev/null 2>&1
  fi
  unset ONEBRAIN_AGENTE_TOKEN
fi
CON_VARIABLE=${ONEBRAIN_AGENTE_TOKEN:+1}
DE_ARCHIVO=archivo
[ -n "$CON_VARIABLE" ] && DE_ARCHIVO=
# A dónde va la llave se decide antes de exportarla (tarea-lib.sh). Sin destino no se manda nada; una orden
# de la persona corre igual, sin llave: apagar es de esta computadora.
URL_DE_LLAVE=$(ob_url_de_llave) || [ -n "$ORDEN" ] || exit 0
ONEBRAIN_PERSONA_TOKEN=
if [ -z "$CON_VARIABLE" ] && [ -n "$URL_DE_LLAVE" ]; then
  ob_llave_persona && ONEBRAIN_PERSONA_TOKEN=$OB_LLAVE
  if ob_llave_agente; then ONEBRAIN_AGENTE_TOKEN=$OB_LLAVE; else ONEBRAIN_AGENTE_TOKEN=$ONEBRAIN_PERSONA_TOKEN; fi
  [ -n "$ONEBRAIN_AGENTE_TOKEN" ] || [ -n "$ORDEN" ] || exit 0
fi
export ONEBRAIN_AGENTE_TOKEN ONEBRAIN_PERSONA_TOKEN
ONEBRAIN_CLIENTE=claude-code
export ONEBRAIN_CLIENTE
AJUSTES="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
# Por evento: si settings.json ya registra el hook de la app o de ob PARA ESTE evento, éste no corre (si
# no, cada evento y el aviso a la persona saldrían dos veces). Ese otro hook sale callado sin
# ONEBRAIN_AGENTE_TOKEN: ahí corre éste. Tampoco se le cede a una copia que no es
# ésta (un enlace de la persona a una versión vieja): no sabría si apagó el repo. La app de Mac no registra Notification: el del permiso (#3 de la
# vuelta 7) lo manda el plugin.
if [ -n "$CON_VARIABLE" ] && cmp -s "$HOOK" "$VIEJA" && [ -f "$AJUSTES" ] && grep -q '\.config/one-brain/en-vivo/hook\.sh' "$AJUSTES" 2>/dev/null; then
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
ONEBRAIN_URL=$URL_DE_LLAVE
export ONEBRAIN_URL
# Lo único que el hook escribe es el aviso a la persona, o la respuesta a su orden.
printf '%s' "$ENTRADA" | sh "$HOOK" "$ORDEN" "$COMANDO" "$DE_ARCHIVO" 2>/dev/null || true
exit 0
