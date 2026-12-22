#!/bin/sh
# Hook PermissionRequest de Claude Code: aprobar el permiso desde el celular del dueño (#14 de la
# vuelta 7). Cuando Claude Code está por pedir permiso para un comando de Bash, este hook le pide a
# One Brain que se lo pregunte al dueño del agente (push al celular), espera su respuesta y se la
# devuelve a Claude Code.
#
# Qué devuelve (stdout, la decisión de PermissionRequest):
#   - el dueño aprobó:                    allow, sin updatedInput ni updatedPermissions (sólo ESE pedido)
#   - el dueño denegó, o venció sin respuesta: deny, con el motivo
#   - cualquier otra cosa (sin llave de agente, servidor caído, 4xx, 5xx, JSON raro, comando que no
#     se aprueba afuera, el agente no lo tiene prendido): NADA, y Claude Code sigue como siempre
#     (pregunta en la terminal, o en -p lo niega). Nunca un allow que no sea un "aprobado" leído
#     del servidor para el id y el secreto de este pedido.
#
# Qué sale a la red: primero, sólo la pregunta "¿lo tenés prendido?". Si sí y el comando es simple
# (la misma gramática que el servidor), el nombre de la tool, el comando, la carpeta (cwd), el
# session_id y la tarea. Nunca el resto del tool_input.
#
# Tiempos: el servidor vence el pedido a los 240 s; este hook espera hasta ONEBRAIN_PERMISO_ESPERA
# (260 s); se registra con timeout 300 s.
#
# Variables: ONEBRAIN_URL (sin default a propósito), ONEBRAIN_AGENTE_TOKEN (ob_ag_…), ONEBRAIN_TAREA
# (o $CLAUDE_PROJECT_DIR/.onebrain-tarea), ONEBRAIN_TEAM opcional.
command -v python3 >/dev/null 2>&1 || exit 0
command -v curl >/dev/null 2>&1 || exit 0
[ -n "${ONEBRAIN_URL:-}" ] && [ -n "${ONEBRAIN_AGENTE_TOKEN:-}" ] || exit 0
tarea="${ONEBRAIN_TAREA:-}"
if [ -z "$tarea" ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -f "$CLAUDE_PROJECT_DIR/.onebrain-tarea" ]; then
  tarea=$(head -n 1 "$CLAUDE_PROJECT_DIR/.onebrain-tarea" | tr -d '[:space:]')
fi
# Sin el .curlrc (-q) ni los certificados del entorno, y por http sin proxy: la llave la ve sólo el servidor.
unset CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR SSLKEYLOGFILE
case "$ONEBRAIN_URL" in http://*) NO_PROXY='*'; no_proxy='*'; export NO_PROXY no_proxy ;; esac
ONEBRAIN_TAREA="$tarea" python3 -I -c '
import json, os, re, subprocess, sys, time
def nada():
    sys.exit(0)
try:
    h = json.load(sys.stdin)
except Exception:
    nada()
if h.get("hook_event_name") != "PermissionRequest" or h.get("tool_name") != "Bash":
    nada()
ti = h.get("tool_input") or {}
comando, sesion, carpeta = ti.get("command"), h.get("session_id"), h.get("cwd")
if not isinstance(comando, str) or not isinstance(sesion, str) or not sesion or not isinstance(carpeta, str):
    nada()
# La misma gramática que el servidor (src/lib/permisos-remotos.ts): lo compuesto, lo que parece una
# llave o una carpeta rara no sale de la Mac, va en la terminal.
SIMPLE = re.compile(r"^[A-Za-z0-9_./:@%+=,~\x27\x22 -]+$")
SECRETO = re.compile(r"\b(?:ob_[A-Za-z0-9_-]{6,}|sk-[A-Za-z0-9_-]{6,}|gh[pousr]_[A-Za-z0-9]{6,}|xox[abpr]-[A-Za-z0-9-]{6,}|eyJ[A-Za-z0-9_-]{10,})|[A-Za-z0-9+/_=-]{32,}")
CARPETA = re.compile(r"^/[A-Za-z0-9_./@+ -]{0,299}$")
comando = comando.strip()
if not comando or len(comando) > 200 or not SIMPLE.match(comando) or SECRETO.search(comando):
    nada()
if comando.count(chr(39)) % 2 or comando.count(chr(34)) % 2:
    nada()
LLAVE = re.compile(r"\b(?:ob_[A-Za-z0-9_-]{6,}|sk-[A-Za-z0-9_-]{6,}|gh[pousr]_[A-Za-z0-9]{6,}|xox[abpr]-[A-Za-z0-9-]{6,}|eyJ[A-Za-z0-9_-]{10,})")
# En la carpeta no vale la regla de las 32 letras seguidas: las carpetas de Orca y de Claude Code
# tienen nombres largos con guiones.
if not CARPETA.match(carpeta) or LLAVE.search(carpeta) or ".." in carpeta:
    nada()
base = os.environ["ONEBRAIN_URL"].rstrip("/")
team = os.environ.get("ONEBRAIN_TEAM") or ""
llave = os.environ["ONEBRAIN_AGENTE_TOKEN"]

def pedir(metodo, ruta, cuerpo=None, extra=()):
    args = ["curl", "-q", "-s", "--max-time", "10", "-X", metodo, "-w", "\n%{http_code}", base + ruta,
            "-H", "Authorization: Bearer " + llave, "-H", "Content-Type: application/json", *extra]
    if cuerpo is not None:
        args += ["--data-binary", "@-"]
    try:
        r = subprocess.run(args, input=(json.dumps(cuerpo) if cuerpo is not None else "").encode(), capture_output=True, timeout=15)
        texto, _, codigo = r.stdout.decode("utf-8", "replace").rpartition("\n")
        return int(codigo.strip() or 0), json.loads(texto) if texto.strip() else None
    except Exception:
        return 0, None

q_team = ("?team=" + team) if team else ""
# Primero, si el agente lo tiene prendido, SIN mandar el comando: apagado, no sale nada de la Mac.
codigo, r = pedir("GET", "/api/agente/permisos" + q_team)
if codigo != 200 or not isinstance(r, dict) or r.get("activo") is not True:
    nada()
cuerpo = {"tool_name": "Bash", "comando": comando, "carpeta": carpeta, "session_id": sesion}
if os.environ.get("ONEBRAIN_TAREA"):
    cuerpo["tarea_id"] = os.environ["ONEBRAIN_TAREA"]
codigo, r = pedir("POST", "/api/agente/permisos" + q_team, cuerpo)
if codigo != 201 or not isinstance(r, dict) or not isinstance(r.get("id"), str) or not isinstance(r.get("secreto"), str):
    nada()
pid, secreto = r["id"], r["secreto"]

def decidir(comportamiento, motivo=None):
    d = {"behavior": comportamiento}
    if motivo:
        d["message"] = motivo
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": d}}))
    sys.exit(0)

from urllib.parse import quote
ruta = "/api/agente/permisos/" + quote(pid, safe="") + "?sesion=" + quote(sesion, safe="") + ("&team=" + quote(team, safe="") if team else "")
espera = float(os.environ.get("ONEBRAIN_PERMISO_ESPERA") or 260)
pausa = float(os.environ.get("ONEBRAIN_PERMISO_PAUSA") or 2)
fin = time.time() + espera
while True:
    codigo, r = pedir("GET", ruta, None, ("-H", "x-permiso-secreto: " + secreto))
    estado = r.get("estado") if codigo == 200 and isinstance(r, dict) else None
    if estado == "aprobado":
        decidir("allow")
    if estado == "denegado":
        decidir("deny", "Su dueño lo denegó desde One Brain.")
    if estado == "vencido":
        decidir("deny", "Nadie lo aprobó a tiempo desde One Brain: se niega.")
    if time.time() >= fin:
        nada()
    time.sleep(pausa)
' || exit 0
exit 0
