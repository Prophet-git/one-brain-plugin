#!/usr/bin/env node
// Hook PreToolUse del despertador, para toda herramienta y en segundo plano (no demora nada): la sesión
// sigue en su turno. Refresca la marca de ocupada del registro, así un turno de más de 10 min no se da
// por libre y el despertador no le escribe encima. Nunca frena: sale 0 callado.
import { readFileSync } from "node:fs";
import { llave, registrarSesion } from "./despertador-comun.mjs";

try {
  const h = JSON.parse(readFileSync(0, "utf8") || "{}");
  if (llave()) registrarSesion({ sesion: h.session_id, cwd: typeof h.cwd === "string" ? h.cwd : null, ocupada: true });
} catch {}
process.exit(0);
