#!/bin/sh
# Lo que comparten los hooks del plugin que trabajan con la tarea de la copia (en-vivo.sh,
# tarea-arranque.sh y tarea-stop.sh). Se carga con `.`; no imprime nada.

# Las GIT_* las puede poner el settings.json de un repo, y harían pasar a este repo por otro.
for _v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$_v"; done

# ob_tarea_de_copia <carpeta>: lee <carpeta>/.onebrain-tarea. Primera línea, el id de la tarea (un
# UUID); segunda, opcional, el slug del team si la tarea es de otro team del dueño. Deja OB_TAREA_ID y
# OB_TAREA_TEAM. Un archivo con otra cosa cuenta como que no hay tarea: su contenido no sale de acá.
ob_tarea_de_copia() {
  OB_TAREA_ID=; OB_TAREA_TEAM=
  [ -f "$1/.onebrain-tarea" ] || return 1
  # La elige la persona en su copia: una versionada vino con el repo y no es la tarea de nadie. Sin
  # mirar mayúsculas: en una Mac, .Onebrain-Tarea es el mismo archivo.
  # Sin XDG_CONFIG_HOME sólo acá: gh, que corre después, encuentra ahí la sesión de la persona.
  ! env -u XDG_CONFIG_HOME git -C "$1" ls-files --error-unmatch ':(icase).onebrain-tarea' >/dev/null 2>&1 || return 1
  _obt=$(head -n 1 "$1/.onebrain-tarea" | tr -d '[:space:]' | tr 'A-F' 'a-f')
  case "$_obt" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) return 1 ;;
  esac
  OB_TAREA_ID=$_obt
  _obt=$(sed -n 2p "$1/.onebrain-tarea" | tr -d '[:space:]')
  case "$_obt" in ''|*[!a-z0-9_-]*) _obt= ;; esac
  OB_TAREA_TEAM=$_obt
  return 0
}

# ob_buscar_tarea <carpeta>: como ob_tarea_de_copia, pero si la sesión arrancó en una subcarpeta del
# repo busca también en su raíz (git rev-parse --show-toplevel), con un tope de 8 niveles hacia arriba.
# Deja además OB_TAREA_DIR: la carpeta donde estaba el archivo.
ob_buscar_tarea() {
  OB_TAREA_DIR=
  if ob_tarea_de_copia "$1"; then OB_TAREA_DIR=$1; return 0; fi
  command -v git >/dev/null 2>&1 || return 1
  _obr=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 1
  [ -n "$_obr" ] || return 1
  _obd=$(CDPATH= cd -- "$1" 2>/dev/null && pwd -P) || return 1
  _obr=$(CDPATH= cd -- "$_obr" 2>/dev/null && pwd -P) || return 1
  [ "$_obd" != "$_obr" ] || return 1
  case "$_obd" in "$_obr"/*) ;; *) return 1 ;; esac
  _obs=${_obd#"$_obr"/}; _obn=0
  while [ -n "$_obs" ]; do
    _obn=$((_obn + 1)); [ "$_obn" -le 8 ] || return 1
    case "$_obs" in */*) _obs=${_obs#*/} ;; *) _obs= ;; esac
  done
  ob_tarea_de_copia "$_obr" || return 1
  OB_TAREA_DIR=$_obr
  return 0
}

# ob_llave_agente: deja la llave del agente en OB_LLAVE, sin exportarla ni imprimirla. Primero
# ONEBRAIN_AGENTE_TOKEN; si no está, ~/.config/one-brain/agente-claude-token (la del Claude del dueño,
# 3-dic-2026), sólo si el archivo es del usuario y nadie más lo lee (600).
ob_llave_agente() {
  OB_LLAVE=
  if [ -n "${ONEBRAIN_AGENTE_TOKEN:-}" ]; then OB_LLAVE=$ONEBRAIN_AGENTE_TOKEN; return 0; fi
  _obf="$HOME/.config/one-brain/agente-claude-token"
  [ -f "$_obf" ] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -I -c 'import os, sys; st = os.stat(sys.argv[1]); sys.exit(0 if st.st_uid == os.getuid() and not st.st_mode & 0o077 else 1)' "$_obf" || return 1
  OB_LLAVE=$(head -n 1 "$_obf" | tr -d '[:space:]')
  [ -n "$OB_LLAVE" ]
}

# ob_llave_persona: si no hay llave de agente, la de la persona (instalador de un comando, 9-dic-2026):
# ~/.config/one-brain/token, la misma que lee el MCP del plugin (headers.sh). Sólo si el archivo es
# del usuario y nadie más lo lee (600), como la del agente. Deja OB_LLAVE, sin exportarla ni imprimirla.
ob_llave_persona() {
  OB_LLAVE=
  _obf="$HOME/.config/one-brain/token"
  [ -f "$_obf" ] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -I -c 'import os, sys; st = os.stat(sys.argv[1]); sys.exit(0 if st.st_uid == os.getuid() and not st.st_mode & 0o077 else 1)' "$_obf" || return 1
  OB_LLAVE=$(head -n 1 "$_obf" | tr -d '[:space:]')
  case "$OB_LLAVE" in ob_*) ;; *) OB_LLAVE=; return 1 ;; esac
  case "$OB_LLAVE" in *[!A-Za-z0-9_-]*) OB_LLAVE=; return 1 ;; esac
}

# La regla de a dónde va una llave vive en core/scripts/state-dir.sh (DIR la pone quien carga esto).
[ -r "${DIR:-.}/../core/scripts/state-dir.sh" ] && . "${DIR:-.}/../core/scripts/state-dir.sh"

# ob_url_de_llave: a dónde va la llave que se va a usar, o nada (y sale con 1). Una leída de un archivo va
# sólo al servidor guardado con ella (~/.config/one-brain/servidor) o a producción, diga lo que diga
# ONEBRAIN_URL. Con la llave en la variable, ONEBRAIN_URL u ONE_BRAIN_URL valen si son ese servidor,
# producción o localhost.
ob_url_de_llave() {
  if [ -n "${ONEBRAIN_AGENTE_TOKEN:-}" ]; then ob_destino_de_llave - "${ONEBRAIN_URL:-${ONE_BRAIN_URL:-}}" 2>/dev/null
  else ob_servidor_guardado "$HOME/.config/one-brain/token" 2>/dev/null; fi
}
