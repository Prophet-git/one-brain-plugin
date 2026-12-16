#!/usr/bin/env node
// Hook SessionStart del despertador sin servidor (tarea 28cbd851). Hace dos cosas y sale enseguida:
// 1. Anota ESTA sesión en el registro propio (pid, id, carpeta, socket y token de mensajes), para que
//    el despertador la vea viva y pueda escribirle.
// 2. Arranca despertador.mjs desprendido si no hay otro vivo de esta misma versión del plugin. Si el
//    vivo es de otra versión (el plugin se actualizó), lo cierra y arranca el nuevo.
// Nunca falla la sesión: ante cualquier error, sale 0 callado. Sin llave de One Brain no arranca nada.
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { CANDADO, CANDADO_VENCE_MS, DIR, carpetas, leerJson, llave, registrarSesion, vive } from "./despertador-comun.mjs";

const AQUI = dirname(fileURLToPath(import.meta.url));

try {
  if (llave()) {
    carpetas();
    let hook = {};
    try { hook = JSON.parse(readFileSync(0, "utf8") || "{}"); } catch {}
    // Un compact (o resume) puede llegar en medio de un turno: ahí no se toca la marca de ocupada.
    const nueva = hook.source === "startup" || hook.source === "clear" || hook.source === undefined;
    try {
      registrarSesion({ sesion: hook.session_id, cwd: typeof hook.cwd === "string" ? hook.cwd : process.cwd(), ...(nueva ? { ocupada: false } : {}) });
    } catch {}

    const vivo = leerJson(CANDADO);
    // Vivo de verdad: su pid existe y su latido es reciente (un pid solo puede ser de otro proceso).
    const anda = vivo && vive(Number(vivo.pid)) && Date.now() - Number(vivo.vivo_at) < CANDADO_VENCE_MS;
    const mismo = anda && vivo.root === AQUI;
    if (!mismo) {
      if (anda && vivo.root !== AQUI) {
        try { process.kill(Number(vivo.pid)); } catch {}
      }
      // Desprendido, sin heredar stdio ni la carpeta del plugin (en Windows, un proceso parado en la
      // carpeta del plugin no deja actualizarlo). windowsHide: sin ventana de consola.
      const hijo = spawn(process.execPath, [join(AQUI, "despertador.mjs")], { cwd: DIR, detached: true, stdio: "ignore", windowsHide: true });
      hijo.unref();
    }
  }
} catch {}
process.exit(0);
