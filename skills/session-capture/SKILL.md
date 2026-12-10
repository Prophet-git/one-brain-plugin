---
name: session-capture
description: Destilar el avance de la sesión y guardarlo en One Brain al cerrar. Se activa cuando el usuario señala que la sesión termina (dice "listo", "gracias", "terminamos", "eso es todo", se despide) o pide guardar el avance ("guardá esto", "metelo al cerebro"). También cuando un aviso de sesión anterior pide revisar trabajo sin guardar.
---

# Capturar la sesión en One Brain

Cerrás el loop de memoria. Lo que cerró durante la sesión ya se guardó en el momento, sin pedir permiso (regla de `use-onebrain`): no lo vuelvas a proponer. Al cerrar, lo que haya quedado sin guardar se propone **en una sola tanda** y se guarda con el OK del usuario.

## Cuándo actuás
- El usuario señala cierre ("listo", "gracias", "terminamos", se despide) y hubo trabajo real.
- El usuario pide guardar explícitamente ("guardá esto"): su pedido ya es el OK. Guardalo y avisá en una línea qué guardaste.
- Un aviso de `SessionStart` dice que la sesión anterior quedó con trabajo sin guardar: leé ese transcript (la ruta viene en el aviso) y aplicá lo mismo sobre él.

## Qué merece entrar al cerebro (el criterio)

Al cerebro entran **avances importantes, decisiones y avisos**. Nada más. Es memoria de
empresa, no un registro de actividad: cada entrada que no aporta le agrega ruido a la
próxima búsqueda de otra persona.

**Guardá** cuando pasó algo que otro (o vos en dos semanas) necesita saber para no repetir
trabajo ni decidir de nuevo:
- un frente que avanzó de verdad: se terminó, se deployó, se entregó, se rompió;
- una decisión y **su porqué** — sobre todo si reemplaza una anterior (`supersedes` va directo si la vieja es de la misma persona, y con su confirmación si es de otra);
- algo que se aprendió y no está escrito en ningún lado: una restricción del cliente, una
  limitación de una herramienta, por qué un camino no funcionó;
- un aviso que cambia lo que hay que hacer: un bloqueante, un pendiente que quedó abierto.

**No guardes** (por más que haya llevado tiempo):
- verificaciones y chequeos de estado ("confirmé que la versión es la X", "los tests pasan");
- exploración, lectura de código, respuestas a preguntas del usuario;
- lo que ya queda registrado en otro lado: el detalle de un commit, el diff, la config;
- pasos intermedios de algo que todavía no cerró — para eso está la skill `handoff`;
- reformulaciones de una entrada que ya existe.

### Además: los procedimientos (cómo se hace algo acá)

Hay un tipo de memoria con **su propio disparador**, distinto del criterio de arriba:
`procedimiento`. Guarda **cómo se OPERA el negocio** — pasos concretos, reproducibles, que le
sirven a otro:

> "Despausar la base de Acme: entrar con la cuenta de soporte, proyecto acme-prod, botón
> Restore, esperar ~2 min. Se pausa sola a los ~7 días sin uso."

> "Deploy del portal de Acme: `vercel --prod --scope acme --token=…`. Un git push NO deploya."

**Proponé uno cuando en la sesión algo COSTÓ y TERMINÓ FUNCIONANDO:** hubo más de un intento, o
hubo que averiguar algo que no estaba escrito, y el resultado se verificó. El intento que
primero falló es la señal de más valor que deja una sesión. **Si salió a la primera y era
obvio, no va.**

No entra acá: buenas prácticas de cómo trabajar con Claude (mezclan dos audiencias en la misma
búsqueda), lo que ya está escrito en el repo o en un README (la memoria apunta, no copia), ni
lo específico de una sesión que no se va a repetir.

Una idea por memoria, como siempre: "desplegar el portal de Acme" y "despausar su base" son dos
procedimientos, no uno.

**Antes de guardarlo, buscá con `brain_search`**: si ya hay un procedimiento para lo mismo, el
reemplazo va con `--supersedes <id-del-viejo>` en vez de una memoria nueva, una vez que la persona
confirma que el nuevo reemplaza al viejo. Dos runbooks del mismo trámite conviviendo es peor que
uno desactualizado, porque nadie sabe cuál seguir; invalidar el de otro sin que la persona lo vea
también: cuál queda lo decide ella.

Se guarda igual que el resto, con `--type procedimiento`:

`"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-save" --type procedimiento --title "Despausar la base de Acme" --content "1. …" --entities "Acme"`

Prueba rápida antes de proponer: **si dentro de dos semanas nadie la buscaría, no va.** Ante
la duda, no la guardes y decilo: es más barato perder una nota menor que ensuciar la memoria.

### Si no entra, son dos memorias (no una larga)

El contenido topea en 20.000 caracteres, y el tope existe por la búsqueda: cada memoria se
guarda con **un solo vector**, así que una nota larga que toca cinco temas produce un
embedding que queda en el promedio de todos y no representa bien a ninguno — deja de aparecer
justo cuando alguien la busca por uno de esos temas.

Por eso, si lo que ibas a guardar no entra:

- **Casi siempre son varias memorias distintas.** Una por frente, con su propio título. Se
  buscan mejor y se leen mejor.
- **Si es un documento largo de verdad** (un plan, un contrato, un informe), no va adentro del
  cerebro: vive donde le corresponde —el repositorio, el drive— y la memoria guarda el puntero
  más las decisiones que se tomaron. Un documento copiado al cerebro se desincroniza del
  original en días.
- **Recortar a lo bruto para que entre es la peor opción**: perdés justo el final, que suele
  ser dónde está lo que falta hacer.

En perspectiva: la mediana real es de unos 2.000 caracteres y sólo el 0,5% de las memorias
toca el techo. Si estás cerca del límite, casi seguro no destilaste lo suficiente.

Al cierre, siempre: **proponer la tanda antes de escribir** (paso 3) y guardar sólo con el OK
(si pidió guardar algo puntual, el pedido ya es el OK). Si el usuario descarta, no guardes ni
insistas.

## Qué hacés
0. **Chequeá el feature.** Corré en Bash: `"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-feature" auto-capture`. Si sale con exit 1
   (el usuario desactivó "Captura automática" al cerrar sesión), NO hagas nada: terminá en silencio.
1. Destilá los **avances y decisiones reales** de la sesión (o del transcript indicado). No trivialidades, no cada comando: lo que tenga señal.
2. Para cada uno, armá un entry siguiendo el patrón de `brain_save`:
   - `type`: avance | decision | conocimiento | evento | handoff | procedimiento (ver más arriba,
     tiene su propio disparador)
   - `title` (3-200), `content_md` (resumen autocontenido, 2-10 líneas)
   - `entities`: clientes/proyectos/personas/temas tocados
   - `level`: por defecto tu nivel; ofrecé cambiarlo si es sensible
   - Si nombra un proyecto con ficha: `cierra_tareas` con los ids de las tareas que cerró, o `sin_cambios_en_tareas: true` si no cerró ninguna (por Bash: `--cierra-tareas "id1,id2"` o `--sin-cambios-en-tareas`). Sin una de las dos el server lo rechaza y lista las tareas abiertas con su id: reenviá con lo que corresponda
   - `supersedes`: si reemplaza o CORRIGE una memoria anterior (de cualquier tipo, no sólo decisiones), su id. Si la vieja es de la misma persona va directo y gana la más nueva; si es de otra persona, va cuando ella confirma el reemplazo
3. **Proponé** el/los resúmenes al usuario ANTES de escribir: "voy a guardar esto: […] · ¿ok / editás / descartás?".
4. Con el OK → guardá cada entry corriendo en Bash el comando **`"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-save"`** (canal Bash,
   funciona aunque la tool MCP esté deferred/no cargada todavía en la sesión):
   `"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-save" --type <type> --title "<title>" --content "<content_md>" --entities "a,b"`
   - Si imprime un `entry_id` → guardó OK. Reportalo.
   - Si dice **"el server rechazó la memoria"** (un 4xx: título vacío o demasiado largo, contenido
     que no pasa la validación) → **NO quedó encolado** y así no va a entrar nunca. Corregí lo que
     el error señala y reintentá EN EL MOMENTO. No le digas al usuario que quedó pendiente: no lo
     está. Reintentar sin cambiar nada es perder el tiempo, y encolarlo era condenarlo a fallar en
     cada arranque mientras el usuario creía que estaba a salvo.
   - Si dice **"encolo para reintento"** (server caído, sin red, rate limit) → quedó **encolado**
     para el próximo arranque. Avisá al usuario que quedó pendiente, no perdido — no es una falla
     que tengas que resolver vos ahora.
   - Si la decisión que estás guardando **reemplaza a una anterior** y la persona lo confirmó (o
     la anterior es tuya de esta misma sesión), agregá
     `--supersedes <uuid-de-la-vieja>` (el id lo sacás con `brain_search`; sirve para cualquier tipo de memoria, no sólo decisiones — usalo también cuando lo guardado antes resultó estar equivocado): la vieja queda
     invalidada, no borrada. Sin esto el cerebro acumula decisiones contradictorias sin ninguna
     señal de cuál vale. Si el bin avisa que no encontró esa decisión, el id estaba mal: la
     memoria nueva se guardó igual, pero la vieja sigue vigente — buscá el id bueno y decilo.
5. Si el usuario descarta, no guardes. Si hubo varios frentes, varios entries. Si no hubo nada guardable, decilo y no inventes.
6. **Si estabas actuando sobre un rescate** (el aviso de `SessionStart` que menciona un transcript de una sesión anterior sin guardar): el aviso solo trae la RUTA del transcript, no el session-id explícito — sacalo del nombre de archivo del transcript SIN la extensión `.jsonl` (ej: si la ruta es `.../abc-123-def.jsonl`, el session-id es `abc-123-def`). Una vez que el guardado quedó CONFIRMADO (entry_id devuelto), corré en Bash `"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-resolve-pending" <session-id>` para borrar esa marca. Si el guardado FALLÓ o quedó encolado, **NO** la borres: tiene que seguir avisando hasta que se guarde de verdad. El aviso insiste hasta 3 arranques y después descarta la marca solo (la última vez lo dice explícitamente): si ves esa advertencia, es la última oportunidad de rescatar ese transcript — decíselo al usuario antes de seguir con otra cosa.

## Reglas
- Nunca guardes datos personales sensibles ni secrets.
- Si `brain_save` falla (server pausado, red), avisá al usuario y NO des el avance por perdido: quedará pendiente para el próximo cierre.
