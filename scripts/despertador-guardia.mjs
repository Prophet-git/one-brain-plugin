#!/usr/bin/env node
// Hook PreToolUse del despertador: la guardia (opción B, decidida con Chief el 10-dic-2026; portada de
// grok-puente, mac/hooks/guardia.mjs). Un aviso de One Brain entra a la sesión como un turno de la
// persona, y en bypass se ejecuta sin preguntar. Mientras esta sesión tenga un aviso abierto (hasta que
// termine el turno), lo que commitea, pushea, borra, deploya o le escribe a un tercero pide el OK de la
// persona en la terminal, aunque la sesión esté en bypass. Sin aviso abierto no hace nada.
// Nunca frena por un error propio: ante cualquier falla, sale 0 sin decir nada (y no pide OK).
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { avisoAbierto } from "./despertador-comun.mjs";

const COMANDO_RIESGOSO = [
  // git con opciones globales en el medio (-C dir, -c clave=valor, --no-pager).
  /\bgit\s+(?:-{1,2}[\w-]+(?:[=\s]\S+)?\s+)*(push|commit|merge|rebase|tag)\b/, /\bgit\s+reset\s+--hard\b/, /\bgh\s+(pr\s+merge|release|repo\s+delete)\b/,
  /\brm\s+(-\w*[rf]\w*\s+)/, /\bvercel\b.*(--prod|deploy|promote|rm\b)/,
  // deploy como comando (./deploy.sh, scripts/deploy, npm run deploy), no como palabra en un nombre de archivo
  /(^|[;&|]\s*)(\S*\/)?deploy(\.sh)?(\s|$)/, /\b(npm|pnpm|bun|yarn)\s+(run\s+)?deploy\b/, /\bnpm\s+publish\b/,
  /\bsupabase\s+db\s+(push|reset)\b/, /\bdocker\s+(compose\s+)?(rm|down|system\s+prune)\b/,
  /\bssh\s/, /\bcurl\b.*(-X\s*|--request\s+)(POST|PUT|PATCH|DELETE)\b/i,
  // curl o wget que mandan datos: escriben a un tercero.
  /\bcurl\b.*\s(-d|--data[\w-]*|-F|--form|-T|--upload-file)\b/, /\bwget\b.*--(post|body)-(data|file)\b/,
  /\b(drop\s+(table|schema|database|function|view|index)|truncate\s+(table\s+)?\w|delete\s+from)\b/i,
  // PowerShell (Windows sin Git Bash): borrar e invocar la web.
  /\b(Remove-Item|rd|rmdir|del)\b.*(-Recurse|-Force|\/s|\/q)/i, /\bInvoke-(WebRequest|RestMethod)\b.*-Method\s+(Post|Put|Patch|Delete)\b/i,
];
// Una tool MCP pide OK salvo que sólo lea: la lista de lo riesgoso nunca está completa (comprar,
// facturar, aprobar, subir...), la de lo que lee sí. Se mira el nombre sin el servidor.
const TOOL_SOLO_LEE = /^(get|list|read|search|query|fetch|find|describe|view|inspect|count|check|ver|consultar|leer|medir|pendientes|brain_\w+)([_-]|$)/i;
// brain_*: escriben en la memoria del propio equipo y se deshacen (supersedes, mover la tarea). Es lo
// que el aviso le pide al agente: contestar en One Brain. Preguntar ahí sólo entrenaría a aceptar sin leer.

export function esRiesgoso(entrada) {
  const herramienta = entrada?.tool_name ?? "";
  if (herramienta === "Bash" || herramienta === "PowerShell") return COMANDO_RIESGOSO.some((r) => r.test(entrada.tool_input?.command ?? ""));
  if (herramienta.startsWith("mcp__")) return !TOOL_SOLO_LEE.test(herramienta.split("__").slice(2).join("__"));
  return false;
}

export function decidir(entrada) {
  if (!avisoAbierto(entrada?.session_id)) return null;
  if (!esRiesgoso(entrada)) return null;
  return {
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "ask",
      permissionDecisionReason: "Esto viene de un aviso de One Brain que llegó solo a esta sesión: necesita tu OK.",
    },
  };
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  try {
    const r = decidir(JSON.parse(readFileSync(0, "utf8") || "{}"));
    if (r) process.stdout.write(JSON.stringify(r));
  } catch {}
  process.exit(0);
}
