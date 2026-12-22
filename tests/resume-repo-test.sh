#!/bin/sh
# El arranque suma la ficha del proyecto que vive en el repo de la carpeta. Primero le pide a
# /api/resume la lista de repos del team (?repos=1), compara ACÁ, y sólo si el de la carpeta está en
# la lista lo manda (?repo=), escrito como lo tiene el servidor. Corre el hook contra el server mock y
# mira las rutas EXACTAS que le llegaron:
#   - repo del team (https, ssh, con usuario y token), o una subcarpeta → la lista y después ?repo=
#   - repo que no es del team      → sólo la lista
#   - sin git o sin remote         → /api/resume pelado, como siempre
# Los casos raros, el servidor viejo y Codex: tests/arranque-privado.test.ts.
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$DIR/.." && pwd)

TMP=$(mktemp -d)
MOCK=""
limpiar() {
  [ -n "$MOCK" ] && kill "$MOCK" 2>/dev/null
  rm -rf "${TMP:?}"
}
trap limpiar EXIT INT TERM

PATHS="$TMP/paths.log"
printf '{"/api/resume": {"resume": "Quedaste a mitad.", "repos": "github.com/otra/cosa github.com/prophet-git/one-brain"}}' > "$TMP/respuestas.json"
OB_MOCK_RESPUESTAS="$TMP/respuestas.json" OB_MOCK_PATHS="$PATHS" python3 "$DIR/mock-server.py" 0 > "$TMP/mock.out" 2>/dev/null & MOCK=$!

PUERTO=""
ESPERA=0
while [ "$ESPERA" -lt 200 ]; do
  if [ "$(wc -l < "$TMP/mock.out" 2>/dev/null || echo 0)" -ge 1 ]; then
    PUERTO=$(head -n 1 "$TMP/mock.out"); break
  fi
  kill -0 "$MOCK" 2>/dev/null || break
  sleep 0.05; ESPERA=$((ESPERA + 1))
done
[ -n "$PUERTO" ] || { echo "FAIL: el server mock no arrancó"; exit 1; }

FAKEHOME="$TMP/home"
mkdir -p "$FAKEHOME/.config/one-brain"
printf 'ob_test_0000000000000000' > "$FAKEHOME/.config/one-brain/token"

PASS=0; FAIL=0
assert_eq() { # <desc> <esperado> <actual>
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); printf 'FAIL: %s\n  esperado=%s\n  actual=  %s\n' "$1" "$2" "$3"; fi
}

# Corre el arranque con <cwd> en el input del hook y devuelve las rutas con las que llegó
# /api/resume al server, en orden y separadas por un espacio.
resume_de() {
  printf 'http://127.0.0.1:%s\n' "$PUERTO" > "$FAKEHOME/.config/one-brain/servidor"
  : > "$PATHS"
  printf '{"session_id":"test-repo","cwd":"%s"}' "$1" \
    | HOME="$FAKEHOME" ONE_BRAIN_URL="http://127.0.0.1:$PUERTO" OB_HOST_CONFIG_DIR="$FAKEHOME/.claude" \
      sh "$ROOT/scripts/session-start.sh" >/dev/null 2>&1
  # curl escribe el hex en minúscula (%2f) o en mayúscula según la versión: se compara en minúscula.
  grep '^/api/resume' "$PATHS" | tr 'A-Z' 'a-z' | tr '\n' ' ' | sed 's/ $//'
}
CON_REPO="/api/resume?repos=1 /api/resume?repo=github.com%2fprophet-git%2fone-brain"

REPO="$TMP/proyecto"
mkdir -p "$REPO/src/adentro"
git -C "$REPO" init -q
git -C "$REPO" remote add origin "https://github.com/Prophet-git/one-brain.git"
assert_eq "repo del team: la lista y después el repo" "$CON_REPO" "$(resume_de "$REPO")"
assert_eq "subcarpeta del repo: igual" "$CON_REPO" "$(resume_de "$REPO/src/adentro")"
git -C "$REPO" remote set-url origin "https://ana:ghp_secreto@github.com/Prophet-git/one-brain.git"
assert_eq "con usuario y token: sale sin ellos" "$CON_REPO" "$(resume_de "$REPO")"
git -C "$REPO" remote set-url origin "git@github.com:Prophet-git/one-brain.git"
assert_eq "por ssh: igual" "$CON_REPO" "$(resume_de "$REPO")"
git -C "$REPO" remote set-url origin "https://github.com/ana/diario.git"
assert_eq "repo personal: no se manda" "/api/resume?repos=1" "$(resume_de "$REPO")"

SINGIT="$TMP/suelta"
mkdir -p "$SINGIT"
assert_eq "carpeta sin git: /api/resume sin query" "/api/resume" "$(resume_de "$SINGIT")"

SINREMOTE="$TMP/sin-remote"
mkdir -p "$SINREMOTE"
git -C "$SINREMOTE" init -q
assert_eq "repo sin remote: /api/resume sin query" "/api/resume" "$(resume_de "$SINREMOTE")"

printf 'resume-repo: %s ok, %s fallas\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
