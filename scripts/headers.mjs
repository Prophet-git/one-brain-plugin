#!/usr/bin/env node
// headersHelper de One Brain para Claude Code (plugin/.mcp.json), el mismo en Mac, Linux y Windows.
//
// Por qué node y no headers.sh directo: en Windows Claude Code no ejecutaba el .sh como helper (los
// pedidos al MCP llegaban sin Authorization y caía al login por OAuth; el .sh corrido a mano con bash
// devolvía la llave bien; PR #208, 10-dic-2026). node siempre está: el instalador corre con npx.
//
// La lógica sigue siendo UNA, la de headers.sh (perfiles, el cerebro de la carpeta, la herencia de la
// llave): acá sólo se elige con qué shell correrlo. En Windows es el bash de Git, el mismo que busca
// Claude Code. Sin bash (Windows sin Git), se manda la llave de siempre sólo si la máquina tiene un
// solo cerebro: el de la carpeta (.onebrain) necesita el shell, y mandar la del cerebro equivocado es
// peor que no mandar ninguna.
//
// Si node no está en el PATH (una Mac con node de nvm y la app abierta desde el Dock), .mcp.json cae
// a `sh headers.sh`, como antes.
//
// Sale siempre con 0 y un JSON en stdout ({} si no hay llave); el motivo va a stderr.
import { spawnSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { PRODUCCION, destinoDeLlave } from "../core/scripts/destino.mjs";

const AQUI = dirname(fileURLToPath(import.meta.url));
// Con barras normales: en Git Bash `dirname` no corta en "\\" y headers.sh no encontraría su core/.
const SCRIPT = join(AQUI, "headers.sh").replaceAll("\\", "/");
const WINDOWS = process.platform === "win32";

/** El shell para headers.sh: sh fuera de Windows; en Windows, el bash.exe de Git (o null). */
function shell() {
  if (process.env.ONEBRAIN_HEADERS_SIN_BASH === "1") return null; // los tests: Windows sin Git
  if (!WINDOWS) return "sh";
  const candidatos = [
    process.env.CLAUDE_CODE_GIT_BASH_PATH,
    join(process.env.ProgramFiles ?? "C:\\Program Files", "Git", "bin", "bash.exe"),
    join(process.env["ProgramFiles(x86)"] ?? "C:\\Program Files (x86)", "Git", "bin", "bash.exe"),
    process.env.LOCALAPPDATA && join(process.env.LOCALAPPDATA, "Programs", "Git", "bin", "bash.exe"),
  ];
  for (const c of candidatos) if (c && existsSync(c)) return c;
  // git.exe del PATH: <Git>\cmd\git.exe → <Git>\bin\bash.exe
  const w = spawnSync("where", ["git"], { encoding: "utf8", windowsHide: true });
  const git = (w.stdout ?? "").split(/\r?\n/)[0]?.trim();
  if (git) {
    const bash = join(dirname(dirname(git)), "bin", "bash.exe");
    if (existsSync(bash)) return bash;
  }
  return null;
}

/** El proceso de Claude Code, subiendo desde este (node → el shell del helper → claude). headers.sh
 *  saca de ahí la carpeta de la sesión (ob_cwd_de_sesion): su padre ahora es node, no Claude Code. */
function pidDeClaude() {
  if (WINDOWS) return undefined; // ps de Git Bash no ve los procesos de Windows; queda la sesión anotada
  let pid = process.ppid;
  for (let i = 0; i < 4 && pid > 1; i++) {
    const r = spawnSync("ps", ["-o", "ppid=,comm=", "-p", String(pid)], { encoding: "utf8" });
    const m = (r.stdout ?? "").trim().match(/^(\d+)\s+(.*)$/);
    if (!m) return undefined;
    if (/claude/i.test(m[2].split("/").pop() ?? "")) return String(pid);
    pid = Number(m[1]);
  }
  return undefined;
}

/** ¿La máquina tiene más de un cerebro (otro team, otro perfil)? Sin shell no se puede elegir bien. */
function variosCerebros(raiz) {
  return existsSync(join(raiz, "cerebros")) || existsSync(join(raiz, "perfiles"));
}

/** Sin shell: la llave de ~/.config/one-brain/token (o ONE_BRAIN_TOKEN), limpia como en headers.sh. */
function sinShell() {
  const limpiar = (t) => t.replace(/[\s\0\uFEFF\uFFFE]/g, "");
  let token = "";
  const raiz = join(process.env.HOME || process.env.USERPROFILE || homedir(), ".config", "one-brain");
  if (!process.env.ONE_BRAIN_TOKEN_FILE && variosCerebros(raiz)) {
    process.stderr.write("one-brain: esta máquina tiene más de un cerebro y sin Git Bash no puedo saber cuál es el de esta carpeta. Instalá Git para Windows (https://git-scm.com/downloads/win).\n");
    return "{}";
  }
  const archivo = process.env.ONE_BRAIN_TOKEN_FILE || join(raiz, "token");
  try {
    const crudo = readFileSync(archivo);
    // UTF-16 (PowerShell 5.1): se lee como tal; si no, UTF-8.
    const texto = crudo[0] === 0xff && crudo[1] === 0xfe ? crudo.toString("utf16le")
      : crudo[0] === 0xfe && crudo[1] === 0xff ? Buffer.from(crudo).swap16().toString("utf16le")
      : crudo.toString("utf8");
    token = limpiar(texto);
  } catch {}
  const deVariable = !token;
  if (!token && process.env.ONE_BRAIN_TOKEN) token = limpiar(process.env.ONE_BRAIN_TOKEN);
  if (token && !/^[A-Za-z0-9_-]+$/.test(token)) {
    process.stderr.write("one-brain: el token tiene caracteres inválidos después de limpiarlo (¿archivo corrupto o mal codificado?). Corré /one-brain:connect <token>.\n");
    token = "";
  }
  if (token) {
    // Como en headers.sh: la dirección a la que va esta conexión, y además ONE_BRAIN_URL.
    const pedida = (process.env.CLAUDE_CODE_MCP_SERVER_URL || process.env.ONE_BRAIN_URL || PRODUCCION).replace(/\/api\/mcp$/, "");
    const d = [pedida, process.env.ONE_BRAIN_URL].map((p) => destinoDeLlave({ archivo: deVariable ? join(raiz, "token") : archivo, deVariable, pedida: p })).find((x) => x.motivo);
    if (d) {
      process.stderr.write(`one-brain: ${d.motivo}\n`);
      return "{}";
    }
  }
  if (!token) {
    process.stderr.write("one-brain: sin token. Corré /one-brain:connect <token>.\n");
    return "{}";
  }
  return JSON.stringify({ Authorization: `Bearer ${token}`, "x-onebrain-client": "claude-code" });
}

const sh = shell();
let salida = "";
if (sh) {
  // Claude Code le da 10 s al helper: headers.sh tarda decenas de ms, el tope es por las dudas.
  const claude = process.env.CLAUDE_PID || pidDeClaude();
  const env = claude ? { ...process.env, CLAUDE_PID: claude } : process.env;
  const r = spawnSync(sh, [SCRIPT], { encoding: "utf8", stdio: ["ignore", "pipe", "inherit"], timeout: 8000, windowsHide: true, env });
  salida = r.status === 0 ? (r.stdout ?? "").trim() : "";
  // Si headers.sh falla, no se adivina la llave: sin cabeceras, como cuando el helper no corría.
  if (!salida.startsWith("{")) {
    process.stderr.write(`one-brain: headers.sh no respondió (${r.error?.message ?? `salió ${r.status}`}).\n`);
    salida = "{}";
  }
} else {
  salida = sinShell();
}
process.stdout.write(salida);
