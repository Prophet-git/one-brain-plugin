#!/bin/sh
# Hook de Claude Code para la card viva de One Brain (PreToolUse, PostToolUse, Stop y Notification
# con permission_prompt: el agente espera que una persona apruebe una tool).
# Lee el JSON del hook por stdin, lo recorta a lo que no es sensible y lo manda a
# POST $ONEBRAIN_URL/api/agente/eventos con la llave del agente.
#
# Qué sale: el evento, el nombre de la tool, el tool_use_id, el session_id y un resumen chico
# (el nombre del archivo en Read/Edit/Write, el programa en Bash: "git", "npm"). Nunca el
# tool_input entero, ni el comando, ni la respuesta, ni el último mensaje. De un Notification sólo
# sale que espera un permiso (el texto del aviso no viaja; la tool la sabe el PreToolUse de antes).
#
# Variables:
#   ONEBRAIN_URL            la base de One Brain (sin default a propósito: nada va a producción
#                           sin decirlo). Ej: http://localhost:3123
#   ONEBRAIN_AGENTE_TOKEN   la llave del agente (ob_ag_…), o la de la persona (ob_…): ahí el servidor
#                           cuenta el evento como su presencia en la tarea.
#   ONEBRAIN_CLIENTE        opcional: el programa (claude-code, codex, cursor, gemini), como el MCP.
#   ONEBRAIN_TAREA          el id de la tarea activa. Si falta, se lee de
#                           $CLAUDE_PROJECT_DIR/.onebrain-tarea (el id; una segunda línea opcional
#                           con el slug del team, si ONEBRAIN_TEAM no vino).
#   ONEBRAIN_TEAM           opcional: el slug del team si la tarea es de otro team del dueño.
#
# Nunca frena a Claude: sin variables, sin red o con un error, sale 0 sin decir nada.
command -v python3 >/dev/null 2>&1 || exit 0
command -v curl >/dev/null 2>&1 || exit 0
[ -n "${ONEBRAIN_URL:-}" ] && [ -n "${ONEBRAIN_AGENTE_TOKEN:-}" ] || exit 0
tarea="${ONEBRAIN_TAREA:-}"
if [ -z "$tarea" ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -f "$CLAUDE_PROJECT_DIR/.onebrain-tarea" ]; then
  tarea=$(head -n 1 "$CLAUDE_PROJECT_DIR/.onebrain-tarea" | tr -d '[:space:]')
  # La segunda línea, si está, es el team de la tarea (otro team del dueño).
  if [ -z "${ONEBRAIN_TEAM:-}" ]; then
    ONEBRAIN_TEAM=$(sed -n 2p "$CLAUDE_PROJECT_DIR/.onebrain-tarea" | tr -d '[:space:]')
    case "$ONEBRAIN_TEAM" in *[!a-z0-9_-]*) ONEBRAIN_TEAM= ;; esac
  fi
fi
[ -n "$tarea" ] || exit 0

cuerpo=$(ONEBRAIN_TAREA="$tarea" python3 -I -c '
import json, os, re, shlex, sys
try:
    h = json.load(sys.stdin)
except Exception:
    sys.exit(1)
ev = h.get("hook_event_name")
if ev not in ("PreToolUse", "PostToolUse", "Stop", "Notification"):
    sys.exit(1)
if ev == "Notification" and h.get("notification_type") != "permission_prompt":
    sys.exit(1)
out = {"tarea_id": os.environ["ONEBRAIN_TAREA"], "hook_event_name": ev}
for k in ("session_id", "tool_use_id", "tool_name"):
    v = h.get(k)
    if isinstance(v, str) and v:
        out[k] = v[:200]
tool, ti = h.get("tool_name"), h.get("tool_input")
resumen = None
if ev in ("PreToolUse", "PostToolUse") and isinstance(ti, dict):
    ruta = ti.get("file_path") or ti.get("notebook_path") or ti.get("path")
    if tool in ("Read", "Edit", "Write", "MultiEdit", "NotebookEdit") and isinstance(ruta, str):
        resumen = os.path.basename(ruta)
    elif tool == "Bash" and isinstance(ti.get("command"), str):
        # Sólo el programa: la primera palabra que no es una asignación (FOO=1 npm test -> npm).
        try:
            partes = shlex.split(ti["command"])
        except ValueError:
            partes = []
        for p in partes:
            if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", p):
                resumen = os.path.basename(p)
                break
if resumen:
    out["resumen"] = re.sub(r"\s+", " ", resumen)[:80]
print(json.dumps(out))
') || exit 0

url="$ONEBRAIN_URL/api/agente/eventos"
[ -n "${ONEBRAIN_TEAM:-}" ] && url="$url?team=$ONEBRAIN_TEAM"
# La llave va por un descriptor y no en los argumentos de curl: en Linux /proc/<pid>/cmdline lo lee
# cualquier usuario (revisión del #160, 3-dic-2026).
# ONEBRAIN_CLIENTE (opcional): el programa, como el header del MCP (x-onebrain-client). Con la llave de
# una persona el servidor arma su presencia con ese programa ("Bauti con Claude").
cliente=
case "${ONEBRAIN_CLIENTE:-}" in ''|*[!a-z0-9-]*) ;; *) cliente="x-onebrain-client: $ONEBRAIN_CLIENTE" ;; esac
# Sin el .curlrc (-q) ni los certificados del entorno, y por http sin proxy: la llave la ve sólo el servidor.
unset CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR SSLKEYLOGFILE
case "$ONEBRAIN_URL" in http://*) NO_PROXY='*'; no_proxy='*'; export NO_PROXY no_proxy ;; esac
printf '%s' "$cuerpo" | curl -q -s -o /dev/null --max-time 3 -X POST "$url" \
  -H @/dev/fd/3 -H "Content-Type: application/json" --data-binary @- 3<<EOF || true
Authorization: Bearer $ONEBRAIN_AGENTE_TOKEN
$cliente
EOF
exit 0
