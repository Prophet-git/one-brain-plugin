#!/bin/sh
# SessionStart: la tarea de esta copia, en una línea (tareas omniscientes, 3-dic-2026: "que no se te
# pueda pasar nunca: tarea, pum, al One Brain").
#
# - Con .onebrain-tarea en la carpeta del proyecto o en la raíz del repo (sesión en una subcarpeta): le recuerda al agente cuál es su tarea, y deja el
#   archivo en info/exclude del repo para que nunca se commitee.
# - Sin tarea, en un repo de git: le dice que le ofrezca a la persona atar el trabajo a una de sus tareas
#   (skill tarea-siempre), y que una nueva se crea sólo si ella la pide.
# - Fuera de un repo: nada.
#
# Sin red, rápido. Nunca frena la sesión: sale 0 siempre. Lo que imprime va al contexto tal cual.
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ -r "$DIR/tarea-lib.sh" ] || exit 0
. "$DIR/tarea-lib.sh"
cat >/dev/null 2>&1

PROY="${CLAUDE_PROJECT_DIR:-$(pwd)}"
command -v git >/dev/null 2>&1 || exit 0
[ "$(git -C "$PROY" rev-parse --is-inside-work-tree 2>/dev/null)" = "true" ] || exit 0

if ob_buscar_tarea "$PROY"; then
  # En una copia (worktree) .git es un archivo: la ruta de exclude la da git, no se arma a mano.
  EXC=$(cd "$OB_TAREA_DIR" 2>/dev/null && git rev-parse --path-format=absolute --git-path info/exclude 2>/dev/null)
  if [ -n "$EXC" ] && ! grep -qxF '.onebrain-tarea' "$EXC" 2>/dev/null; then
    mkdir -p "$(dirname "$EXC")" 2>/dev/null
    # Si la última línea no termina en salto, se lo suma antes: si no, quedaría pegada a otra regla.
    [ -s "$EXC" ] && [ -n "$(tail -c 1 "$EXC" 2>/dev/null)" ] && printf '\n' >> "$EXC" 2>/dev/null
    printf '.onebrain-tarea\n' >> "$EXC" 2>/dev/null
  fi
  EQUIPO=""
  [ -n "$OB_TAREA_TEAM" ] && EQUIPO=", team $OB_TAREA_TEAM"
  printf 'One Brain: tu tarea en esta copia es %s%s (.onebrain-tarea). Pasala a en_curso con brain_tarea si todavía no lo está; el PR lleva la línea "Tarea One Brain: %s" y al terminar se mueve según la skill tarea-siempre.\n' "$OB_TAREA_ID" "$EQUIPO" "$OB_TAREA_ID"
else
  printf 'One Brain: esta copia no tiene tarea (.onebrain-tarea). Si el repo es de un proyecto del team, ofrecele atarlo a una de sus tareas antes de cambiar código (skill tarea-siempre). Una tarea nueva se crea sólo si la persona la pide.\n'
fi
exit 0
