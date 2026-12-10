#!/usr/bin/env node
// Hook Stop del despertador: el turno que abrió un aviso de One Brain terminó, así que la guardia deja de
// pedir OK en esta sesión (como el hook stop de grok-puente). Nunca frena: sale 0 callado.
import { readFileSync } from "node:fs";
import { cerrarTurno } from "./despertador-comun.mjs";

try {
  const h = JSON.parse(readFileSync(0, "utf8") || "{}");
  cerrarTurno(h.session_id, typeof h.transcript_path === "string" ? h.transcript_path : null);
} catch {}
process.exit(0);
