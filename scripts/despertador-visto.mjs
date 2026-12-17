#!/usr/bin/env node
// Hook PreToolUse del despertador, para toda herramienta y en segundo plano (no demora nada): anota que
// la sesión sigue viva. Hace falta sólo cuando no hay CLAUDE_PID (la sesión vale mientras sus hooks la
// vean, SIN_PID_VENCE_MS). Nunca frena: sale 0 callado.
import { readFileSync } from "node:fs";
import { llave, registrarSesion } from "./despertador-comun.mjs";

try {
  const h = JSON.parse(readFileSync(0, "utf8") || "{}");
  if (llave()) registrarSesion({ sesion: h.session_id, cwd: typeof h.cwd === "string" ? h.cwd : null });
} catch {}
process.exit(0);
