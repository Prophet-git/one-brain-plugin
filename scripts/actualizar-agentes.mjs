#!/usr/bin/env node
// SessionStart: pone al día lo que `npx "@prophet.lat/one-brain"` dejó para Codex, Cursor y Gemini
// (tarea 402be60d). El que decide es ~/.config/one-brain/actualizar.mjs, que deja el instalador: mira
// npm como mucho cada 6 horas y, si hay una versión más nueva, la instala suelta. Acá sólo se lo lanza
// suelto si existe (quien instaló sólo el plugin no lo tiene) y se vuelve enseguida: el arranque de
// Claude Code no lo espera. Es el único camino para Cursor, que no tiene un hook de arranque
// documentado. El plugin mismo se actualiza por el marketplace (enable-autoupdate.sh). Nunca imprime
// ni falla.
import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

try {
  const script = join(process.env.XDG_CONFIG_HOME || join(homedir(), ".config"), "one-brain", "actualizar.mjs");
  if (existsSync(script)) {
    // cwd fuera del proyecto abierto: un .npmrc del repo no tiene que tocar la actualización.
    const hijo = spawn(process.execPath, [script, "--para", "claude"], { detached: true, stdio: "ignore", windowsHide: true, cwd: dirname(script) });
    hijo.on("error", () => {});
    hijo.unref();
  }
} catch {}
