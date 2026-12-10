#!/bin/sh
# SessionStart de CLAUDE CODE — adaptador.
#
# El arranque (qué se le pide al server, en qué orden se ensambla, el presupuesto de caracteres,
# la instrucción de atribución, la telemetría de entrega) vive en core/scripts/session-start-lib.sh:
# es One Brain, no el programa que lo hospeda. Acá quedan SOLO las diferencias de este host.
# De las cuatro, Claude Code usa tres:
#
#   - Token para las tools: no hace falta hacer nada. El server MCP lo resuelve solo en cada
#     conexión con scripts/headers.sh (headersHelper), que Codex no tiene — por eso allá el
#     arranque tiene que reconciliarlo a mano y acá no.
#   - Canal de guardado que se le informa al modelo: el PUENTE de comandos/, no el bin del core.
#     Es la misma ruta que usan las skills ("${CLAUDE_PLUGIN_ROOT}/comandos/..."). Hasta el
#     4-dic-2026 era bin/, que claude.ai y Cowork no instalan; una sesión abierta con la ruta
#     vieja sigue andando mientras la caché de esa versión quede en disco.
#   - Header x-client: claude.
#   - Emisión: stdout en TEXTO PLANO. Para SessionStart, lo que el hook escribe en stdout se
#     agrega al contexto tal cual. Sin escapado no hay nada que romper — y este script emitía
#     JSON antes: el brief trae comillas y saltos de línea reales, el JSON quedaba inválido y
#     Claude Code lo descartaba o mostraba el andamiaje crudo en pantalla.
#
# Silencioso ante cualquier fallo (nunca bloquea el arranque).
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# Las librerías compartidas viven en core/ (fuente única, copiada acá por scripts/sync-core.sh).
[ -r "$DIR/../core/scripts/capture-lib.sh" ] || exit 0
. "$DIR/../core/scripts/capture-lib.sh"
[ -r "$DIR/../core/scripts/session-start-lib.sh" ] || exit 0
. "$DIR/../core/scripts/session-start-lib.sh"

OB_PKG_ROOT="$DIR/.."
OB_SAVE_BIN="$DIR/../comandos/onebrain-save"
OB_CLIENT=claude

# Deja el auto-update del marketplace prendido, una sola vez y en silencio. Es específico de
# Claude Code (Codex no tiene extraKnownMarketplaces), por eso vive acá en el adaptador y no
# en core/. Sale en el primer `[ -f marca ]` en todas las sesiones menos la primera.
[ -x "$DIR/enable-autoupdate.sh" ] && "$DIR/enable-autoupdate.sh" >/dev/null 2>&1

# Deja los comandos a mano en ~/.local/bin. La ruta de la caché lleva el número de versión
# adentro, así que sin esto nadie puede escribir `onebrain-secret` sin ir a buscarla.
[ -x "$DIR/link-bins.sh" ] && "$DIR/link-bins.sh" >/dev/null 2>&1

# Los comandos en el PATH de los Bash de la sesión, como hacía bin/. Claude Code sumaba bin/ al PATH
# solo, después del de la persona para no tapar nada; comandos/ no (bin/ se mudó el 4-dic-2026
# porque claude.ai y Cowork no instalan un plugin con bin/). Se suma por CLAUDE_ENV_FILE, el mismo
# canal que ya usa ob_fijar_cerebro_de_sesion, y al final del PATH, igual que bin/. Sin esto, un
# `onebrain-secret` o un `onebrain-save` pelado que nombra el servidor dependía de ~/.local/bin.
if [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  OB_COMANDOS=$(CDPATH= cd -- "$DIR/../comandos" 2>/dev/null && pwd)
  case "$OB_COMANDOS" in
    ""|*\'*) ;;   # sin carpeta, o una comilla simple que rompería el export: no se toca
    *) grep -qF "'$OB_COMANDOS'" "$CLAUDE_ENV_FILE" 2>/dev/null \
         || printf "export PATH=\"\$PATH\":'%s'\n" "$OB_COMANDOS" >> "$CLAUDE_ENV_FILE" 2>/dev/null ;;
  esac
fi

ob_session_start

# Semana: UNA línea sólo si dejó de subir las sesiones o el server rechazó algo, con el comando que
# lo arregla. Si está todo bien (o la Mac no tiene python3) no agrega nada.
SEMANA_AVISO=""
[ -x "$DIR/../comandos/onebrain-semana-push" ] && SEMANA_AVISO=$("$DIR/../comandos/onebrain-semana-push" --aviso 2>/dev/null)
[ -n "$SEMANA_AVISO" ] && OB_STDOUT="${OB_STDOUT}
${SEMANA_AVISO}"

printf '%s' "$OB_STDOUT"
exit 0
