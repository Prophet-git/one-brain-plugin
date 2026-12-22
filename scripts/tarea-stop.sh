#!/bin/sh
# Stop: con un PR abierto, la tarea de la copia pasa sola a en_revision (tareas omniscientes, pieza 4
# del plan, 3-dic-2026).
#
# Corre si la copia tiene .onebrain-tarea (en la carpeta del proyecto o en la raíz del repo) y la rama
# actual tiene un PR abierto que no es borrador (gh pr view, con tope de tiempo). Entonces:
#   1. lee el estado de la tarea (brain_tareas vista=tarea) y
#   2. sólo si está en sigue o en_curso, la mueve (brain_tarea op=estado estado=en_revision, con el link
#      del PR en la fuente). Una tarea que ya avanzó (en_revision, hecho, bloqueado) no se toca nunca.
# Las dos llamadas van por POST /api/mcp, la misma puerta que `ob tarea mover`: no hay una ruta REST
# para mover una tarea con la llave de un agente (/api/panel/tareas/:id es de la sesión del panel).
#
# Una vez por PR: con el estado leído (y el envío, si correspondía, contestado) anota tarea y PR en
# ${XDG_STATE_HOME:-~/.local/state}/one-brain/tarea-revision/<tarea>, y no vuelve a preguntar con el
# mismo PR (si una persona la devuelve a en_curso, el hook no la rebota). Si la lectura falla o el
# servidor no contesta, no se manda ni se anota: la próxima vuelta reintenta.
#
# Llave: ONEBRAIN_AGENTE_TOKEN o ~/.config/one-brain/agente-claude-token (600, del usuario), igual que
# en-vivo.sh. Va a curl por un descriptor, nunca en argv, y gh no la ve.
#
# Sin gh, sin python3, sin red o con cualquier error: sale 0 sin decir nada. Nunca frena a Claude.
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ -r "$DIR/tarea-lib.sh" ] || exit 0
. "$DIR/tarea-lib.sh"
cat >/dev/null 2>&1

PROY="${CLAUDE_PROJECT_DIR:-$(pwd)}"
ob_buscar_tarea "$PROY" || exit 0
command -v gh >/dev/null 2>&1 || exit 0
command -v python3 >/dev/null 2>&1 || exit 0
command -v curl >/dev/null 2>&1 || exit 0

# El PR de la rama, sólo si está abierto y no es borrador. gh corre sin la llave en su entorno y con
# 8 s de tope (macOS no trae `timeout`).
PR=$(cd "$PROY" 2>/dev/null && python3 -I -c '
import json, os, subprocess, sys
env = {k: v for k, v in os.environ.items() if k != "ONEBRAIN_AGENTE_TOKEN"}
try:
    r = subprocess.run(["gh", "pr", "view", "--json", "state,isDraft,url"], capture_output=True, text=True, timeout=8, env=env)
    d = json.loads(r.stdout) if r.returncode == 0 else {}
except Exception:
    sys.exit(0)
d = d if isinstance(d, dict) else {}
u = d.get("url")
if d.get("state") == "OPEN" and d.get("isDraft") is not True and isinstance(u, str) and u.startswith("https://") and len(u) < 250 and not any(c.isspace() for c in u):
    print(u)
' 2>/dev/null)
[ -n "$PR" ] || exit 0

MARCAS="${XDG_STATE_HOME:-$HOME/.local/state}/one-brain/tarea-revision"
MARCA="$MARCAS/$OB_TAREA_ID"
[ "$(head -n 1 "$MARCA" 2>/dev/null)" = "$PR" ] && exit 0

# A dónde va, antes de leerla: después ya no se sabe si vino de la variable o del archivo.
URL=$(ob_url_de_llave) || exit 0
ob_llave_agente || exit 0

# mcp <id> <tool> <argumentos JSON>: un tools/call suelto (el transporte no tiene sesión). Imprime el
# cuerpo de la respuesta y, en la última línea, el estado HTTP. La llave va por un descriptor y no en
# los argumentos de curl: en Linux /proc/<pid>/cmdline lo lee cualquier usuario (revisión del #160).
mcp() {
  _cuerpo=$(OB_ID="$1" OB_TOOL="$2" OB_ARGS="$3" python3 -I -c '
import json, os
print(json.dumps({"jsonrpc": "2.0", "id": int(os.environ["OB_ID"]), "method": "tools/call",
                  "params": {"name": os.environ["OB_TOOL"], "arguments": json.loads(os.environ["OB_ARGS"])}}))
') || return 1
  printf '%s' "$_cuerpo" | ob_curl -s --max-time 8 -w '\n%{http_code}' -X POST "$URL/api/mcp" \
    -H @/dev/fd/3 -H "Content-Type: application/json" -H "Accept: application/json, text/event-stream" \
    -H "mcp-protocol-version: 2025-06-18" -H "x-onebrain-client: claude" -H "x-onebrain-sin-reglas: 1" \
    --data-binary @- 3<<EOF
Authorization: Bearer $OB_LLAVE
EOF
}

# leer <id> <modo>: lee la respuesta de mcp por stdin. modo=estado imprime el estado de la tarea y
# sale 0 sólo si es uno de los cinco; modo=envio sale 0 si el servidor contestó la tool (aceptada, o
# rechazada por algo que no cambia turno a turno), y 1 sin respuesta, con un estado HTTP que no es
# 200, con algo que no es JSON-RPC o con el límite de pedidos de la tool. La respuesta puede venir
# como JSON o como SSE (líneas data:), y el JSON de la tool dentro del sobre <memoria-de-la-empresa>.
leer() {
  python3 -I -c '
import json, sys
ident, modo = int(sys.argv[1]), sys.argv[2]
LIMITE = "Demasiadas solicitudes en poco tiempo."
ESTADOS = ("sigue", "en_curso", "en_revision", "bloqueado", "hecho")
lineas = sys.stdin.read().split("\n")
if not lineas or lineas[-1].strip() != "200":
    sys.exit(1)
cuerpo = "\n".join(lineas[:-1])
def objetos(texto):
    """Los objetos JSON del texto, en orden: el de la tool viene después del aviso del sobre."""
    dec, i = json.JSONDecoder(), texto.find("{")
    while i != -1:
        try:
            o, fin = dec.raw_decode(texto, i)
            yield o
            i = texto.find("{", fin)
        except ValueError:
            i = texto.find("{", i + 1)
for t in [l[5:].strip() for l in cuerpo.split("\n") if l.startswith("data:")] or [cuerpo]:
    try:
        m = json.loads(t)
    except Exception:
        continue
    if not isinstance(m, dict) or m.get("id") != ident or not isinstance(m.get("result"), dict):
        continue
    r = m["result"]
    textos = [c.get("text", "") for c in r.get("content") or [] if isinstance(c, dict)]
    datos = [o for x in textos for o in objetos(x) if isinstance(o, dict)]
    if any(isinstance(d.get("error"), str) and d["error"].startswith(LIMITE) for d in datos):
        sys.exit(1)
    if modo == "envio":
        sys.exit(0)
    if r.get("isError"):
        sys.exit(1)
    for d in datos:
        t = d.get("tarea")
        if isinstance(t, dict) and t.get("estado") in ESTADOS:
            print(t["estado"])
            sys.exit(0)
    sys.exit(1)
sys.exit(1)
' "$1" "$2" 2>/dev/null
}

TEAM_JSON=""
[ -n "$OB_TAREA_TEAM" ] && TEAM_JSON=", \"team\": \"$OB_TAREA_TEAM\""

# 1. El estado real. Sin él no se manda nada ni se anota.
ESTADO=$(mcp 2 brain_tareas "{\"vista\": \"tarea\", \"id\": \"$OB_TAREA_ID\"$TEAM_JSON}" | leer 2 estado) || exit 0

# 2. Sólo una tarea que todavía no avanzó pasa a revisión.
case "$ESTADO" in
  sigue|en_curso)
    ARGS=$(OB_PR="$PR" python3 -I -c 'import json, os; print(json.dumps("PR abierto: " + os.environ["OB_PR"]))') || exit 0
    mcp 1 brain_tarea "{\"op\": \"estado\", \"id\": \"$OB_TAREA_ID\", \"estado\": \"en_revision\", \"fuente\": $ARGS$TEAM_JSON}" | leer 1 envio || exit 0
    ;;
esac

mkdir -p "$MARCAS" 2>/dev/null && printf '%s\n' "$PR" > "$MARCA" 2>/dev/null
exit 0
