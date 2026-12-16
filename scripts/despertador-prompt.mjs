#!/usr/bin/env node
// Hook UserPromptSubmit del despertador (tarea 28cbd851): donde la sesión no tiene socket de mensajes
// (por ejemplo en Windows), el despertador deja los avisos en entrada/ y acá se suman al prompt que la
// persona acaba de escribir. Sin red: lo leído pasa a leidos/ y el despertador lo acusa. Nunca frena el
// prompt: ante cualquier error, sale 0 sin decir nada.
import { readdirSync, readFileSync, renameSync } from "node:fs";
import { join } from "node:path";
import { ENTRADA, LEIDOS, abrirAviso, carpetas, leerJson, llave, presupuestoPrompt, registrarSesion, sesionesVivas, tareaDeCarpeta } from "./despertador-comun.mjs";

/** La carpeta de la sesión que escribe (viene en el JSON del hook). */
function delHook() {
  try { return JSON.parse(readFileSync(0, "utf8") || "{}"); } catch { return {}; }
}

try {
  const hook = delHook();
  const cwd = typeof hook.cwd === "string" ? hook.cwd : process.cwd();
  // La sesión empieza un turno: el despertador no le escribe encima. También anota las sesiones que se
  // abrieron antes de actualizar el plugin (no pasaron por el SessionStart nuevo).
  if (llave()) { try { registrarSesion({ sesion: hook.session_id, cwd, ocupada: true }); } catch {} }
  const mia = tareaDeCarpeta(cwd);
  // Las tareas que trabaja alguna otra sesión abierta: su aviso es para ella, no para ésta.
  let deOtras = null;
  const deOtra = (tarea) => {
    deOtras ??= new Set(sesionesVivas().filter((s) => s.cwd && s.cwd !== cwd).map((s) => tareaDeCarpeta(s.cwd)).filter(Boolean));
    return deOtras.has(String(tarea).toLowerCase());
  };
  let nombres = [];
  try { nombres = readdirSync(ENTRADA).filter((n) => n.endsWith(".json")).sort(); } catch {}
  const textos = [];
  if (nombres.length) carpetas();
  // Los de esta sesión, en orden. El tope (presupuestoPrompt) decide cuántos entran en este prompt:
  // los demás se quedan en entrada/ para el próximo.
  const candidatos = [];
  for (const n of nombres) {
    const a = leerJson(join(ENTRADA, n));
    // Un aviso de una tarea va a la sesión que la trabaja. Una sesión atada a OTRA tarea (un trabajador
    // con su encargo) no toma avisos ajenos; los demás van a la próxima sesión libre que escriba.
    const suya = a?.tarea_id && String(a.tarea_id).toLowerCase() === mia;
    if (!suya && (mia || (a?.tarea_id && deOtra(a.tarea_id)))) continue;
    candidatos.push({ ...a, archivo: n });
  }
  const { entran, quedan } = presupuestoPrompt(candidatos.filter((a) => a?.texto));
  let esperan = quedan;
  for (const a of entran) {
    // Primero se mueve y después se cuenta: si otra sesión lo tomó en el medio, no sale dos veces.
    try { renameSync(join(ENTRADA, a.archivo), join(LEIDOS, a.archivo)); } catch { continue; }
    textos.push(a.texto);
    // La guardia nunca le cuesta la entrega a un aviso.
    try { abrirAviso(hook.session_id, a.id, "prompt"); } catch {}
  }
  // Un aviso sin texto no se muestra: se pasa a leídos para que se acuse y no vuelva.
  for (const a of candidatos.filter((x) => !x?.texto)) { try { renameSync(join(ENTRADA, a.archivo), join(LEIDOS, a.archivo)); } catch {} }
  if (textos.length) {
    const cola = esperan > 0 ? `\n\n(+${esperan} avisos más esperando: llegan con tu próximo mensaje.)` : "";
    process.stdout.write(JSON.stringify({
      hookSpecificOutput: { hookEventName: "UserPromptSubmit", additionalContext: `Llegó mientras no mirabas (One Brain):\n\n${textos.join("\n\n---\n\n")}${cola}` },
    }));
  }
} catch {}
process.exit(0);
