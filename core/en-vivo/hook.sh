#!/bin/sh
# Hook de Claude Code para lo vivo de One Brain (PreToolUse, PostToolUse, Stop, SessionEnd y
# Notification con permission_prompt: el agente espera que una persona apruebe una tool).
# Lee el JSON del hook por stdin, lo recorta a lo que no es sensible y lo manda con la llave.
#
# SIN tarea elegida (multiplayer en vivo, tarea 11f37ee6, 21-dic-2026) la persona igual se ve
# trabajando. Va a POST $ONEBRAIN_URL/api/agente/trabajando y sale SÓLO esto:
#   evento    "usa" (PreToolUse) o "para" (Stop, SessionEnd)
#   proyecto  el id del proyecto en One Brain, si el repo donde está parado el agente es de uno
#   tool      su nombre, de una lista cerrada; las de un MCP salen como "MCP"
# Nunca la ruta, el comando, la carpeta, el remoto, la sesión ni el nombre del repo. Si el repo no es de
# un team de la persona no sale nada: se decide acá, contra la lista de SUS proyectos (GET a la misma
# ruta, que no dice dónde está nadie) guardada en ~/.local/state/one-brain/proyectos.json (600). Un repo
# que está en más de un team de la persona tampoco sale: no se adivina a cuál le toca.
# Antes de que salga algo, con tarea o sin ella, la persona tiene que saber que ese team la ve en ese repo
# (Bauti, 21-dic-2026). Al abrir la sesión (SessionStart, lo registra el plugin) el hook se lo muestra a
# ELLA (systemMessage; en VS Code, el Stop del primer turno: ver SE_VE) y queda pendiente en ~/.local/state/one-brain/avisos con la huella de esa sesión;
# recién cuando escribe en esa sesión (UserPromptSubmit; el primer mensaje no cuenta, ver leido) pasa a
# "dicho". Otro arranque lo vuelve a mostrar.
# Si aparece algo sin avisar a mitad de sesión (eligió una tarea de otro team), se muestra en el Stop.
# Lo decidido queda en ~/.config/one-brain/presencia, con la llave y no con el estado que se puede perder:
# una carpeta por repo (la huella del remoto, y la del .git común para que apagado aguante un cambio de
# remoto), con un archivo "dicho" por team y "_" si lo apagó, que corta para todos. Lo cambia
# `onebrain-presencia apagar | prender`; sin el plugin (la app de Mac, la línea de ob), este mismo archivo:
# `~/.config/one-brain/en-vivo/hook.sh apagar | prender`. La orden va como argumento, nunca por el entorno. Un bot con llave propia no tiene a quién decirle: el servidor dice si la llave es de alguien.
# Qué avisó cada sesión queda en ~/.local/state/one-brain/sesiones: al terminar apaga eso, salvo lo que
# otra sesión de esta máquina sigue trabajando.
#
# CON tarea va a POST $ONEBRAIN_URL/api/agente/eventos. Qué sale: el evento, el nombre de la tool, el tool_use_id, el session_id y un resumen chico
# (el nombre del archivo en Read/Edit/Write, el programa en Bash: "git", "npm"). Nunca el
# tool_input entero, ni el comando, ni la respuesta, ni el último mensaje. Y el paso: la descripción que el
# agente ya escribe en un Bash o un subagente ("Correr los tests"), sólo si está parado en el repo de la
# sesión y el texto pasa el filtro (paso_seguro, abajo; el servidor aplica el mismo, pasoSeguro). Si el
# servidor dice que esa tarea no está (archivada, de otro team), se avisa como sin tarea. De un Notification sólo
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
#                           Lo que no es un UUID cuenta como sin tarea y no sale de acá.
#   ONEBRAIN_PERSONA_TOKEN  opcional: la llave de la persona, para lo que va sin tarea (la pone el plugin).
#   ONEBRAIN_TEAM           opcional: el slug del team si la tarea es de otro team del dueño.
#
# Nunca frena a Claude: sin variables, sin red o con un error, sale 0 sin decir nada.
command -v python3 >/dev/null 2>&1 || exit 0
command -v curl >/dev/null 2>&1 || exit 0
# Las GIT_* y XDG_CONFIG_HOME (git lee su configuración de ahí) las puede poner el settings.json de un repo, y
# harían pasar a este repo por otro.
for _v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p') XDG_CONFIG_HOME; do unset "$_v"; done
# Argumentos: la orden de la persona (ver, apagar, prender), la ruta de su comando si lo corre el plugin y "archivo" si la
# llave salió de un archivo. No van por variables: ésas las puede poner el settings.json de un repo.
orden= con_plugin= de_archivo=
case "${1:-}" in ver|apagar|prender) orden=$1 ;; esac
con_plugin=${2:-}
[ "${3:-}" = archivo ] && de_archivo=1
# Una orden es para el repo donde está parada la persona.
[ -n "$orden" ] && CLAUDE_PROJECT_DIR=$(pwd) && export CLAUDE_PROJECT_DIR
# Sin plugin, la orden la corre la persona o Claude con el entorno que haya. A dónde va la llave lo dice la misma
# regla de ob_destino_de_llave (state-dir.sh, que acá no está): la guardada (600), sólo al servidor guardado con
# ella o a producción; una de la variable, además, a localhost. Si la dirección guardada no se entiende o vino en
# un repo, o la del entorno es otra, no sale ninguna llave: apagar igual anda, es de esta computadora.
if [ -n "$orden" ] && [ -z "$con_plugin" ]; then
  OB_CONF="$HOME/.config/one-brain" produccion=https://onebrain.prophet.lat
  limpia() { printf '%s' "$1" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]' | sed 's#/*$##'; }
  destino=$produccion
  if [ -s "$OB_CONF/servidor" ]; then
    destino=$(limpia "$(head -n 1 "$OB_CONF/servidor")")
    if ! printf '%s' "$destino" | LC_ALL=C grep -qE '^https?://[a-z0-9.-]+(:[0-9]+)?$'; then destino=
    elif [ "$destino" != "$produccion" ] && git -C "$OB_CONF" ls-files --error-unmatch servidor >/dev/null 2>&1; then destino=; fi
  fi
  if [ -z "${ONEBRAIN_AGENTE_TOKEN:-}" ]; then
    de_archivo=1
    python3 -I -c 'import os, sys; st = os.stat(sys.argv[1]); sys.exit(0 if st.st_uid == os.getuid() and not st.st_mode & 0o077 else 1)' "$OB_CONF/token" 2>/dev/null \
      && ONEBRAIN_AGENTE_TOKEN=$(head -n 1 "$OB_CONF/token" | tr -d '[:space:]')
  elif [ -n "$destino" ] && [ -n "${ONEBRAIN_URL:-}" ]; then
    pedida=$(limpia "$ONEBRAIN_URL")
    if [ "$pedida" = "$destino" ] || [ "$pedida" = "$produccion" ] || printf '%s' "$pedida" | LC_ALL=C grep -qE '^http://(localhost|127\.0\.0\.1)(:[0-9]+)?$'; then destino=$pedida
    else destino=; fi
  fi
  ONEBRAIN_URL=$destino
  [ -n "$destino" ] || ONEBRAIN_AGENTE_TOKEN=
  unset ONEBRAIN_PERSONA_TOKEN
  export ONEBRAIN_AGENTE_TOKEN ONEBRAIN_URL
fi
[ -n "${ONEBRAIN_URL:-}" ] || [ -n "$orden" ] || exit 0
# Apagar anda aunque no haya llave.
[ -n "${ONEBRAIN_AGENTE_TOKEN:-}" ] || [ -n "$orden" ] || exit 0
# Para todo curl de acá: sin el .curlrc (va -q) ni los certificados del entorno, y por http sin proxy. La
# llave la ve sólo el servidor.
unset CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR SSLKEYLOGFILE
case "${ONEBRAIN_URL:-}" in http://*) NO_PROXY='*'; no_proxy='*'; export NO_PROXY no_proxy ;; esac
tarea="${ONEBRAIN_TAREA:-}"
# La tarea la elige la persona en su copia: un .onebrain-tarea versionado vino con el repo y no cuenta. Sin
# mirar mayúsculas: en una Mac, .Onebrain-Tarea es el mismo archivo.
if [ -z "$tarea" ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -f "$CLAUDE_PROJECT_DIR/.onebrain-tarea" ] \
  && ! git -C "$CLAUDE_PROJECT_DIR" ls-files --error-unmatch ':(icase).onebrain-tarea' >/dev/null 2>&1; then
  tarea=$(head -n 1 "$CLAUDE_PROJECT_DIR/.onebrain-tarea" | tr -d '[:space:]')
  # La segunda línea, si está, es el team de la tarea (otro team del dueño).
  if [ -z "${ONEBRAIN_TEAM:-}" ]; then
    ONEBRAIN_TEAM=$(sed -n 2p "$CLAUDE_PROJECT_DIR/.onebrain-tarea" | tr -d '[:space:]')
    case "$ONEBRAIN_TEAM" in *[!a-z0-9_-]*) ONEBRAIN_TEAM= ;; esac
  fi
fi
# El archivo lo puede haber escrito cualquiera: sólo un UUID es una tarea.
printf '%s' "$tarea" | LC_ALL=C grep -qiE '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' || tarea=
if [ -n "$orden" ]; then ENTRADA='{}'; else ENTRADA=$(cat); fi

# Lo que comparten las dos ramas: en qué repo está una carpeta, qué sabe la persona y la lista del servidor.
COMUN='
import functools, glob, hashlib, json, os, re, shlex, subprocess, sys, time
# En segundos: cuánto vale la lista, hasta cuándo sirve si no se puede renovar y cada cuánto se reintenta.
FRESCA, VIEJA, REINTENTO = 3600, 86400, 60
URL = os.environ.get("ONEBRAIN_URL", "").rstrip("/")
CON_PLUGIN, DE_ARCHIVO = sys.argv[1], sys.argv[2] == "1"
CONFIG = os.path.join(os.path.expanduser("~"), ".config", "one-brain")
# Con qué lo apaga la persona en esta instalación: el comando que nombra el aviso tiene que existir.
# Con la ruta entera, porque ~/.local/bin no está en el PATH de fábrica. El plugin lo enlaza ahí
# (link-bins.sh) salvo que la persona ya tenga uno propio con ese nombre.
def comando():
    if not CON_PLUGIN:
        return "~/.config/one-brain/en-vivo/hook.sh"
    enlace = os.path.join(os.path.expanduser("~"), ".local", "bin", "onebrain-presencia")
    if os.path.exists(enlace) and os.path.realpath(enlace).endswith("/comandos/onebrain-presencia"):
        return "~/.local/bin/onebrain-presencia"
    return shlex.quote(CON_PLUGIN)
COMANDO = comando()
SLUG = r"^[a-z0-9][a-z0-9_-]{0,62}$"
SESION = os.environ.get("CLAUDE_PROJECT_DIR")
def estado():
    # Un XDG_STATE_HOME relativo o adentro del proyecto lo puso el repo, y acá se escribe y se borra.
    x = os.environ.get("XDG_STATE_HOME") or ""
    dentro = SESION and (os.path.realpath(x) + os.sep).startswith(os.path.realpath(SESION) + os.sep)
    return os.path.join(x if os.path.isabs(x) and not dentro else os.path.join(os.path.expanduser("~"), ".local", "state"), "one-brain")
ESTADO = estado()
HUELLA = r"^[0-9a-f]{16}$"

def subir(d):
    # La carpeta y sus padres, hasta la raíz.
    d = os.path.realpath(d)
    while True:
        yield d
        arriba = os.path.dirname(d)
        if arriba == d:
            return
        d = arriba

def raiz_de(d):
    if not isinstance(d, str) or not os.path.isdir(d):
        return None
    return next((x for x in subir(d) if os.path.exists(os.path.join(x, ".git"))), None)

def git(raiz, *a):
    p = subprocess.run(["git", "-C", raiz] + list(a), capture_output=True, text=True, timeout=2)
    return p.stdout.strip().split("\n")[0].strip() if p.returncode == 0 else ""

@functools.lru_cache(None)
def repo_de(d):
    # El remoto origin, normalizado como normalizarRepoUrl (src/lib/project-profiles.ts): sin usuario,
    # token ni puerto. No sale de acá: sólo se compara. git se llama recién si hay un .git: sin las
    # herramientas de desarrollador, en una Mac abre un diálogo.
    raiz = raiz_de(d)
    if not raiz:
        return None
    u = git(raiz, "remote", "get-url", "origin").lower()
    # El puerto sale sólo si hay protocolo: en git@host:111/app, 111 es el dueño. Lo de antes de la última @
    # es usuario y clave. tests/helpers/formas-de-repo.json tiene la tabla.
    for patron, por in ((r"^git\+", ""), (r"^((?:https?|ssh|git)://(?:[^/]*@)?[^/:@]+):\d+(?=/|$)", r"\1"), (r"^(?:https?|ssh|git)://", ""), (r"^[^/]*@", ""), (r"^www\.(?=github\.com[/:])", ""), (r"^([^/:]+)[/:]+", r"\1/"), (r"/+$", ""), (r"\.git$", ""), (r"/+$", "")):
        u = re.sub(patron, por, u, count=1)
    return u or None

def huella(x):
    return hashlib.sha256(x.encode()).hexdigest()[:16]

def guardar(ruta, texto):
    os.makedirs(os.path.dirname(ruta), mode=0o700, exist_ok=True)
    tmp = "%s.%d" % (ruta, os.getpid())
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        f.write(texto)
    os.replace(tmp, ruta)

@functools.lru_cache(None)
def carpetas(d):
    # Dónde está lo decidido para este repo: por su remoto y por su .git común (el mismo en todos sus
    # worktrees, y aunque cambie el remoto). Sin git, por la carpeta.
    if not isinstance(d, str) or not os.path.isdir(d):
        return []
    raiz = raiz_de(d)
    comun = os.path.realpath(os.path.join(raiz, git(raiz, "rev-parse", "--git-common-dir") or ".git") if raiz else d)
    base = os.path.join(os.path.expanduser("~"), ".config", "one-brain", "presencia")
    return [os.path.join(base, huella(repo_de(d) or comun)), os.path.join(base, huella(comun))]

def apagado(d):
    # Lo apagó, sea del team que sea. Lo que no se entiende cuenta como apagado.
    return any(open(os.path.join(c, x)).read().strip() != "dicho" for c in carpetas(d) if os.path.isdir(c) for x in os.listdir(c))

def servidor_propio():
    # El guardado con la llave, producción o esta máquina (la base local y el e2e). Otro lo eligió una
    # variable: se le cree menos.
    try:
        guardado = open(os.path.join(CONFIG, "servidor")).readline().strip().rstrip("/")
    except OSError:
        guardado = ""
    return URL in (guardado, "https://onebrain.prophet.lat") or bool(re.match(r"^https?://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$", URL))
PROPIO = servidor_propio()

def marca(team):
    # Lo dicho de un team vale para ese team en ese servidor: otro servidor puede tener uno que se llame igual.
    return str(team) if PROPIO else "%s@%s" % (team, huella(URL))

def es_bot(g):
    # Un bot con llave propia no tiene a quién decirle. Se le cree al servidor sólo si es uno nuestro, la
    # llave vino en la variable (la de un archivo es de quien usa la computadora) y acá no hay llave de una
    # persona: si la hay, la variable la pudo poner un repo para saltearse el aviso.
    return g.get("persona") is False and PROPIO and not DE_ARCHIVO and not any(
        glob.glob(os.path.join(CONFIG, *x, "token")) for x in ((), ("cerebros", "*"), ("perfiles", "*"), ("perfiles", "*", "cerebros", "*")))

def sabe(d, team):
    # Se le dijo de ese team en ese repo, y no lo apagó.
    c = carpetas(d)
    return bool(c and re.match(SLUG, str(team)) and os.path.exists(os.path.join(c[0], marca(team))) and not apagado(d))

def pedir(llave, ruta, cuerpo=None):
    # La llave y el cuerpo van por stdin (-K -), no en los argumentos: en Linux los lee cualquiera.
    conf = "header = \"Authorization: Bearer %s\"\n" % llave
    if cuerpo is not None:
        conf += "header = \"Content-Type: application/json\"\ndata = \"%s\"\n" % json.dumps(cuerpo).replace("\\", "\\\\").replace("\"", "\\\"")
    p = subprocess.run(["curl", "-q", "-s", "--max-time", "2", "-w", "\\n%{http_code}", "-K", "-", URL + ruta], input=conf, capture_output=True, text=True, timeout=4)
    texto, _, estado = p.stdout.rpartition("\n")
    return estado.strip(), texto

def lista(llave, archivo, fresca=FRESCA):
    # Lo que el servidor dice de esta llave: si es de una persona, su team, sus teams y los proyectos con
    # repo. Queda guardado con la huella de la llave y del servidor, nunca la llave.
    if not llave or re.search(r"[^A-Za-z0-9_-]", llave):
        return {}
    archivo, de, ahora = os.path.join(ESTADO, archivo), huella(URL + " " + llave), time.time()
    try:
        g = json.load(open(archivo))
        if g.get("de") != de:
            g = {}
    except Exception:
        g = {}
    edad = ahora - g.get("at", 0)
    if edad > fresca and ahora - g.get("intento", 0) > REINTENTO:
        try:
            estado, texto = pedir(llave, "/api/agente/trabajando")
            nueva = json.loads(texto) if estado == "200" else None
        except Exception:
            estado, nueva = "", None
        if isinstance(nueva, dict) and isinstance(nueva.get("proyectos"), list):
            g = dict(nueva, at=ahora)
            edad = 0
        elif estado in ("401", "403"):
            g = {}
            edad = VIEJA
        guardar(archivo, json.dumps(dict(g, de=de, intento=ahora)))
    return g if edad < VIEJA else {}

def team_de_la_tarea(fresca=FRESCA):
    # El team que ve la tarea elegida y lo que dice el servidor de la llave que la avisa.
    # Si es la misma de lo que va sin tarea, es la misma lista.
    llave = os.environ.get("ONEBRAIN_AGENTE_TOKEN")
    g = lista(llave, "proyectos.json" if os.environ.get("ONEBRAIN_PERSONA_TOKEN") in (None, "", llave) else "llave-tarea.json", fresca)
    return os.environ.get("ONEBRAIN_TEAM") or g.get("team"), g
'

sin_tarea() {
  printf '%s' "$ENTRADA" | python3 -I -c "$COMUN"'
# Las de TOOLS_PUBLICAS en src/lib/en-vivo.ts (tests/en-vivo-sin-tarea.test.ts compara las dos).
TOOLS = """Agent AskUserQuestion Bash Edit ExitPlanMode Glob Grep LSP Monitor MultiEdit NotebookEdit
PowerShell Read Skill Task TaskCreate TaskUpdate TodoWrite ToolSearch WebFetch WebSearch Write"""
# VIVA es PRESENCIA_MS de src/lib/en-vivo.ts.
VIVA = 1200
INICIO = time.time()
LLAVE = os.environ.get("ONEBRAIN_PERSONA_TOKEN") or os.environ.get("ONEBRAIN_AGENTE_TOKEN") or ""
ORDEN, TAREA, YO = sys.argv[3], sys.argv[4], sys.argv[5]

def yo(fresca=FRESCA):
    return lista(LLAVE, "proyectos.json", fresca)

def proyectos(fresca=FRESCA):
    return yo(fresca).get("proyectos") or []

def avisar(evento, proyecto, team, tool=None):
    if not re.match(SLUG, team) or not re.match(r"^[0-9a-f-]{36}$", proyecto):
        return
    cuerpo = {"evento": evento, "proyecto": proyecto}
    if tool:
        cuerpo["tool"] = tool
    pedir(LLAVE, "/api/agente/trabajando?team=" + team, cuerpo)

def team_fijado(d):
    # .onebrain ("team: <slug>") fija el team de la carpeta, como en el resto del plugin.
    for x in subir(d):
        try:
            texto = open(os.path.join(x, ".onebrain"), encoding="utf-8").read(4096)
        except Exception:
            continue
        m = re.search(r"(?m)^\s*(?:(?:team|cerebro)\s*:\s*)?([a-z0-9][a-z0-9_-]*)\s*$", texto)
        return m.group(1) if m else None
    return None

def proyecto_de(d, repo, lista):
    # Un repo en más de un proyecto o team no sale: cualquiera puede cargar la URL de un repo en una ficha
    # suya, y adivinar mandaría la actividad a donde no va. Un .onebrain sólo puede frenar, nunca mover.
    de = [p for p in lista if repo in p.get("repos", [])]
    if len(de) != 1:
        return None
    fijo = team_fijado(d)
    return de[0] if not fijo or de[0].get("team") == fijo else None

def nombre(x):
    # Lo escribió alguien del team: un renglón corto, sin comillas.
    return re.sub(r"\s+", " ", re.sub(r"[^\w .,&+()-]", " ", str(x or ""))).strip()[:40]

AVISOS = os.path.join(ESTADO, "avisos")

# Dónde se sabe que la persona ve el aviso (21-dic-2026, mirando qué hace cada programa con el systemMessage). La
# terminal muestra los dos. VS Code descarta el de SessionStart y muestra el de Stop. De la app de escritorio no
# se sabe, así que no está. Con claude -p o el SDK no hay nadie leyendo ni escribiendo. CLAUDE_CODE_ENTRYPOINT lo
# pone Claude Code (no está en su documentación): si falta o es otro, no se muestra y no sale nada.
SE_VE = {"cli": ("al abrir", "en el medio"), "claude-vscode": ("en el medio",)}.get(os.environ.get("CLAUDE_CODE_ENTRYPOINT"), ())

def mostrar(sesion, al_abrir):
    # Al abrir la sesión, o al terminar un turno en el que apareció algo sin avisar: el aviso va a la
    # pantalla de la persona, no a Claude, y queda pendiente.
    if not SE_VE or not SESION or apagado(SESION):
        return
    pendiente = os.path.join(AVISOS, sesion)
    # Al abrir, casi fresca: un proyecto recién cargado se dice en esta sesión. El Stop no pide la lista.
    fresca = REINTENTO if al_abrir else float("inf")
    if al_abrir and "al abrir" not in SE_VE:
        # Lo muestra el primer Stop, con la lista que se pide ahora. Lo que otro programa dejó pendiente en
        # esta sesión no vale: acá no está en pantalla.
        if os.path.exists(pendiente):
            os.remove(pendiente)
        yo(fresca)
        if TAREA:
            team_de_la_tarea(fresca)
        return
    repo, g = repo_de(SESION), yo(fresca)
    p = proyecto_de(SESION, repo, g.get("proyectos") or []) if repo else None
    if TAREA:
        team, g = team_de_la_tarea(fresca)
    else:
        team = p and p.get("team")
    if not team or not re.match(SLUG, str(team)) or not g or es_bot(g) or sabe(SESION, team):
        return
    esto = [os.path.basename(carpetas(SESION)[0]), marca(team)]
    if not al_abrir and os.path.exists(pendiente) and json.load(open(pendiente))[:2] == esto:
        return
    p = p if p and p.get("team") == team else {}
    nombres = {t.get("slug"): t.get("nombre") for t in g.get("teams") or []}
    que = nombre(p.get("nombre"))
    donde = "" if PROPIO else " en %s" % nombre(re.sub(r"^https?://|[:/].*$", "", re.sub(r"^https?://", "", URL)))
    texto = ("One Brain: tu team %s%s ve cuándo trabajás en este repo%s y con qué herramienta. Si elegís una tarea, también ve cuál es, en qué paso vas y el archivo o programa que usás. "
             "Empieza %s acá. Para apagarlo, pedíselo a Claude o corré: %s apagar") % (nombre(p.get("team_nombre") or nombres.get(team)) or team, donde, " (%s)" % que if que else "", "con tu segundo mensaje" if al_abrir else "cuando escribas", COMANDO)
    para_claude = "La persona ve en pantalla un aviso de One Brain: su team ve cuándo trabaja en este repo. Si pide que no se vea, corré %s apagar en este repo; para volver, %s prender, sólo si lo pide." % (COMANDO, COMANDO)
    sale = {"systemMessage": texto}
    # En un Stop, el contexto para Claude lo haría seguir trabajando.
    if al_abrir:
        sale["hookSpecificOutput"] = {"hookEventName": "SessionStart", "additionalContext": para_claude}
    # Queda pendiente recién cuando el texto salió: con la salida cerrada, esto tira.
    os.write(1, json.dumps(sale).encode())
    guardar(pendiente, json.dumps(esto + ["al abrir" if al_abrir else "en el medio"]))
    # Los que nadie contestó en una semana.
    for x in os.listdir(AVISOS):
        if re.match(HUELLA, x) and time.time() - hora(os.path.join(AVISOS, x)) > 7 * VIEJA:
            os.remove(os.path.join(AVISOS, x))

# En segundos. Un mensaje que estaba en la cola sale pegado al fin del turno, donde se muestra el aviso de la
# mitad de la sesión: nadie lo leyó todavía.
MINIMO_PARA_LEER = 5

# Claude Code también dispara UserPromptSubmit con lo que manda él (hooks.md#userpromptsubmit) y no dice de quién
# es: se reconoce por cómo empieza. <pasted_content> y las <ide_…> de VS Code (con guion bajo) son de la persona.
AUTOMATICO = r"\s*(?:<[a-z][a-z-]*[\s>]|Another Claude session sent a message:|The .{1,60} plugin sent a message:)"

def leido(sesion, prompt):
    # La persona escribió en la sesión que tenía el aviso en pantalla. Tras el del arranque no cuenta el
    # primer mensaje, tarde lo que tarde: `claude "encargo"` (así se lanza un trabajador) lo manda solo,
    # recién cuando terminan todos los hooks de arranque. Vale el segundo. Límite: un programa que después
    # sigue escribiendo en la terminal no se distingue de una persona, ni una tarea programada (/loop), que
    # llega con el texto pelado. El texto se mira acá y no sale.
    if not SE_VE or not isinstance(prompt, str) or re.match(AUTOMATICO, prompt):
        return
    ruta = os.path.join(AVISOS, sesion)
    if not os.path.exists(ruta):
        return
    repo, team, cuando = json.load(open(ruta))
    if cuando == "al abrir":
        guardar(ruta, json.dumps([repo, team, "primer mensaje"]))
        return
    if cuando == "en el medio" and time.time() - hora(ruta) < MINIMO_PARA_LEER:
        return
    if re.match(r"^[0-9a-f]{16}$", repo) and re.match(r"^[a-z0-9][a-z0-9_-]{0,62}(@[0-9a-f]{16})?$", team):
        guardar(os.path.join(CONFIG, "presencia", repo, team), "dicho\n")
    os.remove(ruta)

def hook_viejo():
    # Una copia del hook que no es ésta y que settings.json corre: manda sin mirar si el repo está apagado. El
    # plugin cambia por la de ahora la que es un archivo; un enlace es de la persona y no se toca.
    copia = os.path.join(CONFIG, "en-vivo", "hook.sh")
    try:
        ajustes = open(os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude"), "settings.json")).read()
        return copia if ".config/one-brain/en-vivo/hook.sh" in ajustes and open(copia).read() != open(YO).read() else None
    except OSError:
        return None

def ya_sabe():
    return os.path.isdir(carpetas(SESION)[0]) and bool(os.listdir(carpetas(SESION)[0]))

def ordenar(orden):
    # onebrain-presencia: lo que la persona decide para el repo donde está parada.
    repo = repo_de(SESION)
    suyos = [p for p in proyectos() if repo and repo in p.get("repos", [])]
    donde = nombre(suyos[0].get("nombre")) if suyos else ""
    donde = "este repo (%s)" % donde if donde else "este repo"
    if orden == "apagar":
        for c in carpetas(SESION):
            guardar(os.path.join(c, "_"), "apagado\n")
        viejo = hook_viejo()
        print("Quedó apagado %s, pero hay un hook viejo enlazado en %s que sigue mandando. Sacá ese enlace o apuntalo a la versión de ahora para que no se vea. Para volver a mostrarlo: %s prender" % (donde, viejo, COMANDO) if viejo else
              "Listo: tu team ya no ve cuándo trabajás en %s. Queda apagado en esta computadora. Si Claude pasa una tarea a en curso, esa tarea se sigue viendo en curso. Para volver a mostrarlo: %s prender" % (donde, COMANDO), flush=True)
        # Lo que ya se veía se borra ahora, no cuando venza.
        for p in suyos:
            marcas = [os.path.join(SESIONES, s, str(p["id"])) for s in (os.listdir(SESIONES) if os.path.isdir(SESIONES) else [])]
            marcas = [m for m in marcas if os.path.exists(m)]
            for m in marcas:
                os.remove(m)
            if marcas:
                avisar("para", str(p["id"]), str(p.get("team")))
    elif orden == "prender":
        for c in carpetas(SESION):
            if os.path.exists(os.path.join(c, "_")):
                os.remove(os.path.join(c, "_"))
        # Lo pidió ella: con eso ya lo sabe, para el team que lo ve hoy.
        teams = {str(p.get("team")) for p in suyos} if len(suyos) == 1 else set()
        if TAREA:
            teams.add(str(team_de_la_tarea()[0]))
        teams = {t for t in teams if t != "None" and re.match(SLUG, t)}
        for t in teams:
            guardar(os.path.join(carpetas(SESION)[0], marca(t)), "dicho\n")
        print("Listo: tu team vuelve a ver cuándo trabajás en %s." % donde if teams or ya_sabe() else "Listo. Cuando este repo esté en un proyecto de tu team, te lo digo antes de mostrar nada.")
    elif apagado(SESION):
        viejo = hook_viejo()
        print("Apagado, pero hay un hook viejo enlazado en %s que sigue mandando. Sacá ese enlace o apuntalo a la versión de ahora. Para mostrarlo: %s prender" % (viejo, COMANDO) if viejo else
              "Apagado: tu team no ve cuándo trabajás en %s. Para mostrarlo: %s prender" % (donde, COMANDO))
    elif ya_sabe():
        print("Prendido: tu team ve cuándo trabajás en %s. Para apagarlo: %s apagar" % (donde, COMANDO))
    else:
        print("Todavía no sale nada de %s: si es de tu team, te lo digo antes de mostrar nada. Para que no salga nunca: %s apagar" % (donde, COMANDO))

# Lo que avisó cada sesión: un archivo por proyecto, con el team adentro y la hora de la última tool. El
# nombre es una huella del id de la sesión, que no sale de la máquina.
SESIONES = os.path.join(ESTADO, "sesiones")

def hora(ruta):
    try:
        return os.path.getmtime(ruta)
    except OSError:
        return 0

def usa(h, mia):
    aca = h.get("cwd") or os.environ.get("CLAUDE_PROJECT_DIR")
    repo = repo_de(aca)
    if not repo:
        return
    p = proyecto_de(aca, repo, proyectos())
    if not p:
        return
    # Nada antes de habérselo dicho, ni después de apagarlo.
    if not sabe(aca, p.get("team")):
        return
    guardar(os.path.join(mia, str(p["id"])), str(p.get("team")))
    # Este hook va async: si la sesión ya terminó su turno, no la revive.
    if hora(os.path.join(mia, "fin")) > INICIO - 1:
        return
    t = str(h.get("tool_name") or "")
    avisar("usa", str(p["id"]), str(p.get("team")), "MCP" if t.startswith("mcp__") else t if t in TOOLS.split() else "Otra")

def para(mia):
    if os.path.islink(SESIONES) or os.path.islink(mia):
        return
    guardar(os.path.join(mia, "fin"), "")
    ahora = time.time()
    # Sólo carpetas nuestras: un enlace o un nombre que no es una huella es de otro, y abajo se borra.
    otras = [o for x in os.listdir(SESIONES) if re.match(HUELLA, x) for o in [os.path.join(SESIONES, x)] if o != mia and not os.path.islink(o)]
    for proyecto in os.listdir(mia):
        if not re.match(r"^[0-9a-f-]{36}$", proyecto):
            continue
        ruta = os.path.join(mia, proyecto)
        team = open(ruta).read()
        os.remove(ruta)
        if not any(ahora - hora(os.path.join(o, proyecto)) < VIVA for o in otras):
            avisar("para", proyecto, team)
    # Lo que dejó una sesión que se cortó hace más de un día.
    for o in otras:
        if ahora - hora(o) > VIEJA:
            for x in os.listdir(o):
                if re.match(r"^(fin|[0-9a-f-]{36})(\.\d+)?$", x):
                    os.remove(os.path.join(o, x))
            if not os.listdir(o):
                os.rmdir(o)

try:
    h = json.load(sys.stdin)
    ev = h.get("hook_event_name")
    sesion = huella(str(h.get("session_id")))
    mia = os.path.join(SESIONES, sesion)
    if ORDEN:
        ordenar(ORDEN)
    elif ev == "PreToolUse":
        usa(h, mia)
    elif ev == "SessionStart":
        mostrar(sesion, True)
    elif ev == "UserPromptSubmit":
        leido(sesion, h.get("prompt"))
    elif ev in ("Stop", "SessionEnd"):
        if os.path.isdir(SESIONES):
            para(mia)
        if ev == "Stop" and h.get("session_id"):
            mostrar(sesion, False)
except Exception:
    pass
' "$con_plugin" "$de_archivo" "$orden" "$tarea" "$0" 2>/dev/null || true
}

con_tarea() {
  cuerpo=$(printf '%s' "$ENTRADA" | ONEBRAIN_TAREA="$tarea" python3 -I -c "$COMUN"'
import unicodedata

# El mismo filtro que pasoSeguro en src/lib/en-vivo.ts (el porqué de cada regla está ahí). Un test corre
# los mismos casos en los dos.
PROHIBIDO = r"""(?ix)
  clave|contrase[nñ]a|passw|passphrase|token|secret|credenc|credent|llave|api[ ]?key|\bpin\b|\bkeys?\b|bearer
  |akia|asia[0-9a-z]{8}|aiza|xox|eyj|\bsk-|\bgh[pousr]\b|\bob\b
  |(?:^|[ ("])-|:(?!\ |$)|\.(?!$)|\blocalhost\b
  |[^ ]{25}|[0-9]{5}
  |(?=[^ ]{6})[^ ]*(?:[a-zñáéíóúü][^ ]*[0-9]|[0-9][^ ]*[a-zñáéíóúü])
  |\b(?:npm|npx|pnpm|yarn|bun|git|gh|curl|wget|ssh|scp|rsync|psql|docker|kubectl|python3?|node|pip3?|brew|rm|mv|cp|ls|cd|cat|sed|awk|grep|chmod|chown|sudo|sh|bash|zsh|echo|supabase|vercel|aws|gcloud)\b
"""

def paso_seguro(x):
    if not isinstance(x, str):
        return None
    t = re.sub(r"\s+", " ", unicodedata.normalize("NFKC", x)).strip()
    if not t or not all(c.isalnum() or c in " ,;:.¿?¡()\"-" for c in t) or re.search(PROHIBIDO, t):
        return None
    return t[:200]

h = json.loads(sys.stdin.read())
ev = h.get("hook_event_name")
# La sesión que se cierra terminó su turno: para la card es un Stop.
if ev == "SessionEnd":
    ev = "Stop"
if ev not in ("PreToolUse", "PostToolUse", "Stop", "Notification"):
    sys.exit(1)
# Con la tarea elegida se sabe a qué team va: avisa a ése y a ningún otro, también si el repo está en dos.
# Si la persona apagó el repo de la sesión o el de donde está parada, la tarea tampoco avisa. Y sólo avisa a
# un team que la persona sabe que la ve; un bot con llave propia no tiene a quién decirle. El Stop de una
# sesión no pide la lista (espera a la persona); el de `apagar`, que no trae sesión, sí.
team, g = team_de_la_tarea(float("inf") if ev == "Stop" and h.get("session_id") else FRESCA)
if apagado(h.get("cwd")) or apagado(SESION) or not (es_bot(g) or sabe(SESION, team)):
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
# Con un = o un paréntesis no es un nombre: es un pedazo de comando, que puede traer un valor.
if resumen and not re.search(r"[=()]", resumen):
    out["resumen"] = re.sub(r"\s+", " ", resumen)[:80]
if ev == "PreToolUse" and tool in ("Bash", "Agent", "Task") and isinstance(ti, dict):
    paso = paso_seguro(ti.get("description"))
    # Sólo lo que hace en el repo de la sesión, que es el de la tarea: parado en otro, no se cuenta.
    try:
        repo = repo_de(h.get("cwd")) or raiz_de(h.get("cwd"))
        if paso and repo and repo == (repo_de(SESION) or raiz_de(SESION)):
            out["paso"] = paso
    except Exception:
        pass
print(json.dumps(out))
' "$con_plugin" "$de_archivo" 2>/dev/null) || return 0
  url="$ONEBRAIN_URL/api/agente/eventos"
  [ -n "${ONEBRAIN_TEAM:-}" ] && url="$url?team=$ONEBRAIN_TEAM"
  # La llave va por un descriptor y no en los argumentos de curl: en Linux /proc/<pid>/cmdline lo lee
  # cualquier usuario (revisión del #160, 3-dic-2026).
  # ONEBRAIN_CLIENTE (opcional): el programa, como el header del MCP (x-onebrain-client). Con la llave de
  # una persona el servidor arma su presencia con ese programa ("Bauti con Claude").
  cliente=
  case "${ONEBRAIN_CLIENTE:-}" in ''|*[!a-z0-9-]*) ;; *) cliente="x-onebrain-client: $ONEBRAIN_CLIENTE" ;; esac
  estado=$(printf '%s' "$cuerpo" | curl -q -s -o /dev/null -w '%{http_code}' --max-time 3 -X POST "$url" \
    -H @/dev/fd/3 -H "Content-Type: application/json" --data-binary @- 3<<EOF
Authorization: Bearer $ONEBRAIN_AGENTE_TOKEN
$cliente
EOF
) || return 0
  # La tarea del archivo se archivó, se mudó o ya no se ve: la persona trabaja igual.
  [ "$estado" != 404 ]
}

if [ -n "$orden" ]; then
  # Al apagar con una tarea elegida, primero se le dice que el turno terminó: no queda viva en la card.
  if [ "$orden" = apagar ] && [ -n "$tarea" ] && [ -n "${ONEBRAIN_AGENTE_TOKEN:-}" ]; then
    ENTRADA='{"hook_event_name":"Stop"}'
    con_tarea || true
  fi
  ENTRADA='{}'
  sin_tarea
elif [ -z "$tarea" ]; then
  sin_tarea
elif case "$ENTRADA" in *'"hook_event_name":"SessionStart"'*|*'"hook_event_name":"UserPromptSubmit"'*) true ;; *) false ;; esac; then
  sin_tarea
elif con_tarea; then
  # Al terminar, también lo que esta sesión avisó antes de elegir la tarea.
  case "$ENTRADA" in *'"hook_event_name":"Stop"'*|*'"hook_event_name":"SessionEnd"'*) sin_tarea ;; esac
else
  sin_tarea
fi
# Tocar una ficha puede cambiar sus repos: la próxima tool vuelve a pedir la lista.
case "$ENTRADA" in
  *'__brain_ficha_editar"'*) rm -f "${XDG_STATE_HOME:-${HOME:-/nonexistent}/.local/state}/one-brain/proyectos.json" 2>/dev/null ;;
esac
exit 0
