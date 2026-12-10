// Lo común del despertador sin servidor (tarea 28cbd851, 10-dic-2026; .scratch/despertador/spec.md).
// En node y no en sh: anda igual en macOS, Linux y Windows (sin Git Bash, Claude Code corre los hooks
// en PowerShell, y `node "<ruta>"` anda ahí y en cmd).
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import net from "node:net";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

export const CONFIG = join(process.env.XDG_CONFIG_HOME || join(homedir(), ".config"), "one-brain");
export const DIR = process.env.ONEBRAIN_DESPERTADOR_DIR || join(CONFIG, "despertador");
export const SESIONES_DIR = join(DIR, "sesiones");
export const ENTRADA = join(DIR, "entrada");
export const LEIDOS = join(DIR, "leidos");
export const CANDADO = join(DIR, "despertador.json");
/** Las sesiones con un aviso de One Brain abierto (la guardia pide OK para lo riesgoso mientras tanto). */
export const ABIERTOS = join(DIR, "abiertos");
/** Donde Claude Code anota cada sesión abierta (<pid>.json, con su socket de mensajes). */
export const CLAUDE_SESIONES = process.env.CLAUDE_SESIONES_DIR || join(process.env.CLAUDE_CONFIG_DIR || join(homedir(), ".claude"), "sessions");
export const CADA_MS = 15_000;
/** Un candado sin latido en este tiempo es de un despertador que murió sin limpiar. */
export const CANDADO_VENCE_MS = 4 * CADA_MS;
export const SIN_SESIONES_MS = Number(process.env.ONEBRAIN_DESPERTADOR_SIN_SESIONES_MS) || 2 * 60_000;

export function leer(ruta) {
  try { return readFileSync(ruta, "utf8"); } catch { return null; }
}
export function leerJson(ruta, porDefecto = null) {
  const t = leer(ruta);
  if (t === null) return porDefecto;
  try { return JSON.parse(t.replace(/^﻿/, "")); } catch { return porDefecto; }
}
export function carpetas() {
  for (const d of [DIR, SESIONES_DIR, ENTRADA, LEIDOS, ABIERTOS]) mkdirSync(d, { recursive: true, mode: 0o700 });
}

/** El servidor y la llave de esta compu, como los deja el instalador y /one-brain:connect. */
export function servidor() {
  const s = (process.env.ONE_BRAIN_URL || leer(join(CONFIG, "servidor")) || "https://onebrain.prophet.lat").trim().replace(/\/+$/, "");
  // La llave sólo viaja cifrada. http sólo a la propia compu (tests, servidor local).
  return s.startsWith("https://") || /^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?$/.test(s) ? s : null;
}
/** Un id de entrega: también es un nombre de archivo, así que nada que no sea un uuid. */
export const esId = (id) => typeof id === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id);
/** La sesión que la persona eligió para que la despierten sin tarea: `claude --name one-brain`. */
export const NOMBRE_SESION = "one-brain";
export function llave() {
  const archivo = process.env.ONE_BRAIN_TOKEN_FILE || join(CONFIG, "token");
  const t = (process.env.ONE_BRAIN_TOKEN || leer(archivo) || "").replace(/[\s\uFEFF]/g, "").split("\0").join("");
  return /^ob_[A-Za-z0-9_-]+$/.test(t) ? t : null;
}

export const archivoSesion = (socket) => join(SESIONES_DIR, `${createHash("sha256").update(String(socket)).digest("hex").slice(0, 32)}.json`);

export function vive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === "EPERM"; }
}

/** Las sesiones de Claude Code abiertas ahora, la más nueva primero. */
export function sesionesVivas() {
  let nombres = [];
  try { nombres = readdirSync(CLAUDE_SESIONES).filter((n) => n.endsWith(".json")); } catch { return []; }
  const out = [];
  for (const n of nombres) {
    const s = leerJson(join(CLAUDE_SESIONES, n));
    if (!s || !vive(Number(s.pid))) continue;
    out.push({
      pid: Number(s.pid), cwd: typeof s.cwd === "string" ? s.cwd : null, nombre: typeof s.name === "string" ? s.name : null,
      socket: typeof s.messagingSocketPath === "string" ? s.messagingSocketPath : null, desde: Number(s.startedAt) || 0,
      sesion: typeof s.sessionId === "string" ? s.sessionId : null,
    });
  }
  return out.sort((a, b) => b.desde - a.desde);
}

/** La tarea atada a una carpeta (.onebrain-tarea, lo escribe el hook tarea-auto), subiendo hasta la raíz. */
export function tareaDeCarpeta(cwd) {
  for (let d = cwd; d; ) {
    const f = join(d, ".onebrain-tarea");
    if (existsSync(f)) return (leer(f) || "").split(/\r?\n/)[0].trim().toLowerCase();
    const arriba = dirname(d);
    if (arriba === d) return null;
    d = arriba;
  }
  return null;
}

/** A qué sesión va un aviso AL INSTANTE: la que trabaja esa tarea, o la que la persona llamó
 *  "one-brain". Nunca "la más nueva": puede ser un trabajador en el repo de un cliente, y un aviso entra
 *  como un turno de la persona (en bypass se ejecuta sin preguntar). Sin ninguna: null, y el aviso va
 *  con el próximo mensaje que escriba la persona (decisión de Chief, 10-dic-2026, opción A). */
export function elegirSesion(sesiones, tareaId) {
  if (tareaId) {
    const propia = sesiones.find((s) => s.cwd && tareaDeCarpeta(s.cwd) === String(tareaId).toLowerCase());
    if (propia) return propia;
  }
  return sesiones.find((s) => s.nombre === NOMBRE_SESION) ?? null;
}

/** Escribe el aviso como un turno del usuario en la sesión, por su socket de mensajes. La línea de
 *  auth con el token de la sesión hace que una sesión en bypass lo entregue sin retenerlo (grok-puente,
 *  probado el 14-oct-2026). En Windows el socket es un named pipe: net lo abre igual. */
export function escribirEnSocket(socket, token, texto) {
  return new Promise((ok, mal) => {
    const c = net.createConnection(socket, () => {
      if (token) c.write(JSON.stringify({ type: "auth", token }) + "\n");
      c.write(JSON.stringify({ type: "user", message: { role: "user", content: texto } }) + "\n", () => { c.end(); ok(); });
    });
    c.setTimeout(10_000, () => { c.destroy(); mal(new Error("el socket no contestó")); });
    c.on("error", mal);
  });
}

const archivoAbierto = (sesion) => join(ABIERTOS, `${createHash("sha256").update(String(sesion)).digest("hex").slice(0, 32)}.json`);
/** Un aviso abierto que nadie cerró deja de pedir OK a los 30 min (la sesión murió sin hook Stop). */
const ABIERTO_VENCE_MS = 30 * 60_000;

function abiertos(sesion) {
  const e = leerJson(archivoAbierto(sesion), {})?.avisos;
  return Array.isArray(e) ? e.filter((a) => a && Date.now() - Number(a.at) < ABIERTO_VENCE_MS) : [];
}
function guardarAbiertos(sesion, avisos) {
  if (!avisos.length) return rmSync(archivoAbierto(sesion), { force: true });
  mkdirSync(ABIERTOS, { recursive: true, mode: 0o700 });
  writeFileSync(archivoAbierto(sesion), JSON.stringify({ avisos }), { mode: 0o600 });
}

/** Anota que esta sesión recibió un aviso: la guardia frena lo riesgoso hasta que termine el turno de
 *  ESE aviso. via "prompt": entró en el turno que empieza ahora. via "socket": entra como un turno
 *  propio, que puede empezar después de que termine el turno en curso. */
export function abrirAviso(sesion, id, via) {
  if (!sesion) return;
  guardarAbiertos(sesion, [...abiertos(sesion).filter((a) => a.id !== id), { id, via, at: Date.now() }]);
}
export const avisoAbierto = (sesion) => (sesion ? abiertos(sesion).length > 0 : false);
/** El socket no aceptó el aviso: no hubo turno, no queda abierto. */
export function cerrarAviso(sesion, id) {
  if (sesion) guardarAbiertos(sesion, abiertos(sesion).filter((a) => a.id !== id));
}
/** Terminó un turno (hook Stop). Se cierra lo que entró por el prompt (era este turno) y lo del socket
 *  cuyo id ya está en la conversación (su turno ya pasó). Un aviso del socket que llegó en medio de
 *  otro turno sigue abierto: su turno es el próximo. */
export function cerrarTurno(sesion, transcript) {
  if (!sesion) return;
  let texto = "";
  try { texto = transcript ? readFileSync(transcript, "utf8") : ""; } catch {}
  guardarAbiertos(sesion, abiertos(sesion).filter((a) => a.via === "socket" && !texto.includes(a.id)));
}
