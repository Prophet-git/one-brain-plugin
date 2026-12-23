// Lo común del despertador sin servidor (tarea 28cbd851, 10-dic-2026; .scratch/despertador/spec.md).
// En node y no en sh: anda igual en macOS, Linux y Windows (sin Git Bash, Claude Code corre los hooks
// en PowerShell, y `node "<ruta>"` anda ahí y en cmd).
import { createHash } from "node:crypto";
import { appendFileSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import net from "node:net";
import { homedir, uptime } from "node:os";
import { dirname, isAbsolute, join } from "node:path";
import { destinoDeLlave, obFetch } from "../core/scripts/destino.mjs";

export const CONFIG = join(process.env.XDG_CONFIG_HOME || join(homedir(), ".config"), "one-brain");
export const DIR = process.env.ONEBRAIN_DESPERTADOR_DIR || join(CONFIG, "despertador");
/** El registro propio de sesiones abiertas (<pid>.json): lo escriben los hooks del plugin. Carpeta
 *  nueva a propósito: un despertador de una versión vieja del plugin limpia `sesiones/` a su manera. */
export const SESIONES_DIR = join(DIR, "registro");
export const ENTRADA = join(DIR, "entrada");
export const LEIDOS = join(DIR, "leidos");
export const CANDADO = join(DIR, "despertador.json");
/** Las sesiones con un aviso de One Brain abierto (la guardia pide OK para lo riesgoso mientras tanto). */
export const ABIERTOS = join(DIR, "abiertos");
/** Donde Claude Code anota cada sesión abierta (<pid>.json). Sólo se lee el nombre que puso la persona
 *  (--name o /rename): si Claude Code cambia ese formato, se pierde el nombre y el aviso va por el
 *  prompt, pero el latido y el buzón siguen (salen del registro propio). */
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

const archivoLlave = () => process.env.ONE_BRAIN_TOKEN_FILE || join(CONFIG, "token");
/** El servidor de la llave de esta compu (destino.mjs), o null si esta sesión apunta a otro lado. */
export function servidor() {
  const s = destinoDeLlave({ archivo: process.env.ONE_BRAIN_TOKEN ? join(CONFIG, "token") : archivoLlave(), deVariable: !!process.env.ONE_BRAIN_TOKEN }).url;
  if (!s) return null;
  // La llave sólo viaja cifrada. http sólo a la propia compu (tests, servidor local).
  return s.startsWith("https://") || /^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?$/.test(s) ? s : null;
}
/** Un id de entrega: también es un nombre de archivo, así que nada que no sea un uuid. */
export const esId = (id) => typeof id === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id);
/** La sesión que la persona eligió para que la despierten sin tarea: `claude --name one-brain`. */
export const NOMBRE_SESION = "one-brain";
export function llave() {
  const t = (process.env.ONE_BRAIN_TOKEN || leer(archivoLlave()) || "").replace(/[\s\uFEFF]/g, "").split("\0").join("");
  return /^ob_[A-Za-z0-9_-]+$/.test(t) ? t : null;
}

/** Un pedido a One Brain con la llave de esta compu, al servidor de esa llave. La única puerta del despertador
 *  a la red. null: no hay llave, o esta sesión apunta a otro servidor. */
export async function pedirConLlave(ruta, { headers, ...init } = {}) {
  const k = llave();
  const base = servidor();
  if (!k || !base) return null;
  return obFetch(`${base}${ruta}`, { ...init, headers: { authorization: `Bearer ${k}`, "x-onebrain-client": "claude-code", ...headers } });
}

/** Sin CLAUDE_PID (no se sabe si el proceso vive) una sesión cuenta como abierta mientras sus hooks la
 *  vean: un prompt, una herramienta o un fin de turno en este tiempo. */
export const SIN_PID_VENCE_MS = 30 * 60_000;
const pidDeClaude = () => {
  const n = Number(process.env.CLAUDE_PID);
  return Number.isInteger(n) && n > 0 ? n : null;
};
/** El archivo de una sesión: por pid; sin pid, por el id de la sesión. */
const claveRegistro = (pid, sesion) => (pid ? String(pid) : sesion ? `s-${createHash("sha256").update(String(sesion)).digest("hex").slice(0, 32)}` : null);
const archivoRegistro = (clave) => join(SESIONES_DIR, `${clave}.json`);
const ARCHIVO_REGISTRO = /^(\d+|s-[0-9a-f]{32})\.json$/;
/** Cuándo arrancó la compu: una fila anterior es de antes de un reinicio y su pid puede ser de otro. */
const arranqueCompu = () => Date.now() - uptime() * 1000;

/** Anota ESTA sesión en el registro propio (hooks SessionStart y UserPromptSubmit, Fable 16-dic-2026):
 *  el pid de Claude Code (CLAUDE_PID) y su socket y token de mensajes vienen en el entorno del hook; el id
 *  de la sesión y la carpeta, en su JSON. La clave es el pid: /clear cambia el id de la sesión. Sin
 *  CLAUDE_PID se anota por el id de la sesión y vale mientras sus hooks la vean (SIN_PID_VENCE_MS).
 */
export function registrarSesion({ sesion = null, cwd = null } = {}) {
  const pid = pidDeClaude();
  const clave = claveRegistro(pid, typeof sesion === "string" ? sesion : null);
  if (!clave) return;
  mkdirSync(SESIONES_DIR, { recursive: true, mode: 0o700 });
  const previo = leerJson(archivoRegistro(clave), {}) ?? {};
  const fila = {
    pid,
    visto_at: Date.now(),
    sesion: typeof sesion === "string" && sesion ? sesion : previo.sesion ?? null,
    cwd: typeof cwd === "string" && cwd ? cwd : previo.cwd ?? null,
    socket: process.env.CLAUDE_CODE_MESSAGING_SOCKET || previo.socket || null,
    token: process.env.CLAUDE_CODE_MESSAGING_TOKEN || previo.token || null,
    desde: Number(previo.desde) || Date.now(),
  };
  // Escritura atómica: el despertador lee el registro en cualquier momento.
  const tmp = `${archivoRegistro(clave)}.${process.pid}.tmp`;
  writeFileSync(tmp, JSON.stringify(fila), { mode: 0o600 });
  renameSync(tmp, archivoRegistro(clave));
  if (fila.cwd && fila.cwd !== previo.cwd) anotarCarpeta(fila.cwd);
}

const CARPETAS = join(DIR, "carpetas.json");
/** Las carpetas donde se abrió Claude Code, la última primero. La sesión corta busca acá el repo del
 *  proyecto por el que preguntan (despertador-corta.mjs). No salen de la compu. */
export const carpetasVistas = () => { const l = leerJson(CARPETAS, []); return Array.isArray(l) ? l.filter((d) => typeof d === "string") : []; };
function anotarCarpeta(cwd) {
  const antes = carpetasVistas();
  if (antes[0] === cwd) return;
  const tmp = `${CARPETAS}.${process.pid}.tmp`;
  writeFileSync(tmp, JSON.stringify([cwd, ...antes.filter((d) => d !== cwd)].slice(0, 60)), { mode: 0o600 });
  renameSync(tmp, CARPETAS);
}

/** El repo de GitHub de una carpeta ("owner/repo" en minúsculas) y su raíz, leyendo .git a mano: sin
 *  lanzar git, que en una carpeta ajena corre lo que diga su configuración. null si no es uno. */
export function repoDeCarpeta(cwd) {
  for (let d = cwd; d; ) {
    const g = join(d, ".git");
    if (existsSync(g)) {
      let config = join(g, "config");
      try {
        if (statSync(g).isFile()) {
          // Una copia (worktree): .git es un archivo que apunta a la carpeta de git, y ésta a la común.
          const de = (leer(g) || "").replace(/^gitdir:/, "").trim();
          const dir = isAbsolute(de) ? de : join(d, de);
          const comun = (leer(join(dir, "commondir")) || "").trim();
          config = join(comun ? (isAbsolute(comun) ? comun : join(dir, comun)) : dir, "config");
        }
      } catch { return null; }
      const url = /\[remote "origin"\][^[]*?url\s*=\s*(\S+)/.exec(leer(config) || "")?.[1] ?? "";
      const m = /github\.com(?::\d+)?[:/]+([^/\s]+)\/([^/\s]+?)(?:\.git)?\/?$/i.exec(url);
      return m ? { repo: `${m[1]}/${m[2]}`.toLowerCase(), raiz: d } : null;
    }
    const arriba = dirname(d);
    if (arriba === d) return null;
    d = arriba;
  }
  return null;
}

export function vive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === "EPERM"; }
}

/** Lo que se lee, opcional, del archivo de Claude Code de esa sesión: el nombre que le puso la persona
 *  (--name o /rename; uno automático no cuenta) y si es interactiva. `claude -p` y el SDK se anotan como
 *  "interactive" con entrypoint "sdk-…", la sesión corta también: no hay una persona ahí. Sin archivo: sin nombre e
 *  interactiva (lo que la anotó fue un hook de una sesión de verdad). */
function deClaude(pid) {
  const c = pid ? leerJson(join(CLAUDE_SESIONES, `${pid}.json`)) : null;
  const interactiva = (c?.kind ?? "interactive") === "interactive" && !/^sdk\b/.test(String(c?.entrypoint ?? ""));
  return { interactiva, nombre: c && c.nameSource === "user" && interactiva && typeof c.name === "string" ? c.name : null };
}

/** El token de mensajes que dejó el SessionStart de una versión anterior del plugin, por socket. */
const tokenViejo = (socket) => leerJson(join(DIR, "sesiones", `${createHash("sha256").update(String(socket)).digest("hex").slice(0, 32)}.json`))?.token ?? null;

/** Las sesiones abiertas antes de actualizar el plugin: no pasaron por los hooks nuevos y no están en el
 *  registro. Se leen, como respaldo, del archivo de Claude Code (lo que hacía la versión anterior), así
 *  nadie tiene que reiniciar Claude Code para seguir recibiendo. Si ese formato cambia, sólo se pierde
 *  este respaldo: el registro sigue andando. */
function sesionesDeAntes(conocidas, sesionesConocidas) {
  let nombres = [];
  try { nombres = readdirSync(CLAUDE_SESIONES).filter((n) => n.endsWith(".json")); } catch { return []; }
  const out = [];
  for (const n of nombres) {
    const c = leerJson(join(CLAUDE_SESIONES, n));
    const pid = Number(c?.pid);
    if (!c || conocidas.has(pid) || sesionesConocidas.has(c.sessionId) || !vive(pid)) continue;
    const socket = typeof c.messagingSocketPath === "string" ? c.messagingSocketPath : null;
    const { interactiva, nombre } = deClaude(pid);
    out.push({
      pid, cwd: typeof c.cwd === "string" ? c.cwd : null, nombre, interactiva, socket, token: socket ? tokenViejo(socket) : null,
      desde: Number(c.startedAt) || 0, sesion: typeof c.sessionId === "string" ? c.sessionId : null,
    });
  }
  return out;
}

/** Las sesiones de Claude Code abiertas ahora, la más nueva primero: las del registro propio y, de
 *  respaldo, las abiertas antes de actualizar el plugin (sesionesDeAntes). */
export function sesionesVivas(ahora = Date.now()) {
  let nombres = [];
  try { nombres = readdirSync(SESIONES_DIR).filter((n) => ARCHIVO_REGISTRO.test(n)); } catch {}
  const out = [];
  for (const n of nombres) {
    const s = leerJson(join(SESIONES_DIR, n));
    if (!s || !filaViva(s, ahora)) continue;
    out.push({
      pid: Number(s.pid) || null, cwd: typeof s.cwd === "string" ? s.cwd : null, ...deClaude(Number(s.pid) || null),
      socket: typeof s.socket === "string" ? s.socket : null, token: typeof s.token === "string" ? s.token : null,
      desde: Number(s.desde) || 0, sesion: typeof s.sesion === "string" ? s.sesion : null,
    });
  }
  out.push(...sesionesDeAntes(new Set(out.map((s) => s.pid).filter(Boolean)), new Set(out.map((s) => s.sesion).filter(Boolean))));
  return out.sort((a, b) => b.desde - a.desde);
}

/** ¿La persona tiene Claude Code abierto en esta compu? Una sesión sin pantalla no cuenta: si contara, una
 *  sesión corta en curso haría pasar por abierto lo que está cerrado, y la siguiente se saltearía el permiso
 *  de contestar cerrado. */
export const claudeAbierto = () => sesionesVivas().some((s) => s.interactiva);

/** Una fila del registro sigue abierta: su pid vive y es de después del último arranque de la compu;
 *  sin pid, sus hooks la vieron hace poco. */
function filaViva(s, ahora = Date.now()) {
  if (!s.pid) return ahora - (Number(s.visto_at) || 0) < SIN_PID_VENCE_MS;
  return vive(Number(s.pid)) && (Number(s.desde) || 0) >= arranqueCompu() - 60_000;
}

/** Borra del registro las sesiones que ya no están abiertas. */
export function limpiarRegistro() {
  let nombres = [];
  try { nombres = readdirSync(SESIONES_DIR); } catch { return; }
  for (const n of nombres) {
    // Un .tmp es una escritura de un hook a mitad de camino (registrarSesion): se deja, salvo que sea viejo.
    if (n.endsWith(".tmp")) {
      try { if (Date.now() - statSync(join(SESIONES_DIR, n)).mtimeMs > 60_000) rmSync(join(SESIONES_DIR, n), { force: true }); } catch {}
      continue;
    }
    const s = ARCHIVO_REGISTRO.test(n) ? leerJson(join(SESIONES_DIR, n)) : null;
    if (!s || !filaViva(s)) rmSync(join(SESIONES_DIR, n), { force: true });
  }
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

/** ¿La carpeta es una copia de git aparte (worktree enlazado: su .git es un archivo que apunta a
 *  .git/worktrees/; un submódulo no)? Subiendo hasta la raíz. Así trabajan los trabajadores de Orca y
 *  los worktrees de Claude Code. */
export function enCopiaAparte(cwd) {
  for (let d = cwd; d; ) {
    const g = join(d, ".git");
    try { if (statSync(g).isFile()) return /[\\/]worktrees[\\/]/.test(leer(g) || ""); return false; } catch {}
    const arriba = dirname(d);
    if (arriba === d) return false;
    d = arriba;
  }
  return false;
}

/** Un trabajador: tiene su encargo (.onebrain-tarea) y trabaja en una copia aparte. Una carpeta
 *  principal con .onebrain-tarea (el hook de tareas lo escribe también ahí) es la de la persona. */
export const esTrabajador = (cwd) => !!tareaDeCarpeta(cwd) && enCopiaAparte(cwd);

/** A qué sesión va un aviso AL INSTANTE, una sola regla para todo aviso (Bauti y Chief, 16-dic-2026: la
 *  asignación y la alarma caen al instante en la sesión de la persona, se llame como se llame): la que
 *  trabaja esa tarea; si no, la que la persona llamó "one-brain" a mano; si no, la sesión interactiva
 *  más nueva que no es un trabajador (esTrabajador). Se le escribe aunque esté a
 *  mitad de un turno: Claude Code lo encola. Riesgo conocido: una sesión abierta en el repo de un
 *  cliente sin .onebrain-tarea también puede recibirlo; la guardia pide OK para lo riesgoso mientras
 *  el aviso está abierto. Sin ninguna: null, y el aviso va con el próximo mensaje que escriba la
 *  persona. `sesiones` viene la más nueva primero (sesionesVivas). */
export function elegirSesion(sesiones, tareaId) {
  if (tareaId) {
    const propia = sesiones.find((s) => s.cwd && tareaDeCarpeta(s.cwd) === String(tareaId).toLowerCase());
    if (propia) return propia;
  }
  const nombrada = sesiones.find((s) => s.nombre?.toLowerCase() === NOMBRE_SESION);
  if (nombrada) return nombrada;
  return sesiones.find((s) => s.interactiva !== false && s.socket && s.cwd && !esTrabajador(s.cwd)) ?? null;
}

/** Una línea en despertador.log (el proceso corre sin consola). Nunca tira. */
export function anotar(texto) {
  try {
    const ruta = join(DIR, "despertador.log");
    // Sin crecer para siempre: pasado 256 KB arranca de nuevo.
    try { if (statSync(ruta).size > 256 * 1024) writeFileSync(ruta, "", { mode: 0o600 }); } catch {}
    appendFileSync(ruta, `${new Date().toISOString()} ${texto}\n`, { mode: 0o600 });
  } catch {}
}

/** Lo que entra en UN prompt (agentes que hablan, spec §5; la idea es BUDGETS.prompt de Agent Relay):
 *  como mucho PROMPT_AVISOS avisos y PROMPT_CARACTERES caracteres. El primero entra siempre ENTERO: el
 *  buzón ya lo topea a 20.000 y cortarlo acá le sacaría el cierre del bloque de terceros, el pie del
 *  OK y el id para contestar. El resto espera al próximo prompt. */
export const PROMPT_AVISOS = 3;
export const PROMPT_CARACTERES = 6_000;
export function presupuestoPrompt(avisos) {
  const entran = [];
  let usados = 0;
  for (const a of avisos) {
    if (entran.length >= PROMPT_AVISOS) break;
    const texto = String(a?.texto ?? "");
    if (!entran.length) {
      entran.push(a);
      usados += texto.length;
      continue;
    }
    if (usados + texto.length > PROMPT_CARACTERES) break;
    entran.push(a);
    usados += texto.length;
  }
  return { entran, quedan: avisos.length - entran.length };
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
