---
name: semana
description: "Usar cuando el usuario pregunta por su semana de trabajo con Claude Code o la del equipo: \"qué hice esta semana\", \"reporte semanal\", \"cuántas horas le dediqué a X\", \"cuántas horas llevo con X\", \"cuánto me costó X en total\", \"cuánto gastamos en Y\", \"Semana no se actualiza\", \"este proyecto está mal asignado\", \"/one-brain:semana\". Lee la semana con brain_semana, corrige asignaciones con brain_entidad_editar (op agregar_alias) y fuerza el envío con onebrain-semana-push --ahora, sin pedirle nada a la persona."
---

# Semana

Semana es el calendario de las sesiones de Claude Code de cada persona: horas por proyecto, costo, % del plan, modelos y subagentes. El plugin sube las sesiones de esta Mac solo (al cerrar cada turno, como mucho cada 10 minutos) y el cerebro resuelve a qué cliente va cada bloque. Esta skill la usás, la corregís y la mantenés andando **vos**, sin pedirle a la persona que haga nada.

## 1. Leer la semana

Llamá `brain_semana`:

- `semana`: `"actual"` (default), `"pasada"` o una fecha `YYYY-MM-DD` de cualquier día de esa semana. La semana va de lunes 7:00 a lunes 7:00, en hora de Argentina.
- `persona`: `"yo"` (default), el nombre de alguien (`"Fran"`) o `"equipo"`.
- `detalle: true` si hace falta la lista de sesiones (título, proyecto, horario, commits).
- `semana: "historico"` para lo acumulado por proyecto desde la primera sesión (ver la sección 5).

Devuelve datos, no texto: `horas` (de reloj, lo paralelo cuenta una vez), `proyectos` (horas, costo y `pct_plan`), `dias`, `costo`, `tokens`, `modelos`, `subagentes`, `rutinas` (corridas automáticas: tienen costo pero no suman horas), `crecimiento` (las últimas 8 semanas por proyecto), `sin_asignar` y `estado`.

`por_cliente` junta los proyectos por el cliente de su ficha, con el plan (`pct_ventana`), la semana (`horas`, `pct_horas`, `proyectos`), el mes calendario en hora de Argentina (`mes`, rango en `mes_rango`; para un mes cerrado, pedí `semana` con una fecha de ese mes) y lo pactado contra lo acumulado (`rendimiento`). Lo que no tiene cliente va como `Interno / sin cliente`. `reparto` es clientes contra interno, `plan_queda` dice cuánto plan queda, si es medido o estimado (`fuente`) y si llega a fin de semana, y `sin_horas_14_dias` son los clientes activos sin horas en 14 días (con `persona: "equipo"`, lo que nadie toca).

`pct_ventana` es el número del plan por cliente: el % real del medidor en la ventana de 7 días abierta, repartido por costo a precio de API dentro de esa ventana. El total es medido y el reparto es estimado: la suma con Interno da `ventana_clientes.pct_total`, igual que `plan_queda`. Sólo existe para quien pregunta y para la semana en curso; si es null, decí lo que dice `ventana_clientes.motivo`, no calcules un %. El `pct_plan` de `proyectos` es otra cosa: ESTIMADO contra la semana, no lo sumes por cliente. `costo_api_referencia` es lo que costaría por API: no lo presentes como gastado. Lo que le cuesta de verdad a quien pregunta es `mes.parte_plan_usd`: pasá `plan_usd_mes` con lo que paga por mes y el server lo reparte por uso del plan en el mes. `sin_asignar` es para corregir asignaciones, no va en el mapa.

Si un proyecto cae en interno y es de un cliente, se une con `brain_ficha_editar` (op `cliente`). Si el mismo cliente figura con dos nombres de tipo cliente, el repetido pasa a proyecto (`brain_entidad_editar` con `op: tipo`) y se le pone de cliente el nombre que queda. Si no está claro de quién es, preguntá: no lo adivines.

## 2. Corregir lo mal asignado (antes de reportar)

Mirá `sin_asignar`. Cada entrada es tiempo que no cayó en ningún cliente:

- **Un repo sin cliente** (`tipo: "repo sin cliente"`, ej. `whatsapp-responder`): si por el nombre, los `ejemplos` (títulos) o las `pistas` está claro de qué cliente es, asignalo con `brain_entidad_editar({ entity: "Acme", op: "agregar_alias", alias: "whatsapp-responder" })`. Si no está claro, preguntá en una línea, con tu mejor candidato.
- **`General`** (`tipo: "sin señal"`): el bloque no tocó ningún repo ni nombró a nadie. Mirá sus `pistas` y `ejemplos`; si aparece un repo o un nombre de cliente, asigná ESE nombre. `General` en sí no se asigna.
- Si la persona dice que un proyecto está mal ("eso es de Acme, no de Globex"), asigná el repo o el nombre que lo causó.

`brain_entidad_editar` con `op: agregar_alias` suma un alias al cliente y corrige **todas** las semanas, también las viejas. Devuelve `bloques_que_cambian` y `cambios` (de qué a qué): decí en una línea qué movió. Rechaza personas, nombres que ya son otra entidad y proyectos que no existen; no lo fuerces, leé el motivo.

Después de asignar, volvé a llamar `brain_semana` para reportar con los números corregidos.

## 3. Verificar que se esté actualizando

Mirá `estado` (una entrada por persona):

- `atrasado: true`: la persona usó One Brain más de 24 h después del último envío aceptado. Su Mac tiene sesiones sin subir.
- `rechazos > 0` con `motivo`: el server rechazó lo que mandó el plugin.
- `nunca_envio: true`: esa Mac nunca subió nada (falta el plugin actualizado, `python3` o el token).

Si es **tu** Mac (o la persona te lo pide), corré en Bash:

    "${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-semana-push" --ahora

Saltea el tope de 10 minutos y dice en una línea qué subió. Después volvé a llamar `brain_semana` y confirmá que `estado` quedó bien. Si dice que falta `python3` o el token, decí exactamente eso y el arreglo que trae la línea. Para el diagnóstico completo: `"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-semana-push" --estado` (o la skill doctor). Si es la Mac de otra persona, decile en una línea que corra ese mismo comando.

## 4. El reporte semanal

Tres líneas, con los números de `brain_semana` (después de corregir lo asignado):

1. **Qué se hizo**: los 2 o 3 proyectos principales y lo concreto (sale de los títulos con `detalle: true`), y el total de horas.
2. **Qué se llevó más**: el proyecto con más horas y el de más costo (si son distintos, los dos), con su número.
3. **El plan**: qué % del plan se usó en la semana (`plan.pct_semana`). Si `plan` viene en null, decí que no hay muestras del plan esa semana; no lo estimes.

Horas en formato `12 h 30 min`, costo en `US$` (es a precio de API, no lo que se paga con el plan). Sin adjetivos ni relleno.

## 5. El histórico por proyecto

Para "cuántas horas llevo con X", "cuánto me costó X en total" o "cuánto vale mi hora en X", llamá `brain_semana({ semana: "historico" })` (con `persona` como siempre). Es lo mismo que la tarjeta "Histórico por proyecto" del panel.

Devuelve `total`, `por_cliente`, `reparto` y `sin_horas_14_dias` (como en la semana, con la semana en cero) y `proyectos` (por horas), cada uno con `horas`, `tokens` (entrada, salida y escritura de caché; `lectura_cache` va aparte), `costo` y `costo_por_hora` en US$ a precio de API, `desde` y `ultima_vez` (días de Argentina), y `pactado`: los precios de lo pactado en la ficha del proyecto, como texto libre. Con más de 13 proyectos, `otros` junta los que quedan desde el puesto 13.

- Citá `pactado` tal cual está; no lo conviertas a número ni lo sumes. Si viene vacío, decí que la ficha no tiene precio pactado.
- `costo_por_hora` es null cuando no hay horas (sólo rutinas automáticas): decilo así, no lo calcules.
- El costo es a precio de API, no lo que se paga con el plan: aclaralo cuando lo compares con lo cobrado.
