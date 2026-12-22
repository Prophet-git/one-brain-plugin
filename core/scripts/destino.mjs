// A dónde va una llave, para lo que corre en Node: la gemela de ob_destino_de_llave (state-dir.sh, donde
// está la regla). La usan los comandos de proyecto, el despertador y el headersHelper; `ob` lleva este
// bloque adentro porque es un solo archivo sin dependencias, y el instalador una copia
// (`npm run ob:generar` escribe las dos). tests/llave-destino.test.ts corre las dos versiones.
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import * as cp from "node:child_process";

// <ob-destino>
const PRODUCCION = "https://onebrain.prophet.lat";

/** http(s)://host[:puerto] en minúsculas y sin barra final, o null. */
function urlLimpia(texto) {
  const t = String(texto || "").replace(/[ \t\r\n\uFEFF]/g, "").toLowerCase().replace(/\/+$/, "");
  return /^https?:\/\/[a-z0-9.-]+(:\d+)?$/.test(t) ? t : null;
}
const esLocal = (url) => /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(url);

/** La carpeta donde vive de verdad un archivo (que puede no existir todavía), siguiendo los enlaces. */
function carpetaReal(archivo) {
  try { return path.dirname(fs.realpathSync(archivo)); } catch { /* todavía no existe */ }
  try { return fs.realpathSync(path.dirname(archivo)); } catch { return null; }
}

/** ¿El archivo está versionado en un repo? Entonces no lo puso la persona en su configuración. */
function versionado(archivo) {
  let d = path.dirname(archivo);
  while (!fs.existsSync(path.join(d, ".git"))) {
    const arriba = path.dirname(d);
    if (arriba === d) return false;
    d = arriba;
  }
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
  const r = cp.spawnSync("git", ["-C", path.dirname(archivo), "ls-files", "--error-unmatch", "--", path.basename(archivo)],
    { env: { ...env, GIT_CONFIG_GLOBAL: os.devNull }, stdio: "ignore", windowsHide: true });
  return !!r.error || r.status === 0;
}

/** El servidor guardado con una llave: { url } o { motivo }. */
function servidorGuardado(archivo, env) {
  const suya = carpetaReal(archivo);
  let d = suya;
  while (d) {
    const f = path.join(d, "servidor");
    let texto = "";
    try { texto = fs.readFileSync(f, "utf8"); } catch { /* no está */ }
    if (texto) {
      const url = urlLimpia(texto.split("\n")[0]);
      if (!url) return { motivo: `no mando tu llave: no entiendo la dirección guardada en ${f}. Guardala de nuevo desde tu terminal: onebrain-token servidor <url>` };
      if (url !== PRODUCCION && versionado(f)) return { motivo: `no mando tu llave: ${f} viene de un repo, no de tu configuración.` };
      return { url };
    }
    if (!/[\\/]one-brain[\\/]/.test(d)) break;
    d = path.dirname(d);
  }
  // Una llave de otra carpeta que no dice su servidor, con uno propio guardado en la de siempre: puede
  // ser de cualquiera de los dos, y no se adivina.
  if (!/[\\/]one-brain[\\/]/.test(`${suya}/`)) {
    let siempre = "";
    try { siempre = fs.readFileSync(path.join(env.HOME || env.USERPROFILE || os.homedir(), ".config", "one-brain", "servidor"), "utf8"); } catch { /* no está */ }
    if (siempre && urlLimpia(siempre.split("\n")[0]) !== PRODUCCION) return { motivo: `no mando tu llave: la de ${archivo} no dice de qué servidor es. Decilo desde tu terminal: ONE_BRAIN_TOKEN_FILE=${archivo} onebrain-token servidor <url>` };
  }
  return { url: PRODUCCION };
}

/** Lo que del entorno de Node dejaría ver la llave en el camino, o null. Node lee estas variables al
 *  arrancar: no se pueden limpiar desde adentro, así que con ellas no se manda. */
function caminoInseguro(url, env) {
  if (url.startsWith("https:") && env.NODE_TLS_REJECT_UNAUTHORIZED === "0") return "NODE_TLS_REJECT_UNAUTHORIZED=0 apaga la verificación del servidor";
  if (url.startsWith("http:") && env.NODE_USE_ENV_PROXY === "1" && (env.HTTP_PROXY || env.http_proxy)) return "tu servidor es http y hay un proxy en el entorno";
  const ca = env.NODE_EXTRA_CA_CERTS;
  if (ca && url.startsWith("https:")) {
    const aca = path.resolve(env.OB_CWD || process.cwd());
    const enCasa = `${path.resolve(env.HOME || env.USERPROFILE || os.homedir())}${path.sep}`.startsWith(`${aca}${path.sep}`);
    // /proc y /dev pueden llevar de vuelta a la carpeta de trabajo.
    if (!path.isAbsolute(ca) || /^\/(proc|dev)\//.test(path.resolve(ca)) || (!enCasa && path.resolve(ca).startsWith(`${aca}${path.sep}`))) return "NODE_EXTRA_CA_CERTS sale de la carpeta de trabajo";
  }
  return null;
}

/** A dónde va la llave: { url } o { motivo } (una línea para la persona). `archivo` es el de la llave;
 *  `deVariable`, que la llave vino en una variable: ésa puede ir además a localhost; una guardada, no.
 *  `pedida` es la dirección que pide el entorno. */
function destinoDeLlave({ archivo, deVariable = false, env = process.env, pedida = env.ONE_BRAIN_URL }) {
  const guardado = servidorGuardado(archivo, env);
  if (guardado.motivo) return guardado;
  let url = guardado.url;
  if (pedida) {
    const p = urlLimpia(pedida);
    if (p !== url) {
      if (!deVariable || !p || (p !== PRODUCCION && !esLocal(p))) {
        return { motivo: `no mando tu llave: esta sesión apunta a ${p || "una dirección que no se entiende"} y tu llave es de ${url}. Si cambiaste de servidor, guardalo vos desde tu terminal: onebrain-token servidor <url>.${env.ONE_BRAIN_URL ? " Si no, sacá ONE_BRAIN_URL." : ""}` };
      }
      url = p;
    }
  }
  const camino = caminoInseguro(url, env);
  return camino ? { motivo: `no mando tu llave: ${camino}.` } : { url };
}

/** fetch para mandar una llave: una redirección es un error, no un segundo destino. */
const obFetch = (url, opciones = {}) => fetch(url, { ...opciones, redirect: "error" });
// </ob-destino>

export { PRODUCCION, destinoDeLlave, obFetch, urlLimpia };
