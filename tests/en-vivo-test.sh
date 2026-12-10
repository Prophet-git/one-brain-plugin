#!/bin/sh
# Tests de scripts/en-vivo.sh: la card viva desde el plugin (PR H, 29-nov-2026).
#
# El plugin registra el hook de la card viva en hooks/hooks.json (PreToolUse, PostToolUse y Stop).
# El envoltorio corre el mismo hook que deja la app de Mac (core/en-vivo/hook.sh, copia de
# scripts/en-vivo/hook.sh) con la URL de One Brain resuelta, y no hace nada si la app o la línea de
# ob ya lo dejaron en settings.json (con los dos, cada evento llegaría dos veces).
#
# Cada caso corre con un HOME falso y un curl falso que anota con qué lo llamaron: nada sale a la red.

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="$DIR/../scripts/en-vivo.sh"
HOOKS="$DIR/../hooks/hooks.json"

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ✓ %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  ✗ %s\n     %s\n' "$1" "$2"; }

EVENTO='{"hook_event_name":"PreToolUse","tool_name":"Read","tool_use_id":"tu1","session_id":"s1","tool_input":{"file_path":"/x/secreto.ts"}}'
TAREA="0709a2a3-1b2c-4d5e-8f90-123456789abc"

nuevo_home() {
  H=$(mktemp -d)
  mkdir -p "$H/.claude" "$H/falsos"
  cat > "$H/falsos/curl" <<'CURL'
#!/bin/sh
printf '%s\n' "$*" >> "$HOME/curl-args.log"
cat >> "$HOME/curl-cuerpo.log"
exit 0
CURL
  chmod 755 "$H/falsos/curl"
  printf '%s' "$H"
}

# correr <home> [VAR=valor ...]: el envoltorio con el evento por stdin y sólo el ambiente que se pasa.
correr() {
  h=$1; shift
  printf '%s' "$EVENTO" | env -i HOME="$h" PATH="$h/falsos:/usr/bin:/bin" "$@" sh "$SCRIPT"
}

echo "en-vivo.sh"

# 1. Con la llave del agente y la tarea, manda el evento a la URL del servidor de la llave.
H=$(nuevo_home)
mkdir -p "$H/.config/one-brain"; printf 'http://127.0.0.1:3999\n' > "$H/.config/one-brain/servidor"
correr "$H" ONEBRAIN_AGENTE_TOKEN=ob_ag_prueba ONEBRAIN_TAREA="$TAREA"; st=$?
if [ "$st" -eq 0 ] && grep -q -- "-X POST http://127.0.0.1:3999/api/agente/eventos" "$H/curl-args.log" 2>/dev/null; then ok "manda el evento a la URL de ~/.config/one-brain/servidor"
else bad "manda el evento a la URL de ~/.config/one-brain/servidor" "status=$st args=$(cat "$H/curl-args.log" 2>/dev/null)"; fi
if grep -q '"resumen": "secreto.ts"' "$H/curl-cuerpo.log" 2>/dev/null && ! grep -q '/x/secreto.ts' "$H/curl-cuerpo.log"; then ok "el cuerpo es el recortado del hook (el nombre del archivo, no la ruta)"
else bad "el cuerpo es el recortado del hook" "$(cat "$H/curl-cuerpo.log" 2>/dev/null)"; fi
rm -rf "$H"

# 2. ONEBRAIN_URL manda sobre el archivo; sin ninguno, la de producción (la misma que capture-lib.sh).
H=$(nuevo_home)
correr "$H" ONEBRAIN_AGENTE_TOKEN=ob_ag_prueba ONEBRAIN_TAREA="$TAREA" ONEBRAIN_URL=http://127.0.0.1:4111
if grep -q "http://127.0.0.1:4111/api/agente/eventos" "$H/curl-args.log" 2>/dev/null; then ok "ONEBRAIN_URL gana"; else bad "ONEBRAIN_URL gana" "$(cat "$H/curl-args.log" 2>/dev/null)"; fi
rm -f "$H/curl-args.log"
correr "$H" ONEBRAIN_AGENTE_TOKEN=ob_ag_prueba ONEBRAIN_TAREA="$TAREA"
if grep -q "https://onebrain.prophet.lat/api/agente/eventos" "$H/curl-args.log" 2>/dev/null; then ok "sin URL, la por defecto del plugin"; else bad "sin URL, la por defecto del plugin" "$(cat "$H/curl-args.log" 2>/dev/null)"; fi
rm -rf "$H"

# 3. Sin la llave del agente (la sesión de una persona) no manda nada y sale 0 callado.
H=$(nuevo_home)
salida=$(correr "$H" ONEBRAIN_TAREA="$TAREA" 2>&1); st=$?
if [ "$st" -eq 0 ] && [ -z "$salida" ] && [ ! -f "$H/curl-args.log" ]; then ok "sin llave de agente: nada, callado, sale 0"
else bad "sin llave de agente: nada, callado, sale 0" "status=$st salida=$salida"; fi
rm -rf "$H"

# 4. Si la app de Mac o la línea de ob ya lo registraron en settings.json, el del plugin no manda
#    (si no, cada evento llega dos veces).
H=$(nuevo_home)
# Registrado para el evento que llega (PreToolUse): desde la vuelta 7 se mira por evento (caso 5c).
printf '{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"ONEBRAIN_URL=x %s/.config/one-brain/en-vivo/hook.sh"}]}]}}' "$H" > "$H/.claude/settings.json"
correr "$H" ONEBRAIN_AGENTE_TOKEN=ob_ag_prueba ONEBRAIN_TAREA="$TAREA"; st=$?
if [ "$st" -eq 0 ] && [ ! -f "$H/curl-args.log" ]; then ok "ya registrado en settings.json: el del plugin no duplica"
else bad "ya registrado en settings.json: el del plugin no duplica" "status=$st"; fi
rm -rf "$H"

# 5. hooks.json lo registra en los tres eventos, Pre/Post async con matcher "*", Stop sin matcher.
if python3 - "$HOOKS" <<'PY'
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
cmd = "\"${CLAUDE_PLUGIN_ROOT}\"/scripts/en-vivo.sh"
def nuestros(ev):
    return [x for g in h.get(ev, []) for x in g.get("hooks", []) if x.get("command") == cmd]
for ev in ("PreToolUse", "PostToolUse"):
    g = [g for g in h.get(ev, []) if any(x.get("command") == cmd for x in g.get("hooks", []))]
    assert len(g) == 1 and g[0].get("matcher") == "*", ev
    assert nuestros(ev)[0].get("async") is True and nuestros(ev)[0].get("timeout") == 5, ev
s = nuestros("Stop")
assert len(s) == 1 and not s[0].get("async") and s[0].get("timeout") == 5
PY
then ok "hooks.json registra PreToolUse, PostToolUse y Stop"; else bad "hooks.json registra PreToolUse, PostToolUse y Stop" "mirá $HOOKS"; fi

# 5b. Notification (#3 de la vuelta 7): el de permission_prompt viaja sin el texto del aviso; otro tipo no viaja.
H=$(nuevo_home)
EVENTO='{"hook_event_name":"Notification","notification_type":"permission_prompt","session_id":"s1","message":"Claude needs your permission to use Bash en cliente-secreto"}'
correr "$H" ONEBRAIN_AGENTE_TOKEN=ob_ag_prueba ONEBRAIN_TAREA="$TAREA" ONEBRAIN_URL=http://127.0.0.1:4111
if grep -q '"hook_event_name": "Notification"' "$H/curl-cuerpo.log" 2>/dev/null && ! grep -q 'cliente-secreto\|permission' "$H/curl-cuerpo.log"; then ok "Notification de permiso: sale el evento, nunca el texto"
else bad "Notification de permiso: sale el evento, nunca el texto" "$(cat "$H/curl-cuerpo.log" 2>/dev/null)"; fi
rm -f "$H/curl-args.log" "$H/curl-cuerpo.log"
EVENTO='{"hook_event_name":"Notification","notification_type":"idle_prompt","session_id":"s1","message":"Claude is waiting"}'
correr "$H" ONEBRAIN_AGENTE_TOKEN=ob_ag_prueba ONEBRAIN_TAREA="$TAREA" ONEBRAIN_URL=http://127.0.0.1:4111
if [ ! -f "$H/curl-args.log" ]; then ok "otro Notification (idle_prompt) no manda nada"; else bad "otro Notification (idle_prompt) no manda nada" "$(cat "$H/curl-cuerpo.log")"; fi
rm -rf "$H"
if python3 - "$HOOKS" <<'PY'
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
g = [g for g in h.get("Notification", []) if any(x.get("command") == "\"${CLAUDE_PLUGIN_ROOT}\"/scripts/en-vivo.sh" for x in g.get("hooks", []))]
assert len(g) == 1 and g[0].get("matcher") == "permission_prompt"
PY
then ok "hooks.json registra Notification con permission_prompt"; else bad "hooks.json registra Notification con permission_prompt" "mirá $HOOKS"; fi

# 5c. Con la app instalada (registra Pre, Post y Stop, no Notification): el permiso lo manda el plugin.
H=$(nuevo_home)
cat > "$H/.claude/settings.json" <<'JSON'
{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"/x/.config/one-brain/en-vivo/hook.sh"}]}],"Stop":[{"hooks":[{"type":"command","command":"/x/.config/one-brain/en-vivo/hook.sh"}]}]}}
JSON
EVENTO='{"hook_event_name":"Notification","notification_type":"permission_prompt","session_id":"s1","message":"x"}'
correr "$H" ONEBRAIN_AGENTE_TOKEN=ob_ag_prueba ONEBRAIN_TAREA="$TAREA" ONEBRAIN_URL=http://127.0.0.1:4111
if grep -q '"hook_event_name": "Notification"' "$H/curl-cuerpo.log" 2>/dev/null; then ok "con la app: el permiso lo manda el plugin"
else bad "con la app: el permiso lo manda el plugin" "$(cat "$H/curl-args.log" 2>/dev/null)"; fi
rm -f "$H/curl-args.log" "$H/curl-cuerpo.log"
EVENTO='{"hook_event_name":"PreToolUse","tool_name":"Read","tool_use_id":"tu1","session_id":"s1"}'
correr "$H" ONEBRAIN_AGENTE_TOKEN=ob_ag_prueba ONEBRAIN_TAREA="$TAREA" ONEBRAIN_URL=http://127.0.0.1:4111
if [ ! -f "$H/curl-args.log" ]; then ok "con la app: el PreToolUse no se duplica"; else bad "con la app: el PreToolUse no se duplica" "$(cat "$H/curl-args.log")"; fi
rm -rf "$H"

# 6. El hook que corre es el mismo de la app, byte a byte (sólo cuando corre desde el repo fuente).
REPO=$(CDPATH= cd -- "$DIR/../.." && pwd)
if [ -f "$REPO/scripts/en-vivo/hook.sh" ]; then
  if cmp -s "$REPO/scripts/en-vivo/hook.sh" "$DIR/../core/en-vivo/hook.sh"; then ok "core/en-vivo/hook.sh es scripts/en-vivo/hook.sh"
  else bad "core/en-vivo/hook.sh es scripts/en-vivo/hook.sh" "corré npm run ob:generar"; fi
fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
