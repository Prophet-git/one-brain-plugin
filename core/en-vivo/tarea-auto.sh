#!/bin/sh
# La tarea de la copia, sin depender del modelo (instalador de un comando, tarea 263abd46, 9-dic-2026).
#
# Corre después de cada llamada a brain_tarea (PostToolUse en Claude Code y Codex, AfterTool en Gemini
# CLI, afterMCPExecution en Cursor). Si la llamada pasó una tarea a en_curso (op=estado) o la prendió
# (op=trabajando activo=true) y el servidor contestó sin error, escribe el id en .onebrain-tarea, en la
# raíz del repo de git donde corre el agente, y lo suma a info/exclude para que nunca entre a un
# commit. Si la pasó a hecho y es la misma tarea del archivo, lo borra. Fuera de un repo no hace nada.
#
# Desde ahí los hooks de la card (core/en-vivo/hook.sh) saben en qué tarea trabaja el agente. Lo
# cablean el plugin de Claude Code y el de Codex (hooks/hooks.json); Cursor y Gemini CLI, el instalador.
# En el PostToolUse de la misma llamada, en-vivo.sh corre a la vez y puede no encontrar el archivo
# todavía: no importa, esa llamada ya prendió la card del lado del servidor (presencia por MCP).
#
# Lee del JSON del hook sólo el nombre de la tool, op, estado, id, activo y team de los argumentos, y
# si la respuesta fue un error. No manda nada a ningún lado. Nunca frena al agente: sale 0 callado.
command -v python3 >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0
python3 -I -c '
import json, os, re, subprocess, sys

UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

def comoDict(v):
    if isinstance(v, str):
        try:
            v = json.loads(v)
        except Exception:
            return None
    return v if isinstance(v, dict) else None

def fueError(h):
    # Claude Code y Codex: el resultado MCP ({content, isError}) o sus bloques; Gemini: {error};
    # Cursor: result_json en texto. Una respuesta de error de One Brain es {"error": "..."}.
    r = h.get("tool_response")
    if r is None:
        r = h.get("result_json")
    if isinstance(r, str):
        try:
            r = json.loads(r)
        except Exception:
            return False
    if isinstance(r, dict):
        if r.get("isError") or r.get("is_error") or r.get("error"):
            return True
        r = r.get("content")
    if isinstance(r, list):
        for b in r:
            t = b.get("text") if isinstance(b, dict) else None
            if isinstance(t, str):
                try:
                    if isinstance(json.loads(t), dict) and json.loads(t).get("error"):
                        return True
                except Exception:
                    pass
    return False

def estadoRespondido(h):
    # brain_tarea contesta {"ok": true, "estado": ...} cuando el estado final no es el pedido (un hecho
    # sin prueba queda en en_revision). Sin ese campo, vale el pedido.
    r = h.get("tool_response")
    if r is None:
        r = h.get("result_json")
    if isinstance(r, str):
        try:
            r = json.loads(r)
        except Exception:
            return None
    if isinstance(r, dict) and isinstance(r.get("estado"), str):
        return r["estado"]
    bloques = r.get("content") if isinstance(r, dict) else r
    if isinstance(r, dict) and isinstance(r.get("llmContent"), str):
        bloques = [{"text": r["llmContent"]}]
    for b in bloques if isinstance(bloques, list) else []:
        t = b.get("text") if isinstance(b, dict) else None
        try:
            d = json.loads(t) if isinstance(t, str) else None
        except Exception:
            d = None
        if isinstance(d, dict) and isinstance(d.get("estado"), str):
            return d["estado"]
    return None

def raizDelRepo(h):
    # Primero donde miran los hooks que leen el archivo (CLAUDE_PROJECT_DIR); después el cwd del
    # agente. Una carpeta que no es de un repo no corta la búsqueda: se prueba la siguiente.
    for d in [os.environ.get("CLAUDE_PROJECT_DIR"), h.get("cwd")] + list(h.get("workspace_roots") or []) + [os.getcwd()]:
        if isinstance(d, str) and d and os.path.isdir(d):
            p = subprocess.run(["git", "-C", d, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
            if p.returncode == 0 and p.stdout.strip():
                return p.stdout.strip()
    return None

def excluir(raiz):
    p = subprocess.run(["git", "-C", raiz, "rev-parse", "--path-format=absolute", "--git-path", "info/exclude"], capture_output=True, text=True)
    exc = p.stdout.strip()
    if p.returncode != 0 or not exc:
        return
    previo = open(exc).read() if os.path.isfile(exc) else ""
    if ".onebrain-tarea" in previo.splitlines():
        return
    os.makedirs(os.path.dirname(exc), exist_ok=True)
    with open(exc, "a") as f:
        f.write(("" if not previo or previo.endswith("\n") else "\n") + ".onebrain-tarea\n")

try:
    h = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if not isinstance(h, dict):
    sys.exit(0)
tool = h.get("tool_name")
# El nombre cambia con el agente y con el nombre del servidor: mcp__plugin_one-brain_one-brain__brain_tarea,
# mcp__one-brain__brain_tarea (Codex, alta a mano), mcp_one-brain_brain_tarea (Gemini) o brain_tarea (Cursor).
if not isinstance(tool, str) or not re.search(r"(^|_)brain_tarea$", tool):
    sys.exit(0)
a = comoDict(h.get("tool_input"))
if not a or fueError(h):
    sys.exit(0)
tid = str(a.get("id") or "").strip().lower()
if not UUID.match(tid):
    sys.exit(0)
op, estado = a.get("op"), a.get("estado")
prende = (op == "estado" and estado == "en_curso") or (op == "trabajando" and a.get("activo") is True)
termina = op == "estado" and estado == "hecho" and estadoRespondido(h) in (None, "hecho")
if not (prende or termina):
    sys.exit(0)
raiz = raizDelRepo(h)
if not raiz:
    sys.exit(0)
archivo = os.path.join(raiz, ".onebrain-tarea")
if termina:
    try:
        if open(archivo).readline().strip().lower() == tid:
            os.remove(archivo)
    except Exception:
        pass
    sys.exit(0)
team = a.get("team")
team = team if isinstance(team, str) and re.match(r"^[a-z0-9][a-z0-9_-]{0,62}$", team) else ""
excluir(raiz)
with open(archivo, "w") as f:
    f.write(tid + "\n" + (team + "\n" if team else ""))
' >/dev/null 2>&1 || true
exit 0
