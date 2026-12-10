---
name: tarea-siempre
description: "Use when vas a cambiar código, abrir una rama o arrancar un encargo y la copia no tiene .onebrain-tarea (el arranque avisa «esta copia no tiene tarea»), o cuando terminás ese trabajo: abriste un PR o lo dejaste hecho con prueba. Todo trabajo de un agente tiene su tarea en One Brain y la tarea dice la verdad sola."
---

# Tarea siempre

Todo trabajo tiene su tarea, y la tarea muestra en qué está sin que nadie la mueva a mano.

## 1. Encontrar la tarea

- Si el encargo o el aviso trae un id («Tarea: …», «Tarea One Brain: …»), es ésa.
- Si no, buscala: `brain_tareas vista=mias texto='<dos palabras del pedido>'`, o `vista=bandeja`.

Listo cuando tenés un id.

## 2. Si no existe

Una tarea se crea sólo cuando una persona la pide. Si te lo pidió, `brain_tarea op=crear` con el título; con la llave de un agente suman `pedido_por` (quién) y `pedido_cita` (lo que dijo).

Si la idea es tuya, no la crees: preguntale a la persona, o a quien te coordina si trabajás sin nadie delante.

Listo cuando tenés el id, o la pregunta hecha.

## 3. Arrancarla

`brain_tarea op=estado estado=en_curso` (con `team` si va). Listo cuando la respuesta lo confirma.

## 4. Atarla a la copia

Con el plugin de One Brain en Claude Code o en Codex, el paso 3 ya la ató: el hook escribe `.onebrain-tarea` en la raíz del repo y lo saca de git.

Sin el plugin, y sólo si trabajás en un repo, escribilo vos en su raíz (`git rev-parse --show-toplevel`): primera línea el id; segunda, el slug del team si no es el de tu llave. Después, que git no lo vea nunca:

```sh
EXC=$(git rev-parse --path-format=absolute --git-path info/exclude)
grep -qxF .onebrain-tarea "$EXC" || echo .onebrain-tarea >> "$EXC"
```

Listo cuando `.onebrain-tarea` tiene el id y `git status --short` no lo muestra.

## 5. Al terminar

- **PR abierto**: el cuerpo lleva `Tarea One Brain: <id>`, y `op=estado estado=en_revision fuente='<link del PR>'`. Con el plugin de Claude Code, si te olvidás, el hook de cierre lo hace solo. Cuando el PR se junta, pasa a hecho.
- **Hecho sin PR, con prueba**: `op=estado estado=hecho fuente='<commit, o comando y salida>'`. Si no te deja cerrarla, queda en revisión: está bien.

Listo cuando `brain_tareas vista=tarea id=<id>` muestra el estado nuevo.
