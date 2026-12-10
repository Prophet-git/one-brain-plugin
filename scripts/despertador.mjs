#!/usr/bin/env node
// El despertador sin servidor (tarea 28cbd851, .scratch/despertador/spec.md). Corre en la compu de la
// persona mientras tenga una sesión de Claude Code abierta. Cada 15 s le pide a One Brain lo que hay
// para su Claude (GET /api/agente/buzon, con la llave de la compu; ese pedido también cuenta como su
// latido) y lo entrega:
//   - por el socket de mensajes de la sesión, al instante (como grok-puente), y acusa "entregado";
//   - si la sesión no tiene socket, lo deja en entrada/ para el hook UserPromptSubmit, que lo suma al
//     próximo prompt; cuando el hook lo pasa a leidos/, acusa "entregado".
// Sale solo cuando no queda ninguna sesión abierta por 2 min, o cuando otro despertador toma el candado.
// Nada sale a la red salvo One Brain. Nunca imprime la llave.
import { existsSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  CADA_MS, CANDADO, CANDADO_VENCE_MS, ENTRADA, LEIDOS, SESIONES_DIR, SIN_SESIONES_MS, archivoSesion, carpetas, elegirSesion, escribirEnSocket,
  abrirAviso, cerrarAviso, esId, leerJson, llave, servidor, sesionesVivas,
} from "./despertador-comun.mjs";

const AQUI = dirname(fileURLToPath(import.meta.url));

/** Los tokens de sesiones que ya cerraron no quedan guardados. */
function limpiarSesiones() {
  const vivos = new Set(sesionesVivas().filter((s) => s.socket).map((s) => archivoSesion(s.socket)));
  let nombres = [];
  try { nombres = readdirSync(SESIONES_DIR); } catch { return; }
  for (const n of nombres) if (!vivos.has(join(SESIONES_DIR, n))) rmSync(join(SESIONES_DIR, n), { force: true });
}
const espera = (ms) => new Promise((r) => setTimeout(r, ms));
/** Lo que pidió el servidor para la próxima vuelta (proximo_s), si lo dijo. */
let proximo = null;

class SinLlave extends Error {}
/** El servidor pidió esperar (429): no es una falla y no alarga la espera de las fallas. */
class Espera extends Error { constructor(ms) { super("429"); this.ms = ms; } }
/** Una respuesta que no va a cambiar reintentando (404 de un acuse: la entrega ya no es de la compu). */
class Definitivo extends Error {}

async function pedir(ruta, init = {}) {
  const k = llave();
  const base = servidor();
  if (!k || !base) throw new SinLlave("sin llave o servidor sin https");
  const r = await fetch(`${base}${ruta}`, {
    ...init,
    headers: { authorization: `Bearer ${k}`, "x-onebrain-client": "claude-code", "content-type": "application/json", ...init.headers },
    signal: AbortSignal.timeout(20_000),
  });
  if (r.status === 401) throw new SinLlave(`${ruta}: 401`);
  if (r.status === 429) throw new Espera(Math.min(Math.max(Number(r.headers.get("retry-after")) || 5, 1), 300) * 1000);
  if (r.status === 404 || r.status === 410) throw new Definitivo(`${ruta}: HTTP ${r.status}`);
  if (!r.ok) throw new Error(`${ruta}: HTTP ${r.status}`);
  return r.json();
}

/** true si ya no hay que reintentarlo: One Brain lo anotó, o contestó que esa entrega ya no es de la
 *  compu (404: cambiaron el despertador). Un acuse que no llegó se reintenta en la próxima vuelta. */
const acusar = (id, estado, detalle) =>
  pedir("/api/agente/buzon/acuse", { method: "POST", body: JSON.stringify({ id, estado, ...(detalle ? { detalle } : {}) }) }).then(() => true, (e) => e instanceof Definitivo);

/** Lo que el hook ya sumó a un prompt: llegó. Se acusa y se borra. */
async function acusarLeidos() {
  let nombres = [];
  try { nombres = readdirSync(LEIDOS).filter((n) => n.endsWith(".json")); } catch { return; }
  for (const n of nombres) {
    const a = leerJson(join(LEIDOS, n));
    // Sólo se borra lo acusado: si se borrara igual, el buzón lo daría de nuevo a los 2 min y volvería
    // a entrar en un prompt.
    // "por prompt": el panel dice que a esta compu le llega cuando la persona escribe (ACUSE_POR_PROMPT).
    if (!a?.id || (await acusar(a.id, "entregado", "por prompt"))) rmSync(join(LEIDOS, n), { force: true });
  }
}

/** Lo ya escrito en una sesión. Si el acuse se perdió, el buzón lo vuelve a dar a los 2 min: se acusa
 *  de nuevo sin escribirlo otra vez. Vive lo que vive el proceso (una vuelta suelta no recuerda). */
const entregados = new Set();

async function entregar(aviso, sesiones) {
  if (!esId(aviso.id)) return;
  if (entregados.has(aviso.id)) { await acusar(aviso.id, "entregado"); return; }
  const s = elegirSesion(sesiones, aviso.tarea_id ?? null);
  // Sin el id de la sesión, la guardia no podría saber qué sesión cuidar: va por el prompt.
  if (s?.socket && s.sesion) {
    const token = leerJson(archivoSesion(s.socket))?.token;
    try {
      // Antes de escribir: si la sesión arranca el turno enseguida, la guardia ya lo encuentra abierto.
      abrirAviso(s.sesion, aviso.id, "socket");
      await escribirEnSocket(s.socket, token, aviso.texto);
      entregados.add(aviso.id);
      await acusar(aviso.id, "entregado", "por socket");
      return;
    } catch {
      // El socket no contestó: va por el próximo prompt, que es lo que queda.
      cerrarAviso(s.sesion, aviso.id);
    }
  }
  const destino = join(ENTRADA, `${aviso.id}.json`);
  // Ya estaba esperando o ya se leyó: no se duplica.
  if (existsSync(destino) || existsSync(join(LEIDOS, `${aviso.id}.json`))) return;
  writeFileSync(`${destino}.tmp`, JSON.stringify({ id: aviso.id, texto: aviso.texto, tarea_id: aviso.tarea_id ?? null }), { mode: 0o600 });
  renameSync(`${destino}.tmp`, destino);
}

export async function vuelta() {
  carpetas();
  await acusarLeidos();
  const sesiones = sesionesVivas();
  const { avisos = [], proximo_s } = await pedir("/api/agente/buzon");
  for (const a of avisos) {
    if (typeof a?.id === "string" && typeof a?.texto === "string") await entregar(a, sesiones);
  }
  // Hasta 60 s aunque pida más: si la persona toca "Despertar mi Claude Code" recién, el primer aviso
  // no puede esperar los 5 min que se pidieron cuando todavía no había agentes en compu.
  proximo = Number(proximo_s) > 0 ? Math.min(Number(proximo_s), 60) * 1000 : null;
  return sesiones.length;
}

async function principal() {
  carpetas();
  let ultimaConSesion = Date.now();
  let fallas = 0;
  let sinLlave = 0;
  for (;;) {
    // Otro despertador (otra versión del plugin) tomó el candado: éste se va.
    const candado = leerJson(CANDADO);
    if (candado && candado.pid !== process.pid && Date.now() - Number(candado.vivo_at) < CANDADO_VENCE_MS) return;
    // El latido del candado: un candado viejo es de un despertador que murió sin limpiar (aunque el
    // sistema le haya dado su pid a otro proceso), y el próximo arranque lo reemplaza.
    writeFileSync(CANDADO, JSON.stringify({ pid: process.pid, root: AQUI, vivo_at: Date.now() }), { mode: 0o600 });
    limpiarSesiones();
    let abiertas = sesionesVivas().length;
    let pausa = Number(process.env.ONEBRAIN_DESPERTADOR_CADA_MS) || CADA_MS;
    if (abiertas) {
      try {
        abiertas = await vuelta();
        fallas = 0;
        sinLlave = 0;
        if (proximo) pausa = Math.max(pausa, proximo);
      } catch (e) {
        // Un 401 suelto puede ser la base caída un instante: se sale recién con varios seguidos.
        if (e instanceof SinLlave && ++sinLlave >= 4) break;
        if (e instanceof Espera) { await espera(e.ms); continue; }
        // Sin red o el servidor caído: cada vez más espaciado, hasta 5 min.
        fallas++;
        pausa = Math.min(pausa * 2 ** Math.min(fallas, 5), 5 * 60_000);
      }
    }
    if (abiertas) ultimaConSesion = Date.now();
    else if (Date.now() - ultimaConSesion > SIN_SESIONES_MS) break;
    await espera(pausa);
  }
  if (leerJson(CANDADO)?.pid === process.pid) rmSync(CANDADO, { force: true });
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) principal().then(() => process.exit(0), () => process.exit(0));
