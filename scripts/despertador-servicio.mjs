// Contestar con Claude Code cerrado (tarea c876f022): el despertador como servicio de la persona. Lo deja la
// compu cuando el buzón dice que ella lo prendió en Mis agentes (`cerrado`), y lo saca cuando lo apagó. Sin
// administrador: launchd de la persona en Mac y su arranque (Run) en Windows. En Linux no hay servicio: ahí
// contesta sólo con Claude Code abierto.
//
// Corre una COPIA del despertador en ~/.config/one-brain/despertador/servicio: la carpeta del plugin lleva
// la versión en la ruta y desaparece al actualizar. El arranque de cada sesión la pone al día (alDia).
// El servicio lee la llave del archivo de siempre: acá no se escribe ninguna.
import { spawn, spawnSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir, userInfo } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { DIR, leer, leerJson } from "./despertador-comun.mjs";

const AQUI = dirname(fileURLToPath(import.meta.url));
export const SERVICIO = join(DIR, "servicio");
const COPIA = join(SERVICIO, "scripts");
const SCRIPT = join(COPIA, "despertador.mjs");
const ETIQUETA = "lat.prophet.onebrain.despertador";
const PLIST = join(homedir(), "Library", "LaunchAgents", `${ETIQUETA}.plist`);
const RUN = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run";
/** De qué carpeta del plugin salió la copia. */
export const origen = () => leerJson(join(SERVICIO, "origen.json"))?.root ?? null;

export const haySoporte = () => process.platform === "darwin" || process.platform === "win32";
/** Lo dice el argumento y no la ruta: con un enlace en el medio, la misma carpeta tiene dos nombres. */
const esElServicio = () => process.argv.includes("--servicio");
const instalado = () => existsSync(SCRIPT);

const xml = (t) => String(t).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
const comillas = (t) => `'${String(t).replace(/'/g, "'\\''")}'`;

/** node, buscado cada vez que arranca: la ruta con la versión adentro (Homebrew, nvm) cambia al actualizarlo. */
function lanzador() {
  return `#!/bin/sh
# Lo deja One Brain (Mis agentes, "Contestar con Claude Code cerrado"). Se saca apagándolo ahí.
for n in ${comillas(process.execPath)} "$(command -v node)" /opt/homebrew/bin/node /usr/local/bin/node; do
  [ -x "$n" ] && exec "$n" ${comillas(SCRIPT)} --servicio
done
exit 0
`;
}

function plist(sh) {
  const variables = { PATH: process.env.PATH || "/usr/bin:/bin" };
  for (const k of ["XDG_CONFIG_HOME", "CLAUDE_CONFIG_DIR", "CLAUDE_SESIONES_DIR"]) if (process.env[k]) variables[k] = process.env[k];
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>${ETIQUETA}</string>
  <key>ProgramArguments</key><array><string>/bin/sh</string><string>${xml(sh)}</string><string>--servicio</string></array>
  <key>EnvironmentVariables</key><dict>${Object.entries(variables).map(([k, v]) => `<key>${k}</key><string>${xml(v)}</string>`).join("")}</dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>ProcessType</key><string>Background</string>
</dict></plist>
`;
}

/** Los comandos de Windows, aparte para probarlos en cualquier compu. conhost --headless: sin ventana. */
export const comandosWindows = ({ node, script }) => [
  ["reg", ["add", RUN, "/v", ETIQUETA, "/t", "REG_SZ", "/d", `conhost.exe --headless "${node}" "${script}" --servicio`, "/f"]],
];

const callado = (cmd, args) => spawnSync(cmd, args, { stdio: "ignore", windowsHide: true }).status === 0;
const pausa = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
/** Lo carga en launchd. bootout vuelve antes de que el anterior termine de cerrarse, y mientras tanto
 *  bootstrap falla: se insiste unos segundos. */
function cargar() {
  for (let i = 0; i < 20; i++) {
    if (callado("launchctl", ["bootstrap", dominio(), PLIST])) return true;
    pausa(500);
  }
  return false;
}
const dominio = () => `gui/${userInfo().uid}`;

function copiar() {
  const nueva = `${SERVICIO}.${process.pid}`;
  rmSync(nueva, { recursive: true, force: true });
  mkdirSync(nueva, { recursive: true, mode: 0o700 });
  cpSync(AQUI, join(nueva, "scripts"), { recursive: true });
  cpSync(join(AQUI, "..", "core", "scripts"), join(nueva, "core", "scripts"), { recursive: true });
  writeFileSync(join(nueva, "origen.json"), JSON.stringify({ root: AQUI }), { mode: 0o600 });
  writeFileSync(join(nueva, "arrancar.sh"), lanzador(), { mode: 0o700 });
  rmSync(SERVICIO, { recursive: true, force: true });
  renameSync(nueva, SERVICIO);
}

/** Lo arranca si no está corriendo. Con la persona adentro de su sesión, Mac lo hace solo al entrar. */
function arrancar() {
  if (process.platform === "win32") spawn(process.execPath, [SCRIPT, "--servicio"], { cwd: DIR, detached: true, stdio: "ignore", windowsHide: true }).unref();
  else if (!callado("launchctl", ["kickstart", `${dominio()}/${ETIQUETA}`])) cargar();
}
let yaArranque = false;

/** Deja la compu como lo pidió la persona. No hace nada si ya está así. Devuelve qué hizo. */
export function ponerServicio(activo) {
  if (!haySoporte()) return "sin soporte";
  if (!activo) {
    if (!instalado() && !existsSync(PLIST)) return "igual";
    rmSync(SERVICIO, { recursive: true, force: true });
    if (process.platform === "win32") callado("reg", ["delete", RUN, "/v", ETIQUETA, "/f"]);
    else {
      rmSync(PLIST, { force: true });
      // Último: si esto corre adentro del servicio, bootout lo termina acá.
      callado("launchctl", ["bootout", `${dominio()}/${ETIQUETA}`]);
    }
    return "sacado";
  }
  // El servicio no se copia a sí mismo: lo pone al día una sesión del plugin.
  if (esElServicio()) return "igual";
  if (instalado() && origen() === AQUI) {
    // Está puesto y quien pregunta es el despertador de una sesión: el servicio se había cerrado.
    if (!yaArranque) arrancar();
    yaArranque = true;
    return "igual";
  }
  copiar();
  if (process.platform === "win32") {
    for (const [cmd, args] of comandosWindows({ node: process.execPath, script: SCRIPT })) callado(cmd, args);
    arrancar();
  } else {
    const sh = join(SERVICIO, "arrancar.sh");
    mkdirSync(dirname(PLIST), { recursive: true });
    callado("launchctl", ["bootout", `${dominio()}/${ETIQUETA}`]);
    writeFileSync(PLIST, plist(sh), { mode: 0o644 });
    if (!cargar()) return "no arrancó";
  }
  return "puesto";
}

/** ¿El plugin ya no está? Entonces el servicio se saca solo: nadie lo va a poner al día ni a apagar. Sólo con
 *  la lista de plugins de Claude Code leída y sin One Brain adentro. */
export function pluginDesinstalado() {
  const lista = leer(join(process.env.CLAUDE_CONFIG_DIR || join(homedir(), ".claude"), "plugins", "installed_plugins.json"));
  return !!lista && lista.trim().startsWith("{") && !lista.includes("one-brain") && !existsSync(origen() ?? "");
}
