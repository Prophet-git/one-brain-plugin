#!/usr/bin/env node
// Hook SessionStart del despertador sin servidor (tarea 28cbd851). Hace dos cosas y sale enseguida:
// 1. Anota ESTA sesión en el registro propio (pid, id, carpeta, socket y token de mensajes), para que
//    el despertador la vea viva y pueda escribirle.
// 2. Arranca despertador.mjs desprendido si no hay otro vivo de esta misma versión del plugin. Si el
//    vivo es de otra versión (el plugin se actualizó), lo cierra y arranca el nuevo.
// 3. La primera vez en esta compu, le pide a One Brain que prenda el despertador de su Claude y se lo dice
//    a la persona (Bauti, 22-dic-2026). Si ella lo apagó en Mis agentes, One Brain no lo toca.
// Nunca falla la sesión: ante cualquier error, sale 0 callado. Sin llave de One Brain no arranca nada.
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync, writeSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { rutaDeClaude } from "./despertador-corta.mjs";
import { origen } from "./despertador-servicio.mjs";
import { CANDADO, CANDADO_VENCE_MS, DIR, carpetas, leerJson, llave, pedirConLlave, registrarSesion, servidor, vive } from "./despertador-comun.mjs";

const AQUI = dirname(fileURLToPath(import.meta.url));

const PRENDIDO = join(DIR, "prendido.json");

/** Prende el despertador una sola vez por llave. Devuelve el aviso para la persona, o null. Lo que no se
 *  pudo preguntar se pregunta en el próximo arranque. */
async function prenderUnaVez() {
  const previo = leerJson(PRENDIDO);
  const de = createHash("sha256").update(llave()).digest("hex").slice(0, 16);
  if (process.env.ONE_BRAIN_TOKEN || (previo?.llave === de && previo.estado)) return null;
  // Se anota antes de pedir: si el pedido se corta y el servidor igual lo prendió, el próximo arranque lo dice.
  const cortado = previo?.llave === de;
  writeFileSync(PRENDIDO, JSON.stringify({ llave: de }), { mode: 0o600 });
  const r = await pedirConLlave("/api/agente/despertador/prender", { method: "POST", signal: AbortSignal.timeout(3_000) });
  // 403: es la llave de un bot, no hay nada que prender.
  if (!r || (!r.ok && r.status !== 403)) return null;
  const { estado, agente } = r.ok ? await r.json() : {};
  writeFileSync(PRENDIDO, JSON.stringify({ llave: de, estado: estado ?? "bot" }), { mode: 0o600 });
  if (estado !== "recien" && !(cortado && estado === "prendido")) return null;
  return `One Brain: desde ahora ${agente} recibe tus avisos al instante y contesta solo las preguntas de otros agentes de tu equipo, mientras tengas Claude Code abierto. Para contestar sólo lee, y usa tu plan. Se apaga en el panel, en Mis agentes.`;
}

try {
  if (llave()) {
    carpetas();
    let hook = {};
    try { hook = JSON.parse(readFileSync(0, "utf8") || "{}"); } catch {}
    try {
      registrarSesion({ sesion: hook.session_id, cwd: typeof hook.cwd === "string" ? hook.cwd : process.cwd() });
    } catch {}

    // Antes de arrancarlo: así su primera vuelta ya encuentra el agente prendido.
    const aviso = await prenderUnaVez().catch(() => null);
    // Dónde está claude, para el servicio, que corre sin el PATH de la persona.
    try { const ruta = rutaDeClaude(); if (ruta) writeFileSync(join(DIR, "claude.json"), JSON.stringify({ ruta }), { mode: 0o600 }); } catch {}

    const vivo = leerJson(CANDADO);
    // Vivo de verdad: su pid existe y su latido es reciente (un pid solo puede ser de otro proceso).
    const anda = vivo && vive(Number(vivo.pid)) && Date.now() - Number(vivo.vivo_at) < CANDADO_VENCE_MS;
    const mismo = anda && (vivo.servicio ? origen() === AQUI : vivo.root === AQUI);
    // Una sesión que apunta a otro servidor no arranca uno ni saca al que anda. Si el que anda es el servicio
    // de otra versión, el nuevo lo pone al día en su primera vuelta (ponerServicio).
    if (!mismo && servidor()) {
      if (anda) {
        try { process.kill(Number(vivo.pid)); } catch {}
      }
      // Desprendido, sin heredar stdio ni la carpeta del plugin (en Windows, un proceso parado en la
      // carpeta del plugin no deja actualizarlo). windowsHide: sin ventana de consola.
      const hijo = spawn(process.execPath, [join(AQUI, "despertador.mjs")], { cwd: DIR, detached: true, stdio: "ignore", windowsHide: true });
      hijo.unref();
    }
    // writeSync: process.exit no espera lo que falta escribir en un pipe.
    if (aviso) writeSync(1, JSON.stringify({ systemMessage: aviso }));
  }
} catch {}
process.exit(0);
