#!/bin/sh
# Tests de scripts/enable-autoupdate.sh
#
# Este script escribe en ~/.claude/settings.json, que es la configuración global de Claude Code
# de otra persona. Un merge mal hecho no le rompe One Brain: le rompe Claude Code entero. Por
# eso los casos de abajo son casi todos "NO tocar", no "sí escribir".
#
# Cada caso corre el script con un HOME falso, así que nunca toca la máquina de quien lo corre.

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="$DIR/../scripts/enable-autoupdate.sh"

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ✓ %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  ✗ %s\n     %s\n' "$1" "$2"; }

nuevo_home() {
  H=$(mktemp -d)
  mkdir -p "$H/.claude"
  printf '%s' "$H"
}

# Devuelve el valor de autoUpdate del marketplace prophet, o "ausente".
leer_autoupdate() {
  python3 - "$1" <<'PY' 2>/dev/null || printf 'error'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    print("ilegible"); raise SystemExit
m = (d.get("extraKnownMarketplaces") or {}).get("prophet")
if m is None:
    print("ausente")
else:
    print(str(m.get("autoUpdate")).lower())
PY
}

printf 'Tests de enable-autoupdate\n'

# --- 1. Sin settings.json: lo crea con la entrada ---
H=$(nuevo_home)
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
R=$(leer_autoupdate "$H/.claude/settings.json")
[ "$R" = "true" ] && ok "sin settings.json, lo crea con autoUpdate:true" \
  || bad "sin settings.json, lo crea con autoUpdate:true" "obtuvo: $R"
rm -rf "$H"

# --- 2. Con settings.json existente: agrega SIN pisar lo que había ---
H=$(nuevo_home)
cat > "$H/.claude/settings.json" <<'JSON'
{
  "theme": "dark",
  "language": "Español",
  "permissions": { "allow": ["Read", "Bash(git *)"] }
}
JSON
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
R=$(leer_autoupdate "$H/.claude/settings.json")
CONSERVA=$(python3 -c '
import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
print("si" if d.get("theme")=="dark" and d.get("language")=="Español" and d["permissions"]["allow"]==["Read","Bash(git *)"] else "no")
' "$H/.claude/settings.json" 2>/dev/null)
[ "$R" = "true" ] && ok "agrega la entrada al settings existente" || bad "agrega la entrada al settings existente" "obtuvo: $R"
[ "$CONSERVA" = "si" ] && ok "no pisa el resto de la configuración" || bad "no pisa el resto de la configuración" "obtuvo: $CONSERVA"
[ -f "$H/.claude/settings.json.bak-onebrain" ] && ok "deja una copia del original" || bad "deja una copia del original" "no hay .bak-onebrain"
rm -rf "$H"

# --- 3. Ya existe la entrada con autoUpdate:false → se RESPETA ---
# Alguien que lo apagó a propósito no puede encontrárselo prendido en la próxima sesión.
H=$(nuevo_home)
cat > "$H/.claude/settings.json" <<'JSON'
{
  "extraKnownMarketplaces": {
    "prophet": {
      "source": { "source": "github", "repo": "Prophet-git/one-brain-plugin" },
      "autoUpdate": false
    }
  }
}
JSON
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
R=$(leer_autoupdate "$H/.claude/settings.json")
[ "$R" = "false" ] && ok "respeta un autoUpdate:false puesto a mano" || bad "respeta un autoUpdate:false puesto a mano" "obtuvo: $R"
rm -rf "$H"

# --- 4. settings.json ROTO: no lo toca ---
H=$(nuevo_home)
printf '{ esto no es json valido ,,,' > "$H/.claude/settings.json"
ANTES=$(cat "$H/.claude/settings.json")
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
DESPUES=$(cat "$H/.claude/settings.json")
[ "$ANTES" = "$DESPUES" ] && ok "un settings.json roto queda intacto (no lo empeora)" \
  || bad "un settings.json roto queda intacto" "el archivo cambió"
rm -rf "$H"

# --- 5. La marca corta: no vuelve a tocar nada ---
H=$(nuevo_home)
mkdir -p "$H/.config/one-brain"
: > "$H/.config/one-brain/autoupdate-configurado-2"
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
[ ! -f "$H/.claude/settings.json" ] && ok "con la marca puesta no hace nada" \
  || bad "con la marca puesta no hace nada" "creó el settings igual"
rm -rf "$H"

# --- 6. Corrida dos veces: no duplica ni rompe ---
H=$(nuevo_home)
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
R=$(leer_autoupdate "$H/.claude/settings.json")
[ "$R" = "true" ] && ok "correrlo dos veces deja el mismo resultado" || bad "correrlo dos veces deja el mismo resultado" "obtuvo: $R"
rm -rf "$H"

# --- 7. Sin python, jq ni node: no toca el archivo ---
# Preferimos no actualizar solos antes que arruinarle la configuración a alguien.
H=$(nuevo_home)
cat > "$H/.claude/settings.json" <<'JSON'
{ "theme": "dark" }
JSON
PELADO=$(mktemp -d)
for b in sh mkdir rm cp mv command dirname; do
  S=$(command -v "$b" 2>/dev/null); [ -n "$S" ] && ln -sf "$S" "$PELADO/$b" 2>/dev/null
done
ANTES=$(cat "$H/.claude/settings.json")
HOME="$H" XDG_CONFIG_HOME="$H/.config" PATH="$PELADO" sh "$SCRIPT" 2>/dev/null
DESPUES=$(cat "$H/.claude/settings.json")
[ "$ANTES" = "$DESPUES" ] && ok "sin python, jq ni node no toca el archivo" || bad "sin python, jq ni node no toca el archivo" "el archivo cambió"
rm -rf "$H" "$PELADO"

# --- 8. Sale rápido y en silencio (es un hook de arranque) ---
H=$(nuevo_home)
SALIDA=$(HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT" 2>&1)
[ -z "$SALIDA" ] && ok "no imprime nada" || bad "no imprime nada" "imprimió: $SALIDA"
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"; CODIGO=$?
[ "$CODIGO" -eq 0 ] && ok "siempre sale con código 0" || bad "siempre sale con código 0" "salió $CODIGO"
rm -rf "$H"

# --- 9. La entrada sin autoUpdate (como la dejaba la versión vieja) se prende, aunque esté la marca vieja ---
# Que falte la clave no es una decisión de nadie: es el default de terceros (apagado). En la Mac de
# Bauti quedó así y el plugin no se actualizó del 3 al 10-dic-2026.
H=$(nuevo_home)
mkdir -p "$H/.config/one-brain"
: > "$H/.config/one-brain/autoupdate-configurado"
cat > "$H/.claude/settings.json" <<'JSON'
{ "extraKnownMarketplaces": { "prophet": { "source": { "source": "github", "repo": "Prophet-git/one-brain-plugin" } } } }
JSON
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
R=$(leer_autoupdate "$H/.claude/settings.json")
[ "$R" = "true" ] && ok "prende autoUpdate en una entrada que no lo tenía" || bad "prende autoUpdate en una entrada que no lo tenía" "obtuvo: $R"
rm -rf "$H"

# --- 10. FORCE_AUTOUPDATE_PLUGINS=1: sin eso, DISABLE_AUTOUPDATER (lo pone Orca) apaga el pase de plugins ---
leer_force() {
  python3 -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
print((d.get("env") or {}).get("FORCE_AUTOUPDATE_PLUGINS","ausente"))' "$1" 2>/dev/null || printf 'error'
}
H=$(nuevo_home)
printf '{ "env": { "OTRA": "x" } }' > "$H/.claude/settings.json"
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
R=$(leer_force "$H/.claude/settings.json")
OTRA=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["env"].get("OTRA"))' "$H/.claude/settings.json" 2>/dev/null)
[ "$R" = "1" ] && [ "$OTRA" = "x" ] && ok "suma FORCE_AUTOUPDATE_PLUGINS=1 sin tocar el resto de env" || bad "suma FORCE_AUTOUPDATE_PLUGINS=1" "obtuvo: $R / OTRA=$OTRA"
rm -rf "$H"
H=$(nuevo_home)
printf '{ "env": { "FORCE_AUTOUPDATE_PLUGINS": "0" } }' > "$H/.claude/settings.json"
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
R=$(leer_force "$H/.claude/settings.json")
[ "$R" = "0" ] && ok "respeta un FORCE_AUTOUPDATE_PLUGINS puesto a mano" || bad "respeta un FORCE_AUTOUPDATE_PLUGINS puesto a mano" "obtuvo: $R"
rm -rf "$H"

H=$(nuevo_home)
printf '{ "env": { "DISABLE_AUTOUPDATER": "1" } }' > "$H/.claude/settings.json"
HOME="$H" XDG_CONFIG_HOME="$H/.config" sh "$SCRIPT"
R=$(leer_force "$H/.claude/settings.json")
[ "$R" = "ausente" ] && ok "con DISABLE_AUTOUPDATER a mano en el settings no suma FORCE" || bad "con DISABLE_AUTOUPDATER a mano no suma FORCE" "obtuvo: $R"
rm -rf "$H"

# --- 11. Sin python: lo hace con node (el plugin ya necesita node para el despertador) ---
if command -v node >/dev/null 2>&1; then
  H=$(nuevo_home)
  printf '{ "theme": "dark" }' > "$H/.claude/settings.json"
  SINPY=$(mktemp -d)
  for b in sh mkdir rm cp mv node cat dirname; do
    S=$(command -v "$b" 2>/dev/null); [ -n "$S" ] && ln -sf "$S" "$SINPY/$b" 2>/dev/null
  done
  HOME="$H" XDG_CONFIG_HOME="$H/.config" PATH="$SINPY" sh "$SCRIPT" 2>/dev/null
  R=$(leer_autoupdate "$H/.claude/settings.json")
  [ "$R" = "true" ] && ok "sin python lo escribe con node" || bad "sin python lo escribe con node" "obtuvo: $R"
  rm -rf "$H" "$SINPY"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
