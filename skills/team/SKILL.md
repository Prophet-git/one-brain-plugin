---
name: team
description: Ver en qué team de One Brain está esta carpeta, cambiarla de team o sumar la llave de otro team. Se dispara con "/one-brain:team", "¿en qué team estoy?", "este repo es del team El Profeta", "cambiá de team", "acá está la llave de otro team". También para apagar o prender que el team vea que la persona trabaja en este repo ("no muestres este repo", "que no me vean trabajar acá", "volvé a mostrarme"). Es el mismo comando que /one-brain:cerebro.
---

# Teams por carpeta

Es el mismo comando que `/one-brain:cerebro` (un team es lo que antes se llamaba cerebro). Seguí las instrucciones de la skill `cerebro` de este plugin con `$ARGUMENTS`: el ejecutable es `"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-team"` (o `"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-cerebro"`, que es el mismo) y el archivo de la raíz del repo es `.onebrain` con una línea `team: <nombre>`.

Listo cuando hiciste lo que pide esa skill para `$ARGUMENTS` (ver, usar o conectar).

## Que el team vea, o no, que trabaja en este repo

Parado en el repo, corré `"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-presencia"` con `apagar`, con `prender` o sin nada para ver cómo está, y mostrale la salida tal cual. Queda guardado en su computadora, sólo para ese repo, y apagado corta también el aviso de la tarea elegida. Lo apaga o lo prende la persona: nunca lo prendas sin que te lo pida. Listo cuando la salida dice "Listo".
