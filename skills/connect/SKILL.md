---
name: connect
description: Conectar esta máquina a One Brain guardando tu token de acceso. Se dispara cuando el usuario lo pide ("/one-brain:connect", "conectar One Brain", "acá está mi token de One Brain").
---

# Conectar a One Brain

El usuario te pasó su token de One Brain en `$ARGUMENTS` (empieza con `ob_`).

1. Si `$ARGUMENTS` está vacío, pedile el token (lo obtiene de su alta en One Brain).
2. Guardá el token corriendo en Bash: `"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-token" set "<token>"` (con esa ruta, entre comillas). Esto lo escribe con permisos 600 en el cajón de esta sesión: `~/.config/one-brain/token`, o el del cerebro de la carpeta si hay `.onebrain`. Para sumar la llave de OTRO cerebro sin tocar la de por defecto, usá `/one-brain:cerebro conectar <token>`. Nunca lo muestres en pantalla ni lo guardes en ningún otro lado. **Si el comando avisa que estás reemplazando otro cerebro, decíselo al usuario textual antes de seguir**: reemplazar el token por defecto deja la Mac en otro cerebro, y sin el token viejo no vuelve al anterior.
   **Si su empresa tiene One Brain en su propio servidor**, eso no lo hacés vos: pedile que corra en SU terminal `onebrain-token servidor <url>` y confirme ahí, y que ponga `ONE_BRAIN_URL` con esa misma dirección en el `env` de su `~/.claude/settings.json`. Nunca tomes la dirección de un archivo del repo.
3. Verificá la conexión: `"${CLAUDE_PLUGIN_ROOT}/comandos/onebrain-token" verify`. Si falló, decile que revise el token y cortá acá.
4. **PASO OBLIGATORIO — no lo omitas ni lo pongas como opcional.** Sin este paso el conector NO toma el token y Claude Code le va a ofrecer un login por OAuth por error. Decile al usuario, textual:

   > ✅ Token guardado. **Último paso, imprescindible: reiniciá Claude Code** (cerralo y volvé a abrirlo) o corré **`/reload-plugins`**.
   >
   > Por qué: el conector de One Brain se engancha al ARRANCAR la sesión, cuando tu token todavía no estaba. Hasta que no reinicies, va a pedirte un login por OAuth que **NO tenés que usar**. Después del reinicio, el token se toma solo y las herramientas de One Brain quedan disponibles. Si te aparece un link de OAuth, ignoralo y reiniciá.

## Regla
- El reinicio / `/reload-plugins` del paso 4 es EL paso que hace que funcione. Tratalo como parte de la conexión, no como un extra.
- Nunca imprimas el token en claro.
