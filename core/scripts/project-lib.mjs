// Lógica pura de los comandos de proyecto (dejar / retomar). Vive aparte de los ejecutables
// para poder testearla: mezclar un archivo de entorno ajeno y decidir si una credencial está
// vencida son justo las cosas que no se pueden "probar a mano" sin arriesgar el .env de alguien.

import { execFileSync } from "node:child_process";
import { existsSync } from "node:fs";
import { dirname, join } from "node:path";

/** El archivo del token de ESTA sesión, con la MISMA regla que el shell (`ob_token_file` en
 *  state-dir.sh): no se reescribe acá. Antes estos comandos leían siempre
 *  ~/.config/one-brain/token y, en un perfil o en otro cerebro, usaban la llave equivocada.
 *  state-dir.sh va como $0 del shell: así deduce el perfil por la ruta del paquete instalado,
 *  igual que cuando lo corre un hook. ONE_BRAIN_CONFIG_DIR queda como nombre viejo de
 *  ONE_BRAIN_STATE_DIR. */
export function tokenFile(env = process.env) {
  const sd = join(import.meta.dirname, "state-dir.sh");
  const e = { ...env };
  if (e.ONE_BRAIN_CONFIG_DIR && !e.ONE_BRAIN_STATE_DIR) e.ONE_BRAIN_STATE_DIR = e.ONE_BRAIN_CONFIG_DIR;
  return execFileSync("sh", ["-c", '. "$0"; ob_token_file', sd], { env: e, encoding: "utf8" }).trim();
}


/** En qué programa corre esta copia del core: "codex" | "claude".
 *
 *  Gemela de `ob_host` en capture-lib.sh, con el mismo criterio: se mira el manifest del
 *  paquete que contiene a este archivo, subiendo por los padres. El core es uno solo y se
 *  vendoriza adentro de cada paquete, así que un mensaje suyo no puede nombrar el comando de
 *  un programa: el mismo texto lo leen los dos. */
export function host(desde = import.meta.dirname) {
  let d = desde;
  for (;;) {
    if (existsSync(join(d, ".codex-plugin"))) return "codex";
    if (existsSync(join(d, ".claude-plugin"))) return "claude";
    const padre = dirname(d);
    if (padre === d) break;
    d = padre;
  }
  return "claude";
}

/** Cómo se le dice a la persona que use una skill de One Brain, en SU programa. En Claude Code
 *  hay slash commands; en Codex no existen y mandar a tipear una deja a la persona probando
 *  algo que el programa ignora. */
export function skillCmd(skill) {
  return host() === "codex" ? `la skill one-brain:${skill}` : `/one-brain:${skill}`; // ob:forma-claude
}

/** Mezcla variables nuevas dentro del contenido de un .env EXISTENTE.
 *
 *  Nunca pisa el archivo entero: reemplaza la línea de cada variable que ya estaba y agrega al
 *  final las que faltan. El archivo de la otra persona puede tener cosas suyas (puertos, flags,
 *  credenciales de otro servicio) que no están en el cerebro y que se perderían con un
 *  sobrescribir. Conserva comentarios, orden y líneas en blanco.
 *
 *  Devuelve { contenido, agregadas, reemplazadas, sinCambio }. */
export function mergeEnv(actual, vars) {
  const lineas = actual === "" ? [] : actual.replace(/\n$/, "").split("\n");
  const agregadas = [];
  const reemplazadas = [];
  const sinCambio = [];
  const pendientes = new Map(Object.entries(vars));

  const salida = lineas.map((linea) => {
    // Solo tocamos asignaciones reales: un comentario que MENCIONA la variable no es la variable.
    const m = /^(\s*)([A-Za-z_][A-Za-z0-9_]*)(\s*=)(.*)$/.exec(linea);
    if (!m) return linea;
    const clave = m[2];
    if (!pendientes.has(clave)) return linea;
    const valorNuevo = pendientes.get(clave);
    pendientes.delete(clave);
    const valorViejo = m[4].trim().replace(/^["']|["']$/g, "");
    if (valorViejo === valorNuevo) {
      sinCambio.push(clave);
      return linea;
    }
    reemplazadas.push(clave);
    return `${m[1]}${clave}=${valorNuevo}`;
  });

  for (const [clave, valor] of pendientes) {
    salida.push(`${clave}=${valor}`);
    agregadas.push(clave);
  }

  const contenido = salida.length ? salida.join("\n") + "\n" : "";
  return { contenido, agregadas, reemplazadas, sinCambio };
}

/** Extrae los NOMBRES de las variables de un .env. Se usa para mostrar qué se va a subir sin
 *  imprimir un solo valor: la confirmación es por nombre, nunca por contenido. */
export function nombresDeEnv(contenido) {
  return (contenido || "").split("\n")
    .map((l) => /^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=/.exec(l))
    .filter(Boolean)
    .map((m) => m[1]);
}

/** Lee las variables de un .env como objeto (para subirlas). */
export function leerEnv(contenido) {
  const out = {};
  for (const linea of (contenido || "").split("\n")) {
    const m = /^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$/.exec(linea);
    if (!m) continue;
    out[m[1]] = m[2].trim().replace(/^["']|["']$/g, "");
  }
  return out;
}

/** ¿Esta credencial está vieja? Devuelve los días, o null si no hay fecha.
 *
 *  Sirve para avisar ANTES de que la persona pierda media hora peleando contra un token que
 *  venció hace dos meses. No bloquea nada: avisa. */
export function diasDesde(iso, ahora = new Date()) {
  if (!iso) return null;
  const t = Date.parse(iso);
  if (Number.isNaN(t)) return null;
  return Math.floor((ahora.getTime() - t) / 86400000);
}

/** ¿El destino queda tapado por .gitignore? Chequeo textual a propósito: no queremos depender
 *  de que `git` esté disponible ni de correr un comando por archivo. Cubre el patrón exacto,
 *  el archivo suelto y el directorio con barra. */
export function estaIgnorado(gitignore, destino) {
  if (!destino.startsWith(".") && !destino.includes("/")) return false;
  const base = destino.replace(/^\.\//, "");
  const patrones = (gitignore || "").split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#"));
  return patrones.some((p) => {
    const limpio = p.replace(/^\//, "").replace(/\/$/, "");
    if (limpio === base) return true;
    if (base.startsWith(limpio + "/")) return true;
    // .env* cubre .env.local
    if (limpio.endsWith("*") && base.startsWith(limpio.slice(0, -1))) return true;
    return false;
  });
}

/** El mismo repo escrito siempre igual, para comparar con dónde estoy parado: sin protocolo, usuario,
 *  clave, puerto ni .git. Es normalizarRepoUrl del servidor (el porqué de cada paso está ahí);
 *  tests/arranque-privado.test.ts pasa la misma tabla por las dos. */
export function normalizarRepo(url) {
  if (!url) return null;
  return url.trim().toLowerCase().replace(/^git\+/, "")
    .replace(/^((?:https?|ssh|git):\/\/(?:[^/]*@)?[^/:@]+):\d+(?=\/|$)/, "$1")
    .replace(/^(?:https?|ssh|git):\/\//, "").replace(/^[^/]*@/, "").replace(/^www\.(?=github\.com[/:])/, "")
    .replace(/^([^/:]+)[/:]+/, "$1/")
    .replace(/\/+$/, "").replace(/\.git$/, "").replace(/\/+$/, "");
}

/** La URL sin la clave: en https sale todo lo de antes de la `@`; en ssh queda el usuario, que es parte
 *  de la dirección, y sale la contraseña. */
function sinCredenciales(url) {
  return url
    .replace(/^((?:git\+)?[a-z]+:\/\/)([^/]*)@/i, (_, esquema, quien) => esquema + (/ssh/i.test(esquema) ? `${quien.split(":")[0]}@` : ""))
    .replace(/^([^/\s]*)@(?=([^/:\s]+)([:/]))/, (todo, quien, _host, sigue) => (sigue === ":" && !quien.includes(":") ? todo : ""))
    .replace(/^(?=(?:github\.com|gitlab\.com|bitbucket\.org)\/)/i, "https://");
}

/** Las formas de escribir un repo que se conocen: https, git, ssh y la corta de ssh, sin query, sin
 *  prefijo `algo::` y sin una `@` que no sea la del usuario de ssh. */
const FORMA_CONOCIDA = /^(?:(?:git\+)?(?:https?|git):\/\/[^\s@?#]+|(?:git\+)?ssh:\/\/(?:[^\s@:/?#]+@)?[^\s@?#]+|(?:[^\s@:/\\?#]+@)?[^\s@:/\\?#]{2,}:(?!:|\/\/|\\)[^\s@?#]+)$/i;

/** El remoto tal como puede salir de la máquina, sin la clave. null si no es una forma conocida: una ruta
 *  de esta máquina, o `gcrypt::https://ana:clave@…`, donde no se sabe qué es una clave. Es
 *  repoParaGuardar del servidor. */
export function repoParaCompartir(url) {
  const limpia = sinCredenciales((url || "").trim());
  return FORMA_CONOCIDA.test(limpia) ? limpia : null;
}

/** Desde dónde se bajaron las claves, para el rastro que ve el team: el repo sólo si es el del proyecto.
 *  Si es otro se dice que es otro, que es la alarma, pero no cuál. Si el proyecto no tiene repo cargado
 *  no hay con qué comparar, y eso no es una alarma. */
export function origenDeBajada(repoPerfil, repoLocal) {
  if (!repoLocal) return "una carpeta sin repo";
  const mismo = mismoRepo(repoPerfil, repoLocal);
  if (mismo === null) return "un repo sin comparar (el proyecto no tiene uno cargado)";
  return mismo ? repoParaCompartir(repoLocal) || "el repo del proyecto" : "otro repo";
}

/** El repo para decidir si se escriben credenciales. normalizarRepo junta de más fuera de los hosts donde
 *  se sabe que el usuario, el puerto y la barra no cambian el repo: en un servidor propio, `ana@srv:app` y
 *  `beto@srv:app` son dos carpetas. Ahí sólo se iguala la clave de la URL, `git@` con https y el .git. */
function paraDecidir(url) {
  const n = normalizarRepo(url);
  if (!n || /^(?:github\.com|gitlab\.com|bitbucket\.org)\//.test(n)) return n;
  const u = url.trim();
  return (/^[a-z+]+:\/\//i.test(u) ? sinCredenciales(u) : u).toLowerCase()
    .replace(/^git@([^:]+):/, "https://$1/").replace(/\.git$/, "").replace(/\/$/, "");
}

/** ¿El repo donde estoy parado es el del proyecto que estoy pidiendo?
 *  Es la defensa contra una inyección en el repo del cliente A que pida las credenciales de B:
 *  si no coinciden, el comando exige una confirmación aparte. Por eso, ante la duda es otro. */
export function mismoRepo(repoPerfil, repoLocal) {
  const a = paraDecidir(repoPerfil);
  const b = paraDecidir(repoLocal);
  if (!a || !b) return null; // no se puede saber
  return a === b;
}

/** Lee las opciones de onebrain-project-push.
 *
 *  Existe como función pura, y con tests, porque la versión anterior parseaba a mano con un
 *  `args.find` que se confundía con el valor de la opción anterior — y ahora hay tres opciones
 *  más donde equivocarse. Que el nombre del proyecto salga mal no es cosmético: sube el perfil
 *  y las credenciales al proyecto equivocado. */
export function parsearArgsPush(argv) {
  const conValor = { "--dir": "dir", "--descripcion": "descripcion", "--prod": "prod", "--roadmap-file": "roadmapFile" };
  const opciones = { dir: null, descripcion: null, prod: null, roadmapFile: null, env: [], excluir: [], igualCrear: false };
  const sueltos = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (conValor[a]) { opciones[conValor[a]] = argv[++i] ?? null; continue; }
    if (a === "--igual-crear") { opciones.igualCrear = true; continue; }
    if (a === "--env") { const v = argv[++i]; if (v) opciones.env.push(v); continue; }
    if (a === "--excluir") {
      const v = argv[++i] ?? "";
      opciones.excluir.push(...v.split(",").map((s) => s.trim()).filter(Boolean));
      continue;
    }
    // Una opción que no conocemos se ignora en vez de tomarse como el nombre del proyecto.
    if (a.startsWith("--")) continue;
    sueltos.push(a);
  }
  return { proyecto: sueltos[0] ?? null, ...opciones };
}

/** El primer párrafo de prosa del README, para PROPONER la descripción del proyecto.
 *
 *  Es una propuesta, no un dato: la persona la ve en el resumen antes de confirmar la subida y
 *  la corrige con --descripcion. Se saltean el título, las insignias, el HTML y las citas —
 *  lo que queda es la frase que alguien ya escribió explicando qué es esto, que casi siempre
 *  es mejor que la que se escribiría a las apuradas al final del día. */
export function descripcionDeReadme(contenido, tope = 300) {
  const parrafo = [];
  for (const cruda of (contenido || "").split("\n")) {
    const l = cruda.trim();
    if (!l) { if (parrafo.length) break; continue; }
    if (/^[#<>[!]/.test(l)) { if (parrafo.length) break; continue; }
    parrafo.push(l);
  }
  const texto = parrafo.join(" ").replace(/\s+/g, " ").trim();
  if (!texto) return null;
  return texto.length > tope ? texto.slice(0, tope).trimEnd() + "…" : texto;
}

/** Los dos campos de descripción que viajan al server, separando el DATO de la PROPUESTA.
 *
 *  Antes viajaba uno solo: `descripcion: opts.descripcion || descripcionPropuesta(dir)`. Como la
 *  propuesta del README siempre sale con valor, la corrida rutinaria del push —la de "actualizá
 *  el repo", sin --descripcion— le pisaba a la descripción escrita a mano la primera línea del
 *  README. La descripción es el campo titular de la tab Proyectos: es lo único que le permite a
 *  alguien que no programa saber qué es cada proyecto.
 *
 *  Separados, el server sabe cuál es cuál: `descripcion` se guarda siempre, `descripcion_propuesta`
 *  sólo si el proyecto todavía no tiene ninguna (ver upsertProjectProfile). Para CORREGIR una
 *  descripción cargada hay que pasar --descripcion, que es exactamente el acto deliberado que
 *  antes ocurría solo. */
export function camposDeDescripcion(explicita, propuesta) {
  const escrita = (explicita || "").trim();
  if (escrita) return { descripcion: escrita, descripcion_propuesta: null };
  return { descripcion: null, descripcion_propuesta: propuesta || null };
}
