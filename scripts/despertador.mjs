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
// Una pregunta de otro agente no va a la sesión: la contesta una sesión corta que sólo lee
// (despertador-corta.mjs). Si no puede, sigue el camino de arriba.
// Sale solo cuando no queda ninguna sesión abierta por 2 min, o cuando otro despertador toma el candado.
// Con --servicio (despertador-servicio.mjs, la persona prendió "Contestar con Claude Code cerrado") no sale.
// Nada sale a la red salvo One Brain. Nunca imprime la llave.
import { spawn } from "node:child_process";
import { existsSync, readdirSync, realpathSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  CADA_MS, CANDADO, CANDADO_VENCE_MS, DIR, ENTRADA, LEIDOS, SIN_SESIONES_MS, carpetas, claudeAbierto, elegirSesion, escribirEnSocket,
  abrirAviso, cerrarAviso, esId, leerJson, pedirConLlave, sesionesVivas, limpiarRegistro, anotar, vive,
} from "./despertador-comun.mjs";
import { contestarPregunta } from "./despertador-corta.mjs";
import { haySoporte, origen, pluginDesinstalado, ponerServicio } from "./despertador-servicio.mjs";

const AQUI = dirname(fileURLToPath(import.meta.url));

const espera = (ms) => new Promise((r) => setTimeout(r, ms));
/** Lo que pidió el servidor para la próxima vuelta (proximo_s), si lo dijo. */
let proximo = null;
/** Si la persona prendió "Contestar con Claude Code cerrado"; null: el servidor todavía no lo dijo. */
let cerrado = null;
/** Hay una charla: conviene escuchar el canal vivo en lugar de esperar. */
let vivo = false;
const SERVICIO = process.argv.includes("--servicio");

class SinLlave extends Error {}
/** El servidor pidió esperar (429): no es una falla y no alarga la espera de las fallas. */
class Espera extends Error { constructor(ms) { super("429"); this.ms = ms; } }
/** Una respuesta que no va a cambiar reintentando (404 de un acuse: la entrega ya no es de la compu). */
class Definitivo extends Error { yaNoEsta = true; }

async function pedir(ruta, init = {}) {
  const r = await pedirConLlave(ruta, { ...init, headers: { "content-type": "application/json", ...init.headers }, signal: AbortSignal.timeout(20_000) });
  if (!r) throw new SinLlave("sin llave o servidor sin https");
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

/** Las sesiones cortas en curso, por pregunta (apagar y prender la manda de nuevo con otro aviso): como mucho CORTAS_A_LA_VEZ; las demás esperan su turno. */
const CORTAS_A_LA_VEZ = 2;
const cortas = new Map();
let turno = 0;
const enEspera = [];
export const terminarCortas = async () => { while (cortas.size) await Promise.allSettled(cortas.values()); };

/** Contesta la pregunta con una sesión corta, sin frenar las vueltas del buzón. Lo que no pudo va por el
 *  camino de siempre. */
function contestarAparte(aviso) {
  if (cortas.has(aviso.pregunta_id)) return;
  cortas.set(aviso.pregunta_id, (async () => {
    if (turno >= CORTAS_A_LA_VEZ) await new Promise((r) => enEspera.push(r));
    turno++;
    try {
      const que = await contestarPregunta(aviso.pregunta_id, { hayClaudeAbierto: claudeAbierto, pedir, anotar });
      // "nada" no se anota como entregado: si vuelve a prender el despertador, el mismo aviso llega otra vez.
      if (que === "contestada") entregados.add(aviso.id);
      else if (que === "seguir") await entregar({ ...aviso, pregunta_id: undefined }, sesionesVivas());
    } catch (e) {
      anotar(`pregunta ${aviso.pregunta_id}: ${e?.message}`);
    } finally {
      turno--;
      enEspera.shift()?.();
      cortas.delete(aviso.pregunta_id);
    }
  })());
}

async function entregar(aviso, sesiones) {
  if (!esId(aviso.id)) return;
  if (esId(aviso.pregunta_id) && !entregados.has(aviso.id)) return contestarAparte(aviso);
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

async function entregarTodos(avisos, sesiones) {
  for (const a of Array.isArray(avisos) ? avisos : []) {
    if (typeof a?.id === "string" && typeof a?.texto === "string") await entregar(a, sesiones);
  }
}

/** El buzón, diciendo si en esta compu no hay Claude Code abierto: ahí salen sólo las preguntas, y lo demás
 *  espera a una compu que tenga una sesión. */
const buzon = (parte = "") => `/api/agente/buzon${parte}${claudeAbierto() ? "" : "?claude=cerrado"}`;

/** El canal vivo: mientras hay una charla, el servidor manda cada aviso apenas sale en lugar de esperar la
 *  próxima vuelta. Dura lo que el servidor lo deje abierto (40 s). Devuelve si llegó a abrirse. */
export async function escuchar() {
  const r = await pedirConLlave(buzon("/vivo"), { headers: { accept: "text/event-stream" }, signal: AbortSignal.timeout(55_000) });
  if (!r?.ok || !r.body) return false;
  const texto = new TextDecoder();
  let resto = "";
  for await (const parte of r.body) {
    resto += texto.decode(parte, { stream: true });
    const bloques = resto.split("\n\n");
    resto = bloques.pop();
    for (const b of bloques) {
      const dato = b.startsWith("event: avisos\n") ? b.split("\ndata: ")[1] : null;
      if (dato) await entregarTodos(JSON.parse(dato).avisos, sesionesVivas());
    }
  }
  return true;
}

export async function vuelta() {
  carpetas();
  await acusarLeidos();
  const sesiones = sesionesVivas();
  await reintentarEntrada(sesiones);
  const { avisos = [], proximo_s, cerrado: pideCerrado, vivo: pideVivo } = await pedir(buzon());
  await entregarTodos(avisos, sesiones);
  vivo = pideVivo === true;
  // Hasta 60 s aunque pida más: si la persona toca "Despertar mi Claude Code" recién, el primer aviso
  // no puede esperar los 5 min que se pidieron cuando todavía no había agentes en compu.
  if (typeof pideCerrado === "boolean") cerrado = pideCerrado;
  proximo = Number(proximo_s) > 0 ? Math.min(Number(proximo_s), 60) * 1000 : null;
  return sesiones.length;
}

/** Deja o saca el servicio, según lo último que dijo el servidor. true: este proceso ya no hace falta. */
function acomodarServicio() {
  if (cerrado === null || !haySoporte()) return false;
  const sigue = cerrado && !(SERVICIO && pluginDesinstalado());
  if (SERVICIO && !sigue) {
    // Con una sesión abierta alguien tiene que seguir: el despertador de siempre, el del plugin.
    rmSync(CANDADO, { force: true });
    const delPlugin = join(origen() ?? "", "despertador.mjs");
    if (sesionesVivas().length && existsSync(delPlugin)) spawn(process.execPath, [delPlugin], { cwd: DIR, detached: true, stdio: "ignore", windowsHide: true }).unref();
  }
  const hizo = ponerServicio(sigue);
  if (hizo !== "igual") anotar(`contestar con Claude Code cerrado: ${hizo}`);
  return SERVICIO && !sigue;
}

async function principal() {
  carpetas();
  // El servicio toma la posta de la sesión que lo instaló: su latido hace que el otro se vaya.
  if (SERVICIO) writeFileSync(CANDADO, JSON.stringify({ pid: process.pid, root: AQUI, vivo_at: Date.now(), servicio: true }), { mode: 0o600 });
  let anotado = false;
  let ultimaConSesion = Date.now();
  let fallas = 0;
  let sinLlave = 0;
  for (;;) {
    // Otro despertador (otra versión del plugin) tomó el candado: éste se va.
    const candado = leerJson(CANDADO);
    // Sólo si ese otro sigue vivo: al actualizar el plugin, el arranque mata al viejo, y su latido recién
    // escrito no puede echar al nuevo (16-dic-2026: el despertador nuevo se iba y nadie retiraba).
    if (candado && candado.pid !== process.pid && vive(Number(candado.pid)) && Date.now() - Number(candado.vivo_at) < CANDADO_VENCE_MS) break;
    // El latido del candado: un candado viejo es de un despertador que murió sin limpiar (aunque el
    // sistema le haya dado su pid a otro proceso), y el próximo arranque lo reemplaza.
    writeFileSync(CANDADO, JSON.stringify({ pid: process.pid, root: AQUI, vivo_at: Date.now(), ...(SERVICIO ? { servicio: true } : {}) }), { mode: 0o600 });
    if (!anotado) {
      anotado = true;
      anotar("despertador arrancado");
    }
    limpiarRegistro();
    let abiertas = sesionesVivas().length;
    let pausa = Number(process.env.ONEBRAIN_DESPERTADOR_CADA_MS) || CADA_MS;
    if (abiertas || SERVICIO) {
      try {
        abiertas = await vuelta();
        if (acomodarServicio()) break;
        fallas = 0;
        sinLlave = 0;
        if (proximo) pausa = Math.max(pausa, proximo);
        if (vivo) {
          const desde = Date.now();
          await escuchar().catch(() => false);
          // El canal ya fue la espera; si no abrió o se cortó enseguida, se espera lo que falta.
          pausa = Math.max(0, pausa - (Date.now() - desde));
        }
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
    else if (!SERVICIO && Date.now() - ultimaConSesion > SIN_SESIONES_MS) break;
    await espera(pausa);
  }
  await terminarCortas();
  if (leerJson(CANDADO)?.pid === process.pid) rmSync(CANDADO, { force: true });
}

// realpath: con ~/.config o ~/.claude enlazados desde otro lado, la ruta del argumento es otra que la del módulo,
// y sin esto el servicio salía sin hacer nada (22-dic-2026).
const esElPrograma = () => { try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } };
if (process.argv[1] && esElPrograma()) principal().then(() => process.exit(0), () => process.exit(0));
