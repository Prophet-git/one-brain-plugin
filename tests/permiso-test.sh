#!/bin/sh
# Tests de scripts/permiso.sh y core/en-vivo/permiso.sh: aprobar permisos desde el celular (#14 de la
# vuelta 7). La tabla de salidas del hook es el contrato con Claude Code:
#   aprobado → allow; denegado o vencido → deny; cualquier otra cosa → NADA (nunca allow).
# Cada caso corre con un HOME falso y un curl falso que contesta según el método y la ruta, y anota
# con qué lo llamaron: nada sale a la red.

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="$DIR/../scripts/permiso.sh"
HOOKS="$DIR/../hooks/hooks.json"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ✓ %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  ✗ %s\n     %s\n' "$1" "$2"; }

PEDIDO='{"hook_event_name":"PermissionRequest","tool_name":"Bash","session_id":"s1","cwd":"/Users/bauti/Code/one-brain","tool_input":{"command":"git push origin main","description":"SECRETO-DESC"}}'
ID="0709a2a3-1b2c-4d5e-8f90-123456789abc"

# nuevo_home <respuesta POST: "codigo cuerpo"> <estados GET separados por coma, el último se repite>
nuevo_home() {
  H=$(mktemp -d)
  mkdir -p "$H/.claude" "$H/falsos"
  printf '%s' "$1" > "$H/post"
  printf '%s' "$2" > "$H/estados"
  cat > "$H/falsos/curl" <<'CURL'
#!/bin/sh
printf '%s\n' "$*" >> "$HOME/curl-args.log"
cuerpo=$(cat)
[ -n "$cuerpo" ] && printf '%s\n' "$cuerpo" >> "$HOME/curl-cuerpo.log"
case "$*" in
  *"-X POST"*) set -- $(cat "$HOME/post"); codigo=$1; shift; printf '%s\n%s' "$*" "$codigo" ;;
  *"-X GET"*"/api/agente/permisos -H"*|*"-X GET"*"/api/agente/permisos?team"*)
    printf '%s\n200' "$(cat "$HOME/activo" 2>/dev/null || printf '{"activo":true}')" ;;
  *"-X GET"*)
    estados=$(cat "$HOME/estados"); primero=${estados%%,*}; resto=${estados#*,}
    [ "$resto" != "$estados" ] && printf '%s' "$resto" > "$HOME/estados"
    case "$primero" in
      caido) printf '\n0'; exit 7 ;;
      500) printf '{"error":"x"}\n500' ;;
      *) printf '{"estado":"%s"}\n200' "$primero" ;;
    esac ;;
esac
exit 0
CURL
  chmod 755 "$H/falsos/curl"
  printf '%s' "$H"
}
correr() {
  h=$1; ev=$2; shift 2
  printf '%s' "$ev" | env -i HOME="$h" PATH="$h/falsos:/usr/bin:/bin" ONEBRAIN_PERMISO_PAUSA=0.01 ONEBRAIN_PERMISO_ESPERA=0.3 "$@" sh "$SCRIPT"
}
CREADO="201 {\"id\":\"$ID\",\"secreto\":\"sec-1\",\"vence_at\":\"x\"}"
AG="ONEBRAIN_AGENTE_TOKEN=ob_ag_prueba"
URL="ONEBRAIN_URL=http://127.0.0.1:4111"

echo "permiso.sh"

H=$(nuevo_home "$CREADO" "espera,espera,aprobado")
out=$(correr "$H" "$PEDIDO" $AG $URL)
if [ "$out" = '{"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}}' ]; then ok "aprobado → allow, sin updatedInput ni updatedPermissions"
else bad "aprobado → allow" "$out"; fi
if grep -q '"comando": "git push origin main"' "$H/curl-cuerpo.log" && grep -q '"carpeta": "/Users/bauti/Code/one-brain"' "$H/curl-cuerpo.log" && ! grep -q 'SECRETO-DESC' "$H/curl-cuerpo.log"; then ok "sale el comando y la carpeta, nunca el resto del tool_input"
else bad "sale el comando, nunca el resto del tool_input" "$(cat "$H/curl-cuerpo.log")"; fi
if grep -q "x-permiso-secreto: sec-1" "$H/curl-args.log" && grep -q "/api/agente/permisos/$ID?sesion=s1" "$H/curl-args.log"; then ok "lee la decisión con el secreto y la sesión de ese pedido"
else bad "lee la decisión con el secreto y la sesión" "$(cat "$H/curl-args.log")"; fi
rm -rf "$H"

H=$(nuevo_home "$CREADO" "denegado")
out=$(correr "$H" "$PEDIDO" $AG $URL)
case "$out" in *'"behavior": "deny"'*'Su due'*) ok "denegado → deny con el motivo" ;; *) bad "denegado → deny" "$out" ;; esac
rm -rf "$H"

H=$(nuevo_home "$CREADO" "espera,vencido")
out=$(correr "$H" "$PEDIDO" $AG $URL)
case "$out" in *'"behavior": "deny"'*'a tiempo'*) ok "vencido sin respuesta → deny" ;; *) bad "vencido → deny" "$out" ;; esac
rm -rf "$H"

# Todo lo que no es una decisión del servidor: nada (Claude Code sigue como siempre). Nunca allow.
nada() {
  nombre=$1; shift
  out=$("$@")
  if [ -z "$out" ]; then ok "$nombre → nada"; else bad "$nombre → nada" "$out"; fi
}
H=$(nuevo_home "$CREADO" "espera"); nada "nadie contesta y el hook deja de esperar" correr "$H" "$PEDIDO" $AG $URL; rm -rf "$H"
H=$(nuevo_home "$CREADO" "caido"); nada "servidor caído al leer" correr "$H" "$PEDIDO" $AG $URL; rm -rf "$H"
H=$(nuevo_home "$CREADO" "500"); nada "500 al leer" correr "$H" "$PEDIDO" $AG $URL; rm -rf "$H"
H=$(nuevo_home "$CREADO" "aprobadísimo"); nada "un estado raro" correr "$H" "$PEDIDO" $AG $URL; rm -rf "$H"
H=$(nuevo_home '409 {"codigo":"apagado"}' "aprobado"); nada "409 apagado al pedir (aunque después diga aprobado)" correr "$H" "$PEDIDO" $AG $URL; rm -rf "$H"
H=$(nuevo_home '429 {"codigo":"cupo"}' "aprobado"); nada "429 cupo" correr "$H" "$PEDIDO" $AG $URL; rm -rf "$H"
H=$(nuevo_home '201 {"id":"x"}' "aprobado"); nada "201 sin secreto" correr "$H" "$PEDIDO" $AG $URL; rm -rf "$H"
H=$(nuevo_home '201 no-es-json' "aprobado"); nada "JSON raro al pedir" correr "$H" "$PEDIDO" $AG $URL; rm -rf "$H"
H=$(nuevo_home "$CREADO" "aprobado"); nada "sin llave de agente" correr "$H" "$PEDIDO" $URL
[ -f "$H/curl-args.log" ] && bad "sin llave no llama a la red" "$(cat "$H/curl-args.log")" || ok "sin llave no llama a la red"; rm -rf "$H"
H=$(nuevo_home "$CREADO" "aprobado"); nada "otra tool (Edit)" correr "$H" '{"hook_event_name":"PermissionRequest","tool_name":"Edit","session_id":"s1","tool_input":{"file_path":"/x"}}' $AG $URL; rm -rf "$H"
H=$(nuevo_home "$CREADO" "aprobado"); nada "otro evento" correr "$H" '{"hook_event_name":"PreToolUse","tool_name":"Bash","session_id":"s1","tool_input":{"command":"ls"}}' $AG $URL; rm -rf "$H"
H=$(nuevo_home "$CREADO" "aprobado"); nada "stdin que no es JSON" correr "$H" 'no-json' $AG $URL; rm -rf "$H"

# Lo que no debe salir de la Mac: apagado, sólo la pregunta (sin el comando); compuesto, con forma
# de llave o sin carpeta, ni siquiera eso.
H=$(nuevo_home "$CREADO" "aprobado"); printf '{"activo":false}' > "$H/activo"
nada "apagado para este agente" correr "$H" "$PEDIDO" $AG $URL
if ! grep -q "git push" "$H/curl-args.log" "$H/curl-cuerpo.log" 2>/dev/null && ! grep -q -- "-X POST" "$H/curl-args.log"; then ok "apagado: el comando no sale de la Mac"
else bad "apagado: el comando no sale de la Mac" "$(cat "$H/curl-args.log" "$H/curl-cuerpo.log" 2>/dev/null)"; fi
rm -rf "$H"
TUBO='|'
for cmd in "git push; ls" "ls $TUBO wc" 'echo $HOME' 'curl -H token:ob_ag_abcdefghijklmnop x' 'git commit -m \"sin cerrar'; do
  H=$(nuevo_home "$CREADO" "aprobado")
  ev=$(printf '{"hook_event_name":"PermissionRequest","tool_name":"Bash","session_id":"s1","cwd":"/x","tool_input":{"command":"%s"}}' "$cmd")
  nada "no simple ($cmd)" correr "$H" "$ev" $AG $URL
  if [ -f "$H/curl-args.log" ]; then bad "no simple ($cmd): no llama a la red" "$(cat "$H/curl-args.log")"; else ok "no simple ($cmd): no llama a la red"; fi
  rm -rf "$H"
done
H=$(nuevo_home "$CREADO" "aprobado")
nada "sin cwd" correr "$H" '{"hook_event_name":"PermissionRequest","tool_name":"Bash","session_id":"s1","tool_input":{"command":"ls"}}' $AG $URL
rm -rf "$H"

# hooks.json: PermissionRequest con matcher Bash, sin async (tiene que devolver la decisión) y timeout 300.
if python3 - "$HOOKS" <<'PY'
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]["PermissionRequest"]
assert len(h) == 1 and h[0]["matcher"] == "Bash"
x = h[0]["hooks"][0]
assert x["command"] == "\"${CLAUDE_PLUGIN_ROOT}\"/scripts/permiso.sh" and x["timeout"] == 300 and not x.get("async") and "onFailure" not in x
PY
then ok "hooks.json registra PermissionRequest (Bash, 300 s, sin async ni onFailure)"; else bad "hooks.json registra PermissionRequest" "mirá $HOOKS"; fi

REPO=$(CDPATH= cd -- "$DIR/../.." && pwd)
if [ -f "$REPO/scripts/en-vivo/permiso.sh" ]; then
  if cmp -s "$REPO/scripts/en-vivo/permiso.sh" "$DIR/../core/en-vivo/permiso.sh"; then ok "core/en-vivo/permiso.sh es scripts/en-vivo/permiso.sh"
  else bad "core/en-vivo/permiso.sh es scripts/en-vivo/permiso.sh" "corré npm run ob:generar"; fi
fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
