#!/bin/sh
# Deja el marketplace de One Brain con auto-update prendido, UNA sola vez.
#
# POR QUÉ EXISTE. Claude Code actualiza los marketplaces solo, en background, después de que
# arranca la sesión. Pero esa función viene PRENDIDA sólo para los marketplaces oficiales de
# Anthropic: "Third-party and local development marketplaces have auto-update disabled by
# default". El nuestro es de terceros, así que a todo el mundo le llegó apagado, y cada arreglo
# del plugin dependía de que alguien avisara por WhatsApp y de que el otro se acordara de correr
# el update. Una instalación vieja falla de maneras que ya están resueltas.
#
# QUÉ HACE. Escribe en el settings del USUARIO (~/.claude/settings.json) la entrada del
# marketplace con "autoUpdate": true. Eso también lo deja registrado, así que de paso arregla
# el caso de quien perdió el marketplace pero conserva el plugin.
#
# TRES CUIDADOS, porque este archivo es la configuración global de Claude Code de otra persona:
#
#   1. UNA SOLA VEZ. Deja una marca y no vuelve a mirar. Si alguien APAGA el auto-update a
#      propósito, no se lo volvemos a prender en la próxima sesión: sería pelearle a una
#      decisión suya.
#   2. NO PISA. Un valor puesto a mano se respeta: autoUpdate:false, o FORCE_AUTOUPDATE_PLUGINS en
#      otro valor. Una entrada SIN autoUpdate sí se prende: que falte la clave no es una decisión de
#      nadie, es el default de terceros (apagado). Así quedó en la Mac de Bauti y el plugin no se
#      actualizó del 3 al 10-dic-2026 (tarea 402be60d).
#   3. NO ROMPE. El archivo se reescribe sólo si el resultado es JSON válido, y siempre queda
#      una copia del original al lado. Sin python ni jq no se toca nada: preferimos no
#      actualizar solos antes que arruinarle la configuración a un cliente.
#
# FORCE_AUTOUPDATE_PLUGINS=1 en el env del settings: sin eso, DISABLE_AUTOUPDATER (lo pone Orca) o
# CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC apagan el pase de plugins entero, aunque el marketplace
# tenga autoUpdate (code.claude.com/docs/en/plugins/loading.md).
#
# Silencioso siempre: es un hook de arranque, no puede hablar ni fallar ruidosamente.

MARCA_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/one-brain"
# -2: la marca vieja (autoupdate-configurado) la dejó la versión que no prendía una entrada sin
# autoUpdate ni sumaba FORCE_AUTOUPDATE_PLUGINS. Con otro nombre, esas máquinas lo corren una vez más.
MARCA="$MARCA_DIR/autoupdate-configurado-2"

# El caso común es este: ya se hizo. Salir antes de tocar disco.
[ -f "$MARCA" ] && exit 0

SETTINGS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
REPO="Prophet-git/one-brain-plugin"
NOMBRE="prophet"

mkdir -p "$MARCA_DIR" 2>/dev/null || exit 0

# Intérprete: python primero (más probable que jq en Windows/Git Bash).
PY=""
for c in python3 python py; do
  command -v "$c" >/dev/null 2>&1 && { PY="$c"; break; }
done

# Sin python, node: el plugin ya lo necesita para el despertador.
NODE=""
[ -z "$PY" ] && command -v node >/dev/null 2>&1 && NODE=node

if [ -z "$PY" ] && [ -z "$NODE" ]; then
  # Sin herramienta para editar JSON de forma segura no se toca el archivo. Se deja la marca
  # igual: si no hay python hoy, tampoco lo va a haber en la próxima sesión, y reintentarlo en
  # cada arranque es costo fijo a cambio de nada.
  : > "$MARCA" 2>/dev/null
  exit 0
fi

mkdir -p "$(dirname "$SETTINGS")" 2>/dev/null || exit 0
TMP="$SETTINGS.onebrain-tmp.$$"

if [ -n "$PY" ]; then
OB_SETTINGS="$SETTINGS" OB_TMP="$TMP" OB_REPO="$REPO" OB_NOMBRE="$NOMBRE" "$PY" - <<'PYEOF' 2>/dev/null
import json, os, sys

ruta = os.environ["OB_SETTINGS"]
tmp = os.environ["OB_TMP"]
repo = os.environ["OB_REPO"]
nombre = os.environ["OB_NOMBRE"]

datos = {}
if os.path.exists(ruta):
    try:
        with open(ruta, "r", encoding="utf-8") as f:
            datos = json.load(f)
    except Exception:
        # Un settings.json que ya estaba roto no es nuestro problema para arreglar, pero sí es
        # nuestro problema no empeorarlo: si no se puede leer, no se escribe.
        sys.exit(1)

if not isinstance(datos, dict):
    sys.exit(1)

marketplaces = datos.get("extraKnownMarketplaces")
if not isinstance(marketplaces, dict):
    marketplaces = {}

entrada = marketplaces.get(nombre)
if not isinstance(entrada, dict):
    entrada = {}
env = datos.get("env")
if not isinstance(env, dict):
    env = {}
# Lo puesto a mano se respeta (autoUpdate false, FORCE_AUTOUPDATE_PLUGINS en otro valor).
if "autoUpdate" in entrada and ("FORCE_AUTOUPDATE_PLUGINS" in env or any(k in env for k in ("DISABLE_AUTOUPDATER", "DISABLE_UPDATES", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"))):
    sys.exit(2)

entrada.setdefault("source", {"source": "github", "repo": repo})
entrada.setdefault("autoUpdate", True)
marketplaces[nombre] = entrada
datos["extraKnownMarketplaces"] = marketplaces
# Apagado a propósito en el settings: FORCE prendería las de todos sus plugins. No se suma.
if not any(k in env for k in ("DISABLE_AUTOUPDATER", "DISABLE_UPDATES", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC")):
    env.setdefault("FORCE_AUTOUPDATE_PLUGINS", "1")
datos["env"] = env

texto = json.dumps(datos, indent=2, ensure_ascii=False) + "\n"
# Releer lo que se va a escribir antes de tocar el original.
json.loads(texto)

with open(tmp, "w", encoding="utf-8") as f:
    f.write(texto)
sys.exit(0)
PYEOF
CODIGO=$?
else
# La misma lógica en node, con los mismos códigos de salida.
OB_SETTINGS="$SETTINGS" OB_TMP="$TMP" OB_REPO="$REPO" OB_NOMBRE="$NOMBRE" "$NODE" -e '
const fs = require("fs");
const { OB_SETTINGS: ruta, OB_TMP: tmp, OB_REPO: repo, OB_NOMBRE: nombre } = process.env;
let datos = {};
if (fs.existsSync(ruta)) {
  try { datos = JSON.parse(fs.readFileSync(ruta, "utf8").replace(/^\uFEFF/, "")); } catch { process.exit(1); }
}
if (!datos || typeof datos !== "object" || Array.isArray(datos)) process.exit(1);
const m = datos.extraKnownMarketplaces && typeof datos.extraKnownMarketplaces === "object" ? datos.extraKnownMarketplaces : {};
const e = m[nombre] && typeof m[nombre] === "object" ? m[nombre] : {};
const env = datos.env && typeof datos.env === "object" ? datos.env : {};
const apagado = ["DISABLE_AUTOUPDATER", "DISABLE_UPDATES", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"].some((k) => k in env);
if ("autoUpdate" in e && ("FORCE_AUTOUPDATE_PLUGINS" in env || apagado)) process.exit(2);
m[nombre] = { source: { source: "github", repo }, autoUpdate: true, ...e };
datos.extraKnownMarketplaces = m;
datos.env = apagado ? env : { FORCE_AUTOUPDATE_PLUGINS: "1", ...env };
const texto = JSON.stringify(datos, null, 2) + "\n";
JSON.parse(texto);
fs.writeFileSync(tmp, texto);
' 2>/dev/null
CODIGO=$?
fi

if [ "$CODIGO" -eq 0 ] && [ -s "$TMP" ]; then
  # Copia del original al lado, y recién ahí se reemplaza.
  # La copia es la de antes de la primera vez: una corrida más no la pisa con la ya cambiada.
  [ -f "$SETTINGS" ] && [ ! -e "$SETTINGS.bak-onebrain" ] && cp "$SETTINGS" "$SETTINGS.bak-onebrain" 2>/dev/null
  # Con cat > y no mv: un settings.json que es un symlink (dotfiles) sigue siéndolo, y conserva sus permisos.
  if [ -f "$SETTINGS" ]; then cat "$TMP" > "$SETTINGS" 2>/dev/null; else mv "$TMP" "$SETTINGS" 2>/dev/null; fi
fi

rm -f "$TMP" 2>/dev/null
: > "$MARCA" 2>/dev/null
exit 0
