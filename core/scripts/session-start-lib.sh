#!/bin/sh
# Arranque de sesión: TODO lo que NO depende del programa host (Claude Code, Codex).
#
# Por qué esto vive en core/ y no copiado adentro de cada paquete: de las ~280 líneas que
# tenía el arranque, sólo CUATRO cosas dependen del host —cómo se resuelve el token para las
# tools, qué ruta se le informa al modelo como canal de guardado, el valor del header x-client
# y cómo se emite el resultado—. Todo el resto (qué se pide, en qué orden se ensambla, el
# presupuesto de caracteres, la instrucción de atribución, la telemetría de entrega) es One
# Brain, no el programa que lo hospeda. Duplicarlo garantiza que en tres meses los dos archivos
# digan cosas distintas y que un arreglo viva en uno solo — exactamente lo que core/ vino a
# evitar. Los adaptadores (plugin/scripts/session-start.sh, codex/scripts/session-start.sh)
# configuran sus cuatro diferencias y llaman acá.
#
# Se SOURCEA (no se ejecuta). Requiere capture-lib.sh ya cargado: lo hace el adaptador, que es
# el que sabe dónde está parado.
#
# --- Contrato con el adaptador ---------------------------------------------------------------
# Entradas (variables, seteadas por el adaptador ANTES de llamar a ob_session_start):
#   OB_PKG_ROOT  raíz del paquete instalado; de ahí sale la versión que se reporta al server.
#   OB_SAVE_BIN  ruta del canal de guardado que se le informa al modelo. Es host-específica a
#                propósito: en Claude Code es el puente de bin/, que ya circula en las sesiones
#                abiertas de los clientes y no se puede mover sin romperlas.
#   OB_CLIENT    valor del header x-client (claude | codex).
# Salidas (variables, para que el adaptador las entregue como su host espera):
#   OB_STDOUT    el bloque de contexto ya ensamblado y recortado; "" si no hay nada que decir.
# La telemetría de entrega la registra esta librería, no el adaptador: se mide sobre el string
# EXACTO que el adaptador va a entregar ($OB_STDOUT), y dejarla en manos de cada adaptador es
# pedir que alguno se la olvide. (Que se registre justo antes del printf en vez de justo
# después no cambia nada: va a un archivo, no a stdout.)

# La biblioteca de skills (instalar lo que la persona pidió desde el panel). Se carga con el
# mismo patrón que usa capture-lib.sh para state-dir.sh: $0 apunta al adaptador, así que las
# candidatas cuelgan de ahí. Va con red de seguridad porque este arranque no puede romperse
# nunca: si el archivo no está, ob_skills_aplicar queda como un no-op silencioso y la sesión
# sale igual, sin skills, en vez de morir con un "command not found" a mitad del saludo.
ob_ss_dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
for _obskl in "$ob_ss_dir/skills-lib.sh" "$ob_ss_dir/../scripts/skills-lib.sh" "$ob_ss_dir/../core/scripts/skills-lib.sh"; do
  [ -r "$_obskl" ] && { . "$_obskl"; break; }
done
if ! command -v ob_skills_aplicar >/dev/null 2>&1; then
  ob_skills_aplicar() { :; }
  ob_perfil_maquina() { printf '{"so":"","arch":"","tiene":[]}'; }
fi

# Techo del bloque entero. NO se toca sin medir: si el arranque se pasa, Claude Code reemplaza
# todo por un preview de 2 KB y un puntero a un archivo que nadie lee — el contexto del equipo
# desaparece sin que nadie se entere. Medimos que el techo de Codex son 10.000 bytes (y que
# pasarse ahí es menos grave: conserva cabeza y cola) y el de Claude Code es más bajo. El número
# lo manda el más restrictivo, así que 8000 vale para los dos paquetes.
OB_MAX_TOTAL=8000

# ob_feat_on <slug>: 0 (on) si el feature no está explícitamente en false, o si no
# hay features.json cacheado (default ON). Misma lógica que core/bin/onebrain-feature.
# Se usa ANTES de llamar al server a propósito: dos de las llamadas del arranque tienen EFECTO
# (/api/synthesis reclama el candado atómico del día, /api/mentions marca resoluciones como
# vistas). Antes se llamaban siempre y el resultado se descartaba después, así que alguien con
# la síntesis apagada le bloqueaba el día a todo su equipo por 6 horas en cada arranque, y
# perdía avisos de menciones en silencio. Lee el cache del arranque anterior, que es
# exactamente lo que corresponde para decidir si vale la pena llamar.
ob_feat_on() {
  FFILE="$(ob_state_dir)/features.json"
  [ -r "$FFILE" ] || return 0
  ! grep -qE "\"$1\"[[:space:]]*:[[:space:]]*false" "$FFILE" 2>/dev/null
}

# El nombre del programa que hospeda esta sesión lo da ob_host_name (capture-lib): una sola
# implementación para el arranque, el doctor y los bins. Existe porque el core emite texto que
# LEE UNA PERSONA, y ese texto tenía el nombre de un solo host escrito a mano — el de Claude
# Code, que era el único cuando se escribió. En Codex nombraba el programa equivocado justo en
# el aviso que sale cuando algo se rompió: la persona sale a revisar una instalación que no
# tiene. El default sigue siendo "Claude Code" y no vacío, porque hay instalaciones en
# producción leyendo ese texto: mejor la frase de siempre que una con un agujero en el medio.

# --- Ensamblado: helpers ----------------------------------------------------------------------
ob_append() { [ -n "$1" ] || return 0; if [ -n "$CONTEXT" ]; then CONTEXT="$CONTEXT$NL$NL$1"; else CONTEXT="$1"; fi; }
# ob_clip_block deja el resultado en $OB_BLOCK en vez de imprimirlo: usado en $(...) el registro
# del recorte se perdería en el subshell, que es justo el dato que la telemetría necesita.
ob_clip_block() { # <texto> <max_chars> <nombre-del-bloque> [puntero]
  OB_BLOCK=""
  [ -n "$1" ] || return 0
  OB_BLOCK=$(printf '%s' "$1" | ob_clip "$2" "${4:-}")
  # ob_clip marca el recorte en el propio texto: usar esa marca (y no una estimación de
  # tamaño) es medir lo que efectivamente pasó, no lo que suponemos que pasó.
  case "$OB_BLOCK" in
    # Se ancla al PREFIJO, no a la marca completa: el texto que sigue explica cómo recuperar
    # lo recortado y se va a seguir puliendo. Con el literal entero, cambiarle una palabra a
    # ese mensaje apagaba la telemetría en silencio — pasó al agregarle el aviso de brain_get,
    # y sólo se notó porque un test lo cazó.
    *'[...recortado'*) OB_CLIPPED="$OB_CLIPPED${OB_CLIPPED:+,}$3" ;;
  esac
}
ob_append_clipped() { ob_clip_block "$1" "$2" "$3" "${4:-}"; ob_append "$OB_BLOCK"; }

# El comando exacto que trae las menciones enteras. Una sola definición: la usan el puntero del
# bloque y el de cada mención, y si se separan, uno de los dos queda mandando a una URL vieja.
ob_ptr_menciones() {
  printf 'traelas enteras con: curl -q -s -H "Authorization: Bearer $(cat %s)" %s/api/mentions' \
    "$(ob_token_file)" "${URL:-$OB_PRODUCCION}"
}

# Recorta CADA mención por separado en vez del bloque entero.
#
# Con el recorte de bloque, la primera mención se comía el presupuesto y la segunda no aparecía
# nunca: así se perdieron dos menciones durante un día entero. Vale más ver los dos titulares
# enteros —quién te la dejó y de qué va— que una mención y media.
#
# La UNIDAD es la mención, no el renglón. /api/mentions no prohíbe saltos de línea en el body
# (schema `z.string().min(1).max(2000)`, sin restricción; el composer del panel es un textarea
# que invita a escribir párrafos; el endpoint arma "- autor: body" con el body CRUDO, sin
# sanitizar) — y las dos menciones reales que motivaron esta tarea son multilínea, una con un
# párrafo aparte tipo "OJO que...". Agrupar por renglón dejaba pasar esas líneas de continuación
# SIN TOCAR (no arrancan con "- "), inflaba el bloque entero, y cuando entraba el tope de
# seguridad la segunda mención desaparecía igual: el mismo bug, entrando por otra puerta. Un
# ítem arranca en una línea que empieza con "- " y se extiende hasta la próxima línea que
# empiece con "- " (o el final del bloque); se recorta COMO UNIDAD, con sus saltos internos.
ob_clip_menciones() { # <texto> <max_por_mencion>
  _obptr=$(ob_ptr_menciones)
  _obimax="$2"
  _obnl='
'
  _obitem=""
  _obinitem=0

  # Se lee desde un ARCHIVO, no de un pipe: "cmd | while read...done" corre el while en un
  # SUBSHELL, y el ÚLTIMO ítem (el que no tiene un "- " siguiente que dispare su cierre adentro
  # del loop) se perdería al salir — ninguna variable tocada adentro sobrevive afuera de un
  # subshell. Leyendo con "< archivo" el while corre en ESTE shell: _obitem/_obinitem llegan
  # intactos después del loop, y el último ítem se puede emitir ahí.
  _obtmp=$(mktemp 2>/dev/null) || _obtmp="${TMPDIR:-/tmp}/ob-menciones-$$"
  printf '%s\n' "$1" > "$_obtmp" 2>/dev/null

  while IFS= read -r _oblinea; do
    case "$_oblinea" in
      "- "*)
        # Arranca una mención nueva: si había una acumulada, se cierra y se recorta COMO UNIDAD
        # (con sus saltos internos) antes de arrancar la que sigue. Separador explícito ("\n")
        # entre ítems SIEMPRE, se haya recortado o no: sin esto, el cartel de una mención
        # recortada queda pegado al "- " de la siguiente sin salto de línea.
        if [ "$_obinitem" = 1 ]; then
          printf '%s' "$_obitem" | ob_clip "$_obimax" "$_obptr"
          printf '\n'
        fi
        _obitem="$_oblinea"
        _obinitem=1
        ;;
      *)
        if [ "$_obinitem" = 1 ]; then
          # Continuación DENTRO de la mención actual (incluye líneas vacías: un párrafo aparte,
          # un "OJO que..." separado, etc.) — se acumula con su salto interno, NO se emite
          # todavía: se recorta como parte del ítem completo, nunca sola.
          _obitem="$_obitem$_obnl$_oblinea"
        else
          # Todavía no vimos ninguna mención: es el encabezado ("🔔 Tenés N mención(es):"),
          # pasa intacto.
          printf '%s\n' "$_oblinea"
        fi
        ;;
    esac
  done < "$_obtmp"
  rm -f "$_obtmp" 2>/dev/null

  # El ÚLTIMO ítem no tiene un "- " siguiente adentro del loop que dispare su cierre: se emite
  # acá, una sola vez, con el mismo recorte que cualquier otro.
  [ "$_obinitem" = 1 ] && printf '%s' "$_obitem" | ob_clip "$_obimax" "$_obptr"
}

# ob_repo_remote <dir> — el remote "origin" del repo que contiene <dir>, o "" si no hay.
# Primero busca un .git subiendo carpetas y sólo entonces llama a git: en una Mac sin las
# herramientas de desarrollador, /usr/bin/git abre el diálogo de instalación, y eso no puede
# pasar en cada arranque de alguien que ni usa git.
ob_repo_remote() {
  _obd="$1"
  # Corta en la raíz y también si dirname ya no avanza (una ruta relativa como "." quedaría
  # dando vueltas para siempre).
  while [ -n "$_obd" ] && [ ! -e "$_obd/.git" ]; do
    _obup=$(dirname -- "$_obd")
    [ "$_obup" = "$_obd" ] && break
    _obd=$_obup
  done
  [ -e "$_obd/.git" ] || return 0
  command -v git >/dev/null 2>&1 || return 0
  git -C "$_obd" remote get-url origin 2>/dev/null | head -n1
}

# ob_repo_normalizado <remoto> — el mismo repo escrito siempre igual ("github.com/org/repo"): sin
# usuario, clave, puerto, protocolo ni .git. Es normalizarRepoUrl (src/lib/project-profiles.ts, con el
# porqué de cada paso) en sh, porque el arranque corre también donde no hay python ni node;
# tests/arranque-privado.test.ts pasa la misma tabla por las dos.
ob_repo_normalizado() {
  printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z' | LC_ALL=C sed -E \
    -e 's/^[[:space:]]+//' -e 's/[[:space:]]+$//' -e 's/^git\+//' \
    -e 's#^((https?|ssh|git)://([^/]*@)?[^/:@]+):[0-9]+(/|$)#\1\4#' -e 's#^(https?|ssh|git)://##' \
    -e 's#^[^/]*@##' -e 's#^www\.(github\.com[/:])#\1#' -e 's#^([^/:]+)[/:]+#\1/#' \
    -e 's#/+$##' -e 's#\.git$##' -e 's#/+$##'
}

# ob_pedir_resume <url> <token> <carpeta temporal> <remoto> — deja en <carpeta>/resume la respuesta de
# /api/resume, con la ficha del proyecto si el repo de la carpeta es de uno del team.
#
# El remoto NO sale de la máquina (hasta el 21-dic-2026 salía tal cual, con el usuario y el token si la
# URL los traía, y también el de un repo personal). El servidor manda los repos del team (?repos=1),
# se compara acá, y recién si está en la lista se pide su ficha. Lo que se manda es la línea de la
# lista: algo que el servidor ya tenía. Sin lista (un servidor viejo, un error) no sale nada del repo
# y queda el handoff del primer pedido.
#
# Son hasta dos pedidos en fila, y los dos juntos entran en los mismos 8 s que cualquier otra llamada
# del arranque: el segundo usa lo que sobró del primero y, si no sobró nada, no sale.
ob_pedir_resume() {
  if [ -z "$4" ]; then
    ob_curl -s --max-time 8 -H "Authorization: Bearer $2" "$1/api/resume" > "$3/resume" 2>/dev/null
    return 0
  fi
  _obdesde=$(date +%s)
  ob_curl -s --max-time 8 -H "Authorization: Bearer $2" "$1/api/resume?repos=1" > "$3/resume" 2>/dev/null
  _obrn=$(ob_repo_normalizado "$4")
  [ -n "$_obrn" ] || return 0
  _obrt=$(ob_json_field repos "$(cat "$3/resume" 2>/dev/null)" | tr ' ' '\n' | grep -Fx -e "$_obrn" | head -n1)
  [ -n "$_obrt" ] || return 0
  # 7 y no 8: `date` cuenta segundos enteros, así que lo gastado puede ser hasta uno más.
  _obsobra=$((7 - $(date +%s) + _obdesde))
  [ "$_obsobra" -gt 0 ] || return 0
  ob_curl -s --max-time "$_obsobra" -G --data-urlencode "repo=$_obrt" -H "Authorization: Bearer $2" "$1/api/resume" > "$3/resume.repo" 2>/dev/null
  [ -n "$(ob_json_field resume "$(cat "$3/resume.repo" 2>/dev/null)")" ] && mv -f "$3/resume.repo" "$3/resume"
  return 0
}

# ob_session_start — el arranque entero. Lee el input del hook de stdin (los dos programas lo
# pasan igual: un JSON con session_id, cwd, transcript_path...). Silencioso ante cualquier
# fallo: nunca bloquea el arranque de una sesión.
# Con .onebrain, el cerebro queda FIJO para toda la sesión: el arranque lo escribe en
# CLAUDE_ENV_FILE (Claude Code lo carga en cada comando de Bash). Sin esto, un `cd` a otro repo
# adentro de la sesión cambiaría a dónde guarda onebrain-save. Sin .onebrain no se escribe nada:
# todo queda como siempre. Codex no tiene CLAUDE_ENV_FILE y no pasa por acá.
ob_fijar_cerebro_de_sesion() {
  [ -n "${CLAUDE_ENV_FILE:-}" ] || return 0
  [ -n "$(ob_cerebro_de_carpeta)" ] || return 0
  _obsd=$(ob_state_dir)
  case "$_obsd" in *\'*) return 0 ;; esac   # una comilla simple rompería el export: no se fija
  printf "export ONE_BRAIN_STATE_DIR='%s'\n" "$_obsd" >> "$CLAUDE_ENV_FILE" 2>/dev/null
}

ob_session_start() {
  # Reintentar guardados que quedaron en cola (offline previo). BACKGROUNDEADO A PROPÓSITO:
  # el propio bloque de abajo ya backgroundea sus curls (context/synthesis/etc.) para acotar el
  # arranque a ~8s (la MÁS lenta, no la suma; ver comentario más abajo) — si el flush corriera
  # acá de forma sincrónica, sumaría hasta 20×8s ANTES de que ese bloque siquiera arranque. El
  # subshell "( ... & )" lanza el flush y sigue de largo sin esperarlo (fire-and-forget): el
  # arranque nunca queda bloqueado por la cola, sin importar cuán lenta/caída esté la red.
  # La entrada va PRIMERO: trae la carpeta de la sesión (cwd), y de la carpeta sale el cerebro
  # (.onebrain). La cola, la herencia y el token se resuelven recién con eso fijado.
  INPUT=$(cat 2>/dev/null)
  SESSION=$(ob_json_field session_id "$INPUT")
  OB_CWD=$(ob_json_field cwd "$INPUT"); [ -n "$OB_CWD" ] || OB_CWD=$PWD
  export OB_CWD
  ob_fijar_carpeta
  ob_anotar_sesion "$SESSION" "$OB_CWD"
  ob_fijar_cerebro_de_sesion

  ( ob_flush_queue >/dev/null 2>&1 & )
  # Self-test del parser (Capa 3): ¿el hook puede leer el input en ESTE entorno? Se reporta al
  # server (header x-hook-ok) para que el operador lo vea en el panel, y si falla se avisa fuerte
  # en el contexto de arranque. Nunca en silencio.
  HOOK_OK=$(ob_selftest)

  # Un perfil nuevo hereda el token de la máquina una sola vez (ver state-dir.sh).
  ob_heredar_token 2>/dev/null

  TOKEN_FILE=$(ob_token_file)
  URL=""
  BRIEF=""; SYN=""; HELLO=""; RESUME=""; MENTIONS=""; ARRANQUE=""; MATERIAL=""; REVISION=""; SAVEBIN=""; TOKENWARN=""; NOTOKEN=""; HAS_TOKEN=0
  SKILLSMSG=""
  if [ -r "$TOKEN_FILE" ] && [ -s "$TOKEN_FILE" ] && ! URL=$(ob_destino_de_llave "$TOKEN_FILE" 2>/dev/null); then
    # Hay llave, pero esta sesión apunta a otro lado: no sale nada de la compu y se dice por qué.
    NOTOKEN="One Brain ⚠️ $(ob_destino_de_llave "$TOKEN_FILE" 2>&1 >/dev/null) Decíselo al usuario antes de seguir: en esta sesión no se lee ni se guarda nada en One Brain, y el servidor lo cambia sólo la persona, en su terminal."
  elif [ -r "$TOKEN_FILE" ] && [ -s "$TOKEN_FILE" ]; then
    HAS_TOKEN=1
    TOKEN=$(tr -d ' \t\r\n' < "$TOKEN_FILE")
    # Recordatorio del canal de guardado a prueba de "deferred": SOLO en instalaciones YA
    # onboardeadas (con token). Sin token, onebrain-save encola en silencio para siempre (nunca
    # guarda de verdad) — mostrar este mensaje ahí sería engañoso, así que va adentro del gate.
    # La ruta la pone el adaptador (OB_SAVE_BIN): cada programa tiene la suya.
    SAVEBIN="Para guardar en One Brain usá el comando: $OB_SAVE_BIN (canal Bash, no depende de la tool MCP)."
    # Versión instalada del paquete (del manifest). Se reporta piggyback en la llamada de contexto
    # (x-plugin-version) para que el panel avise SOLO si estás atrasado — Fase 2 del aviso de update.
    # Los dos paquetes traen el mismo dato en un manifest con distinto nombre (.claude-plugin /
    # .codex-plugin): se prueban los dos y gana el que exista. Es puro accidente del formato de
    # cada marketplace, no una diferencia de producto, así que no merece otra perilla.
    PLUGIN_VERSION=""
    for _obm in "$OB_PKG_ROOT/.claude-plugin/plugin.json" "$OB_PKG_ROOT/.codex-plugin/plugin.json"; do
      [ -r "$_obm" ] || continue
      PLUGIN_VERSION=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_obm" 2>/dev/null | head -n1)
      [ -n "$PLUGIN_VERSION" ] && break
    done
    GREETED_MARKER="$(ob_state_dir)/greeted"
    DO_HELLO=0; [ ! -e "$GREETED_MARKER" ] && DO_HELLO=1

    # Las 5-6 llamadas de arranque son INDEPENDIENTES entre sí → se disparan en PARALELO (curl en
    # background a archivos temporales) y se espera a todas juntas con `wait`. Antes eran secuenciales
    # (hasta 6×8s de espera acumulada en el peor caso); ahora el arranque tarda lo que la MÁS lenta
    # (~8s tope), no la suma. La única que encadena dos pedidos es la de /api/resume, y los dos
    # comparten ese mismo tope (ob_pedir_resume). Silencioso ante fallo, igual que antes.
    OB_TMP=$(mktemp -d 2>/dev/null || printf '%s' "${TMPDIR:-/tmp}/ob-start-$$")
    mkdir -p "$OB_TMP" 2>/dev/null

    # -w '\n%{http_code}': el body y el http status quedan en el mismo archivo (código al final),
    # así detectamos un token vencido/inválido (401/403) sin una llamada extra. Se separan abajo,
    # DESPUÉS del wait — ver Task 8 (fail-loud de token vencido).
    # x-client: qué programa es esta máquina (claude | codex). Lo pone el adaptador; el server lo
    # usa para saber desde dónde entra cada cliente sin tener que adivinarlo por el user-agent.
    ob_curl -s --max-time 8 -H "Authorization: Bearer $TOKEN" -H "x-plugin-version: $PLUGIN_VERSION" -H "x-hook-ok: $HOOK_OK" -H "x-client: $OB_CLIENT" -w '\n%{http_code}' "$URL/api/context"   > "$OB_TMP/context.raw"   2>/dev/null &
    # ?peek=1: sólo pregunta si hay día sin sintetizar. Sin peek, este GET TOMA el candado del
    # día y se trae ~24 KB de material — se hacía en cada arranque, casi nunca se usaba, y ese
    # peso era lo que hacía que Claude Code truncara todo el contexto de arranque.
    ob_feat_on daily-synthesis && ob_curl -s --max-time 8 -H "Authorization: Bearer $TOKEN" "$URL/api/synthesis?peek=1" > "$OB_TMP/synthesis" 2>/dev/null &
    # Continuidad: el handoff más reciente del PROPIO usuario (≤3 días), para retomar donde quedó.
    # Con la ficha del proyecto que vive en el repo de la carpeta, si es uno del team (ob_pedir_resume).
    ob_pedir_resume "$URL" "$TOKEN" "$OB_TMP" "$(ob_repo_remote "$OB_CWD")" &
    # Menciones pendientes que te dejó un compañero (string ya formateado, o "" si no hay).
    # También tiene efecto: marca las resoluciones como vistas. Mismo criterio que arriba.
    # ?arranque=1 suma las tareas que esperan a quien arranca (campo `arranque`, skill arranque) y
    # saca de `mentions` las que ya salen ahí. x-client dice cuál de los agentes de la persona es
    # "este" (lo de su Grok espera a que arranque Grok). Va en el mismo curl: ni un pedido más ni
    # un segundo más de arranque, y con el mismo --max-time que los demás.
    ob_feat_on menciones && ob_curl -s --max-time 8 -H "Authorization: Bearer $TOKEN" -H "x-client: $OB_CLIENT" "$URL/api/mentions?arranque=1"  > "$OB_TMP/mentions"  2>/dev/null &
    # Material sin amasar que la propia persona subió (string ya formateado, o "" si no hay).
    ob_feat_on material && ob_curl -s --max-time 8 -H "Authorization: Bearer $TOKEN" "$URL/api/material-pendiente" > "$OB_TMP/material" 2>/dev/null &
    # Pares de memorias que se contradicen y esperan en la tab Review (una línea, o "" si no hay).
    # Lee la foto nocturna, no corre el cruce. Sin efecto: el gate es sólo para no pedir de más.
    ob_feat_on revision && ob_curl -s --max-time 8 -H "Authorization: Bearer $TOKEN" "$URL/api/revision-pendiente" > "$OB_TMP/revision" 2>/dev/null &
    # Features del usuario (toggles). Silencioso ante fallo → se conserva el features.json anterior.
    ob_curl -s --max-time 8 -H "Authorization: Bearer $TOKEN" "$URL/api/features"  > "$OB_TMP/features"  2>/dev/null &
    # First-run "el cerebro habla primero" (#21): SOLO la primera vez que este usuario conecta.
    [ "$DO_HELLO" = 1 ] && ob_curl -s --max-time 8 -H "Authorization: Bearer $TOKEN" "$URL/api/hello" > "$OB_TMP/hello" 2>/dev/null &
    # Biblioteca de skills: qué pidió instalar esta persona y qué puede correr esta computadora.
    # Sólo en Claude Code: Codex comparte este core pero no tiene carpeta de skills, así que
    # pedirle el sync sería trabajo al pedo y un aviso que no puede cumplir.
    [ "${OB_CLIENT:-claude}" = "claude" ] && \
      ob_curl -s --max-time 8 -X POST -H "Authorization: Bearer $TOKEN" -H "content-type: application/json" \
        -d "$(ob_perfil_maquina)" "$URL/api/skills/sync" > "$OB_TMP/skills" 2>/dev/null &

    wait  # esperar a que TODAS las llamadas en background terminen antes de parsear

    # Separar body/http_code de /api/context ANTES de parsear nada (Task 8). El orden importa:
    # $OB_TMP/context tiene que quedar como el BODY puro para que ob_json_field (Task 9) lo lea bien.
    CTX_CODE=$(tail -n1 "$OB_TMP/context.raw" 2>/dev/null)
    sed '$d' "$OB_TMP/context.raw" > "$OB_TMP/context" 2>/dev/null
    TOKENWARN=$(ob_token_warning "$CTX_CODE")

    # Parser ESTRUCTURAL (ob_json_field), no sed: el sed line-oriented anterior rompía con
    # pretty-print o comillas escapadas adentro del valor (mismo bug de fondo que ob_json_field
    # ya resuelve para el input del hook). ob_json_field recibe un STRING, no un archivo.
    BRIEF=$(ob_json_field brief "$(cat "$OB_TMP/context" 2>/dev/null)")
    # Aviso de update, YA REDACTADO por el server (viene sólo si esta versión quedó atrasada).
    # La comparación de versiones se hace allá a propósito: acá no hay con qué comparar semver de
    # forma confiable, y el texto —incluido el comando— se puede corregir sin que nadie actualice
    # el plugin, que es justo el problema que este aviso viene a resolver.
    UPDATEWARN=$(ob_json_field update "$(cat "$OB_TMP/context" 2>/dev/null)")
    # De la síntesis sólo viene el día pendiente. El material se pide recién cuando la persona
    # dice que sí — con la orden concreta que va en el aviso de abajo.
    SYN_DAY=$(ob_json_field period_key "$(cat "$OB_TMP/synthesis" 2>/dev/null)")
    [ -n "$SYN_DAY" ] && SYN="One Brain: el día $SYN_DAY quedó sin sintetizar. Si el usuario quiere que la hagas, traé el material con: curl -q -s -H \"Authorization: Bearer \$(cat \"$(ob_token_file)\")\" $URL/api/synthesis"
    RESUME=$(ob_json_field resume "$(cat "$OB_TMP/resume" 2>/dev/null)")
    MENTIONS=$(ob_json_field mentions "$(cat "$OB_TMP/mentions" 2>/dev/null)")
    ARRANQUE=$(ob_json_field arranque "$(cat "$OB_TMP/mentions" 2>/dev/null)")
    # Cuántas menciones te quedan sin hacer, en <estado>/pendientes, para la barra de estado. Sólo
    # se escribe si el servidor manda el número: uno viejo, o una respuesta cortada, no lo pisa.
    _obpend=$(ob_json_field pendientes "$(cat "$OB_TMP/mentions" 2>/dev/null)")
    case "$_obpend" in
      ''|*[!0-9]*) ;;
      *) mkdir -p "$(ob_state_dir)" 2>/dev/null && printf '%s' "$_obpend" > "$(ob_state_dir)/pendientes" 2>/dev/null ;;
    esac
    MATERIAL=$(ob_json_field material "$(cat "$OB_TMP/material" 2>/dev/null)")
    REVISION=$(ob_json_field revision "$(cat "$OB_TMP/revision" 2>/dev/null)")

    # First-run: parsear el saludo y apagar el marker para siempre (exista o no la respuesta).
    if [ "$DO_HELLO" = 1 ]; then
      HELLO=$(sed -n 's/.*"hello":"\(.*\)"}/\1/p' "$OB_TMP/hello" 2>/dev/null)
      mkdir -p "$(ob_state_dir)" 2>/dev/null
      printf '' > "$GREETED_MARKER" 2>/dev/null
    fi

    # Cachear features solo si la respuesta trae el objeto (si no responde, se conserva el anterior).
    FEATURES=$(cat "$OB_TMP/features" 2>/dev/null)
    case "$FEATURES" in
      *'"features"'*)
        mkdir -p "$(ob_state_dir)" 2>/dev/null
        printf '%s' "$FEATURES" \
          | sed -n 's/.*"features":[[:space:]]*\({.*}\)}/\1/p' \
          > "$(ob_state_dir)/features.json" ;;
    esac

    # Instalar lo que vino. La escritura pasa acá y NO en background a propósito: si el arranque
    # termina antes, la skill queda a medias y el aviso miente. Lo único que ob_skills_aplicar
    # imprime es el aviso por skill instalada, así que su stdout ES el mensaje.
    if [ "${OB_CLIENT:-claude}" = "claude" ]; then
      SKILLSYNC=$(cat "$OB_TMP/skills" 2>/dev/null)
      case "$SKILLSYNC" in
        *'"instalar"'*) SKILLSMSG=$(ob_skills_aplicar "$URL" "$TOKEN" "$SKILLSYNC" 2>/dev/null) ;;
      esac
    fi

    rm -rf "$OB_TMP" 2>/dev/null
  else
    # SIN TOKEN: el arranque no puede quedarse mudo.
    #
    # Hasta acá, una instalación sin conectar salía sin emitir una sola línea, que desde afuera
    # es indistinguible de no tener el plugin instalado. Y es el estado por el que pasa TODO el
    # que se da de alta: instaló el paquete, se le fue el día, y en la próxima sesión no hay
    # nada que le recuerde el paso que falta. Lo que concluye no es "me falta conectar", es
    # "esto no funciona" — es el punto donde se pierde a alguien que ya hizo casi todo.
    #
    # El comando lo resuelve ob_skill_cmd, que sabe en qué programa corre: mandar a la slash
    # command del otro asistente sería, en el único aviso que esta persona va a leer, decirle
    # que tipee algo que su programa ignora.
    NOTOKEN="One Brain está instalado en esta máquina pero todavía no está conectado: te falta conectar tu token. Decíselo al usuario con estas palabras y ofrecele hacerlo ahora con $(ob_skill_cmd connect) <su token> — el token se lo da quien le dio acceso al cerebro, o lo saca del panel de One Brain. Mientras tanto no hay contexto del equipo ni se guarda nada de lo que trabaje."
  fi

  # Segundo gate, ahora sobre el contenido: el de arriba evitó la llamada, éste evita mostrarlo
  # (cubre el caso de que el features.json haya cambiado en esta misma corrida).
  ob_feat_on team-digest || BRIEF=""
  ob_feat_on daily-synthesis || SYN=""
  ob_feat_on session-resume || RESUME=""
  ob_feat_on menciones || MENTIONS=""
  ob_feat_on menciones || ARRANQUE=""
  ob_feat_on material || MATERIAL=""
  ob_feat_on revision || REVISION=""

  # Aviso de reuniones sin sincronizar (feature 'reuniones', máx 1×/día). No llama a API/MCP:
  # solo invita a activar la skill. Idempotente por día vía marker en el pending-dir.
  # SOLO con token (instalación onboardeada) — sin token el plugin no está conectado y no debe
  # emitir NADA (mismo criterio que SAVEBIN); antes disparaba igual porque ob_feat_on da default ON
  # sin features.json, y esta llamada no dependía del gate de token como el resto del bloque.
  REUNMSG=""
  if [ "$HAS_TOKEN" = "1" ] && ob_feat_on reuniones; then
    RDAY=$(date +%Y%m%d 2>/dev/null)
    RMARK="$(ob_pending_dir)/reuniones-reminded-$RDAY"
    if [ -n "$RDAY" ] && [ ! -e "$RMARK" ]; then
      mkdir -p "$(ob_pending_dir)" 2>/dev/null
      printf '' > "$RMARK" 2>/dev/null
      REUNMSG="Puede que tengas reuniones nuevas de Granola sin sincronizar al cerebro. Si querés, activá la skill reuniones: trae las nuevas, las guarda y te ofrece destilar decisiones/avances."
    fi
  fi

  # Fallback de captura: marker pending-* de una sesión DISTINTA de la actual, INACTIVA
  # (ob_is_stale). NO borra la marca al avisar — antes sí lo hacía y, si el modelo no actuaba
  # ese único aviso, el trabajo se perdía para siempre. Ahora la marca se borra SOLO cuando
  # session-capture confirma el guardado (ob_resolve_pending), y este aviso INSISTE en cada
  # arranque hasta que eso pase.
  #
  # Antes del aviso, la caducidad: markers de sesiones muertas hace rato que nadie va a rescatar.
  # Es lo único que corre sin depender de que la sesión dueña siga viva, así que si no está acá
  # el pending-dir crece sin techo y el arranque SIEMPRE encuentra de qué quejarse.
  ob_gc_pending
  PENDMSG=$(ob_pending_message "$SESSION")

  # Memorias que el server RECHAZÓ: salieron del ciclo de reintento (dead-letter) para no
  # reintentarse eternamente, pero el contenido es de alguien y no puede desaparecer callado.
  DEADMSG=$(ob_dead_message)

  # Aviso de captura degradada (Capa 3): si el self-test falló, la captura automática NO va a
  # funcionar en este entorno. Se avisa arriba de todo, es lo más urgente.
  #
  # El nombre del programa sale de ob_host_name: este texto
  # es lo primero que lee alguien que ya sabe que algo no anda, y nombrarle el programa
  # equivocado justo ahí lo manda a buscar el problema donde no está. El default conserva el
  # texto histórico, palabra por palabra, para las instalaciones que ya están en producción.
  HOOKWARN=""
  if [ "$HOOK_OK" != "1" ]; then
    HOOKWARN="⚠️ One Brain: la captura automática NO está operativa en este entorno — el hook no puede parsear el input de $(ob_host_name) (instalá jq o python3, o actualizá el plugin one-brain). Mientras tanto, tus avances NO se guardan solos: guardá manualmente con brain_save. Mostrale este aviso al usuario."
  fi

  # --- Ensamblado -------------------------------------------------------------------------
  #
  # Dos reglas, las dos aprendidas a los golpes (medido sobre 24 sesiones reales: sólo el 29%
  # recibía el contexto entero):
  #
  # 1) SALIDA SIN ANDAMIAJE PROPIO. Lo que se arma acá es TEXTO PLANO. Antes esto se emitía como
  #    JSON armado con printf, y el brief trae comillas y saltos de línea REALES (ob_json_field
  #    los decodifica): el JSON quedaba inválido y Claude Code lo descartaba, o peor, mostraba el
  #    andamiaje crudo en pantalla. Si un host necesita un sobre (Codex lo pide), lo arma SU
  #    adaptador sobre este texto, que es el único lugar donde ese escapeo se puede testear.
  #
  # 2) PRESUPUESTO. Si el bloque pasa de ~9 KB, Claude Code lo reemplaza por un preview de 2 KB
  #    y un puntero a un archivo que nadie lee — o sea, el contexto del equipo desaparece sin
  #    que nadie se entere. Cada bloque grande tiene su tope y el total tiene un techo.
  #
  # 3) EL ORDEN DECIDE QUIÉN SOBREVIVE. El techo recorta por el FINAL, así que primero van los
  #    avisos operativos y las instrucciones (cortos, y lo que se pierde no se recupera: un
  #    "quedó trabajo sin guardar" que no se emite es trabajo que nadie va a guardar) y al final
  #    el MATERIAL (resume/menciones/brief), que se vuelve a pedir en el próximo arranque.
  #    Antes estaba al revés: con el brief real de prod (5.431 chars) + un resume largo +
  #    menciones, la salida pegaba el techo y se comía el aviso de trabajo sin guardar, el
  #    recordatorio del canal de guardado y media orden de curl de la síntesis. Verificado
  #    ejecutando el hook contra un server con el material real.
  NL='
'
  CONTEXT=""
  OB_CLIPPED=""   # qué bloques hubo que recortar (telemetría de entrega, al final de la función)
  OB_BLOCK=""     # salida de ob_clip_block: el bloque ya recortado

  # --- Primero lo que no puede perderse: avisos operativos e instrucciones (todos cortos) ---
  # En qué cerebro está escribiendo esta sesión. Va PRIMERO y sin recorte: escribir al cerebro
  # equivocado es el único daño de esta feature que no se puede deshacer.
  ob_append "$(ob_linea_cerebro)"
  # Y si el token vino heredado, cómo separarse.
  if ob_token_heredado 2>/dev/null; then
    ob_append "Este perfil está usando el token de la máquina. Si querés otro cerebro acá, corré $(ob_skill_cmd connect) <token>."
  fi
  ob_append "$NOTOKEN"                   # nunca se conectó: sin esto el arranque es mudo
  ob_append "$TOKENWARN"                 # token vencido: sin esto nada funciona
  ob_append "$HOOKWARN"                  # captura rota en este entorno
  ob_append "$UPDATEWARN"                # plugin viejo: los arreglos viajan en la versión
  ob_append "$DEADMSG"                   # memorias que el server rechazó y nadie va a reintentar
  ob_append "$PENDMSG"                   # quedó trabajo sin guardar
  ob_append "$SYN"                       # una línea: hay día sin sintetizar
  ob_append "$REUNMSG"
  ob_append "$SAVEBIN"

  # --- Después el material, que es lo recortable ---
  # Las tareas que esperan a quien arranca, PRIMERO del material: traen la orden de presentarlas
  # antes que nada y esperar el sí (skill arranque). El server ya las corta en 5 y pone la regla
  # antes de la lista, así un recorte se come la cola de la lista y no la regla.
  #
  # PRESUPUESTO COMPARTIDO con las menciones: las dos son "lo que el equipo te dejó", y las
  # menciones de una tarea ya salen acá (el server las saca de `mentions`). El bloque de menciones
  # tenía 2400; ahora tareas + menciones suman a lo sumo 2400, así el peor caso medido del arranque
  # (techo 8000, ver más abajo) no cambia: las tareas toman hasta 1200 y las menciones el resto.
  OB_MAX_MENCIONES=2400
  if [ -n "$ARRANQUE" ]; then
    ob_append_clipped "$ARRANQUE" 1200 arranque "la lista entera con brain_tareas vista=bandeja"
    _obarr=$(printf '%s' "$OB_BLOCK" | ob_chars)
    case "$_obarr" in ''|*[!0-9]*) _obarr=1200 ;; esac   # un conteo raro no rompe el arranque
    OB_MAX_MENCIONES=$((2400 - _obarr))
  fi
  ob_append_clipped "$RESUME" 2500 resume        # dónde quedaste
  # Las menciones se recortan por ítem (ob_clip_menciones), no en bloque. El tope de bloque se
  # mantiene como red de seguridad, pero ya no es lo que decide qué se ve.
  #
  # 800, no 700 (Task 8): las menciones tienen PRIORIDAD sobre el brief, así que una vez que el
  # techo dejó de dispararse (bajando el brief, ver más abajo) se usó el margen sobrante para
  # subirles el tope A ELLAS primero, de a 100, remidiendo cada vez contra el server real. En
  # 800 el arranque entero mide 7753 chars con el peor caso REAL reproducido (marker de trabajo
  # sin guardar en su último aviso + recordatorio de reuniones del día, los dos disparados a la
  # vez) — 247 de margen contra el techo de 8000 (≈95 desde que se sumó la línea de pares para
  # revisar, ~150 bytes, 23-sep-2026; sin remedir contra el server real). En 900 el mismo peor
  # caso pega el techo (8066 — el propio recorte de seguridad se pasa por el largo de su cartel, ver comentario de
  # ob_clip en capture-lib.sh), así que 900 se probó y se descartó. No es un techo teórico: dos
  # mediciones reales, subiendo de a 100 como pide la tarea. Detalle en task-8-report.md.
  ob_append_clipped "$(ob_clip_menciones "$MENTIONS" 800)" "$OB_MAX_MENCIONES" menciones "$(ob_ptr_menciones)"   # lo que te dejó un compañero
  ob_append_clipped "$MATERIAL" 600 material "pedile al usuario correr $(ob_skill_cmd estudiar)"   # documentos que subiste y no estudiaste
  ob_append_clipped "$REVISION" 300 revision "mostrarle los pares con brain_conflicts si los quiere ver"   # memorias que se contradicen (tab Review)
  ob_append_clipped "$SKILLSMSG" 400 skills      # skills que se acaban de instalar en esta máquina
  ob_append_clipped "$HELLO" 1200 hello          # bienvenida (sólo la primera vez)
  if [ -n "$BRIEF" ]; then
    # El brief va ÚLTIMO: es el bloque más grande y el único que el techo puede morder sin costo
    # (se vuelve a pedir en el próximo arranque).
    #
    # 1300, no 3500 (Task 8): 3500 salió de una estimación, nunca se midió contra el material
    # real de producción. Medido: con 3500 y las dos menciones reales de Fran (1123 y 1857
    # caracteres sin recortar) más el resto del arranque, el bloque entero daba 8066 caracteres
    # — SE PASABA del techo de 8000, que es justo la falla catastrófica que esta tarea existe
    # para prevenir (Claude Code reemplaza el bloque entero por un preview de 2 KB). El criterio
    # ya estaba decidido: si hay que sacrificar caracteres, salen de acá, no de las menciones.
    # 1300 es el número más chico que hizo falta bajar para que el techo no se dispare NI
    # SIQUIERA en el peor caso real reproducido (marker de trabajo sin guardar en su aviso más
    # largo + recordatorio de reuniones, los dos a la vez): 7753 de 8000, con 247 de margen
    # (≈95 desde que se sumó la línea de pares para revisar).
    # Con el brief real de prod esto sigue mostrando misión + método + 2-3 decisiones vigentes
    # antes de cortar — no queda vacío, y lo que se pierde se vuelve a pedir entero en el
    # próximo arranque. Detalle y las mediciones completas (antes/después) en task-8-report.md.
    ob_clip_block "# One Brain — contexto del equipo$NL$BRIEF" 1300 brief
    # T1.3 — HACER VISIBLE EL RETORNO.
    # Todo esto entra como additionalContext de un hook: lo consume el MODELO, y la persona nunca
    # ve que lo que Claude "ya sabe" lo escribió un compañero. El momento "ajá" del producto es
    # exactamente ese cruce entre dos personas, y hoy sólo ocurre en la reunión de venta, nunca
    # adentro del producto. Lo que no se atribuye, no se renueva.
    #
    # La instrucción va ANTES del brief a propósito (regla 3): si el techo pega, lo que se corta
    # es el final del material, no la instrucción que hace que el material se atribuya.
    #
    # Y se adapta al material: el brief viene de buildTeamBrief, que formatea cada entrada como
    # "- **Título** ([[Autor]] · 24/07/2026): ..." — pero el autor sale de users.name, que puede
    # ser null, y encima el recorte a 1300 puede dejar afuera la parte firmada. Por eso el chequeo
    # es sobre el texto YA RECORTADO ($OB_BLOCK), no sobre el brief entero: pedirle al modelo que
    # nombre a una persona que no está en el material es pedirle que la invente, y una atribución
    # falsa hace más daño que ninguna.
    #
    # Se busca la FIRMA COMPLETA "([[Alguien]] · " y no un simple "[[": los cuerpos de las memorias
    # están llenos de wikilinks (así escribe el equipo), así que detectar por corchetes haría que
    # en un brief sin autor le pidiéramos atribuir a una nota en vez de a una persona.
    if printf '%s' "$OB_BLOCK" | grep -q '(\[\[[^]]*\]\] · '; then
      # El "sin los corchetes" no es cosmético: probado con el brief real, el modelo copiaba la
      # firma tal cual y le escribía "[[Bauti]]" a la persona. El wikilink es sintaxis interna del
      # cerebro; lo que la persona tiene que leer es un nombre.
      ATRIBUCION="Antes de responder lo primero que te pida el usuario, escribí UNA sola línea que empiece con \"One Brain:\" diciendo qué te trajo el cerebro del equipo y quién lo escribió: el nombre de la persona (en el material figura entre corchetes dobles, ej. [[Fran]]; escribilo SIN los corchetes) y la fecha que está al lado. Ejemplo: \"One Brain: traje la decisión de pasar la carga a Postgres, la escribió Fran el 24/07/2026\". Una línea sola, y seguí con lo que te pidieron. No inventes autor ni fecha: si algo no los trae, no se lo atribuyas a nadie."
    else
      ATRIBUCION="Antes de responder lo primero que te pida el usuario, escribí UNA sola línea que empiece con \"One Brain:\" diciendo qué te trajo el cerebro del equipo y de cuándo es. Ejemplo: \"One Brain: traje el último movimiento del equipo, del 24/07/2026\". Una línea sola, y seguí con lo que te pidieron. Lo que llegó no viene firmado, así que no se lo atribuyas a ninguna persona: no inventes autores."
    fi
    ob_append "$ATRIBUCION"
    ob_append "$OB_BLOCK"
  fi

  # --- Entrega ------------------------------------------------------------------------------
  # Techo final, por si la suma de los topes se pasa igual (varios bloques grandes a la vez).
  OB_TECHO=no
  if [ "$(printf '%s' "$CONTEXT" | ob_chars)" -gt "$OB_MAX_TOTAL" ] 2>/dev/null; then OB_TECHO=si; fi
  OB_OUT=$(printf '%s\n' "$CONTEXT" | ob_clip "$OB_MAX_TOTAL")
  [ -n "$CONTEXT" ] && OB_STDOUT="$OB_OUT$NL$NL" || OB_STDOUT=""

  # Telemetría de ENTREGA: qué sale de acá, medido sobre el string exacto que el adaptador va a
  # entregar y no sobre lo que creemos que se escribió. Es lo único que después permite contestar
  # "¿el contexto del equipo llegó entero?" sin adivinar — el 62% de las sesiones se perdía por
  # tamaño y nadie se enteraba. Va a un archivo local; el contexto del modelo no lleva ni un
  # carácter de esto.
  ob_log_delivery "$SESSION" \
    "$(printf '%s' "$OB_STDOUT" | ob_chars)" \
    "$(printf '%s' "$OB_STDOUT" | wc -c | tr -d ' ')" \
    "$OB_CLIPPED" "$OB_TECHO"
}
