#!/usr/bin/env node
// El despertador sin servidor (tarea 28cbd851, .scratch/despertador/spec.md). Corre en la compu de la
// persona mientras tenga una sesión de Claude Code abierta. Cada 15 s le pide a One Brain lo que hay
// para su Claude (GET /api/agente/buzon, con la llave de la compu; ese pedido también cuenta como su
// latido) y lo entrega:
//   - por el socket de mensajes de la sesión que le toca (elegirSesion), al instante aunque esté a
//     mitad de un turno (Claude Code lo encola), y acusa "entregado";
//   - si no hay sesión que le toque, lo deja en entrada/ para el hook UserPromptSubmit, que lo suma al
//     próximo prompt; cuando el hook lo pasa a leidos/, acusa "entregado".
// Las sesiones salen del registro propio que escriben los hooks del plugin (registrarSesion), no del
// formato interno de Claude Code.
// Sale solo cuando no queda ninguna sesión abierta por 2 min, o cuando otro despertador toma el candado.
// Nada sale a la red salvo One Brain. Nunca imprime la llave.
import { existsSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { obFetch } from "../core/scripts/destino.mjs";
import {
  CADA_MS, CANDADO, CANDADO_VENCE_MS, ENTRADA, LEIDOS, SIN_SESIONES_MS, carpetas, elegirSesion, escribirEnSocket,
  abrirAviso, cerrarAviso, esId, leerJson, llave, servidor, sesionesVivas, limpiarRegistro, anotar, vive,
} from "./despertador-comun.mjs";

const AQUI = dirname(fileURLToPath(import.meta.url));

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
  const r = await obFetch(`${base}${ruta}`, {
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
  const enEntrada = join(ENTRADA, `${aviso.id}.json`);
  // Un prompt ya lo sumó: lo acusa acusarLeidos, no se escribe otra vez.
  if (existsSync(join(LEIDOS, `${aviso.id}.json`))) return;
  const s = elegirSesion(sesiones, aviso.tarea_id ?? null);
  // Sin el id de la sesión, la guardia no podría saber qué sesión cuidar: va por el prompt.
  if (s?.socket && s.sesion) {
    try {
      // Antes de escribir: si la sesión arranca el turno enseguida, la guardia ya lo encuentra abierto.
      abrirAviso(s.sesion, aviso.id, "socket");
      await escribirEnSocket(s.socket, s.token, aviso.texto);
      entregados.add(aviso.id);
      // Si esperaba en entrada/ (no había sesión la vuelta anterior), ya entró: el próximo prompt no
      // lo vuelve a sumar.
      rmSync(enEntrada, { force: true });
      anotar(`entregado ${aviso.id} por socket a la sesión ${s.sesion}`);
      await acusar(aviso.id, "entregado", "por socket");
      return;
    } catch {
      // El socket no contestó: va por el próximo prompt, que es lo que queda.
      cerrarAviso(s.sesion, aviso.id);
      fallaSocket.set(aviso.id, Date.now());
    }
  }
  const destino = enEntrada;
  // Ya estaba esperando: no se duplica.
  if (existsSync(destino)) return;
  writeFileSync(`${destino}.tmp`, JSON.stringify({ id: aviso.id, texto: aviso.texto, tarea_id: aviso.tarea_id ?? null }), { mode: 0o600 });
  renameSync(`${destino}.tmp`, destino);
  // No queda en silencio: el panel dice "esperando sesión". Entra apenas haya una (reintentarEntrada)
  // o con el próximo prompt. Si One Brain contesta que ya se leyó, no queda para el prompt.
  if (await acusarEspera(aviso.id)) anotar(`esperando sesión ${aviso.id}`);
  else rmSync(destino, { force: true });
}

/** Un aviso cuyo socket falló no se reintenta en cada vuelta: espera este tiempo (o el prompt). */
const REINTENTO_SOCKET_MS = 2 * 60_000;
const fallaSocket = new Map();

/** "esperando" con motivo sesion_cerrada. Devuelve si la entrega sigue viva: One Brain contesta su
 *  estado, y una que ya se leyó (el agente la acusó por su cuenta) o ya se entregó no sigue. Si no
 *  contesta (sin red, o un servidor viejo), se la da por viva: lo que espera sigue en entrada/. */
const acusarEspera = (id) =>
  pedir("/api/agente/buzon/acuse", { method: "POST", body: JSON.stringify({ id, estado: "esperando", motivo: "sesion_cerrada" }) })
    .then((r) => !(r?.ya_recibido || (typeof r?.estado === "string" && !["pendiente", "en_camino"].includes(r.estado))), (e) => !(e instanceof Definitivo));

/** Lo que espera en entrada/ porque no había sesión: apenas aparece una que le toca, entra por el
 *  socket (entregar lo saca de entrada/ y lo acusa). Lo que ya sumó un prompt está en leidos/. */
async function reintentarEntrada(sesiones) {
  let nombres = [];
  try { nombres = readdirSync(ENTRADA).filter((n) => n.endsWith(".json")); } catch { return; }
  for (const n of nombres) {
    const a = leerJson(join(ENTRADA, n));
    if (!a || !esId(a.id) || typeof a.texto !== "string" || !elegirSesion(sesiones, a.tarea_id ?? null)?.socket) continue;
    if (Date.now() - (fallaSocket.get(a.id) ?? 0) < REINTENTO_SOCKET_MS) continue;
    // Antes de escribirlo, si sigue vivo: pudo leerse mientras esperaba (16-dic-2026: dos avisos de una
    // tarea ya leídos se escribieron otra vez en la sesión de Chief).
    if (!(await acusarEspera(a.id))) { rmSync(join(ENTRADA, n), { force: true }); continue; }
    await entregar(a, sesiones);
  }
}

export async function vuelta() {
  carpetas();
  await acusarLeidos();
  const sesiones = sesionesVivas();
  await reintentarEntrada(sesiones);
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
  let anotado = false;
  let ultimaConSesion = Date.now();
  let fallas = 0;
  let sinLlave = 0;
  for (;;) {
    // Otro despertador (otra versión del plugin) tomó el candado: éste se va.
    const candado = leerJson(CANDADO);
    // Sólo si ese otro sigue vivo: al actualizar el plugin, el arranque mata al viejo, y su latido recién
    // escrito no puede echar al nuevo (16-dic-2026: el despertador nuevo se iba y nadie retiraba).
    if (candado && candado.pid !== process.pid && vive(Number(candado.pid)) && Date.now() - Number(candado.vivo_at) < CANDADO_VENCE_MS) return;
    // El latido del candado: un candado viejo es de un despertador que murió sin limpiar (aunque el
    // sistema le haya dado su pid a otro proceso), y el próximo arranque lo reemplaza.
    writeFileSync(CANDADO, JSON.stringify({ pid: process.pid, root: AQUI, vivo_at: Date.now() }), { mode: 0o600 });
    if (!anotado) {
      anotado = true;
      anotar("despertador arrancado");
    }
    limpiarRegistro();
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
