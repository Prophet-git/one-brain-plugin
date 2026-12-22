"""Semana: junta las sesiones de Claude Code de esta Mac y las sube a One Brain.

Lee ~/.claude/projects (o $CLAUDE_CONFIG_DIR/projects), parte cada sesión en bloques de trabajo
(una pausa de más de 30 minutos corta el bloque, y también un cambio de proyecto) y sube a /api/semana/bloques sólo lo que cambió
desde la última corrida. También sube las muestras nuevas del % del plan que anota el statusline
en ~/.semana/plan.jsonl.

El proyecto NO se decide acá: cada bloque lleva señales crudas (los repos que tocó, las entidades
que nombró en brain_save) y el servidor lo resuelve al leer, con las entidades y fichas del
cerebro. Lo pesado (leer los logs) lo hace la Mac.

Port de ~/Code/semana/scripts/recolectar.py, el prototipo aprobado. Cada regla del parseo salió de
un bug real (respuestas repetidas por bloque, worktrees, tramos automáticos por origin.kind,
agentes de workflows); no simplificar sin mirar sus tests.

Compatible con Python 3.9 (el que trae macOS) y sin dependencias. Estado en ~/.onebrain/semana/.

Uso (lo lanza plugin/comandos/onebrain-semana-push):
  python3 recolectar.py            sube lo que cambió y dice en una línea qué subió
  python3 recolectar.py --aviso    una línea si Semana dejó de andar (arranque de sesión), o nada
  python3 recolectar.py --estado   la línea del doctor: semana|ok|... o semana|aviso|...
  python3 recolectar.py --seco     costo por modelo y por repo de todas las sesiones; no envía nada
"""
from __future__ import annotations

import fcntl
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from collections import Counter
from datetime import datetime
from pathlib import Path

HOME = Path.home()
CODE = HOME / "Code"
PAUSA_MS = 30 * 60 * 1000
# Un cambio de proyecto sin pausa parte el bloque sólo si dura al menos esto. Chief (cwd = vault) pasa
# de Lempriere a Alternativo a Clama-Lac en la misma sesión (29-oct-2026: un bloque de 10:17 a 15:18
# pintado entero de un solo proyecto), pero también mira de pasada otro repo ("fijate cómo lo hace
# X"): un pedido de menos de 10 minutos a otro repo es un toque, no un cambio de proyecto.
CAMBIO_MIN_MS = 10 * 60 * 1000
# El título de un tramo sale de lo que se pidió en él: corto, para que entre en el calendario.
TITULO_MAX = 80
# El servidor acepta hasta 500 por request. Un bloque con muchos subagentes pesa: 200 deja margen
# para no rozar el tope de tamaño de body de Vercel (4,5 MB).
LOTE = 200

# USD por millón de tokens, precio de API estándar (global, sin Batch). Fuente: página oficial de
# precios, https://platform.claude.com/docs/en/about-claude/pricing, revisada el 2026-11-18.
# Escritura de cache: 1,25x la entrada (5 min) y 2x (1 h). Lectura: propia por modelo (en Fable 5.x
# y Opus/Sonnet 5.5 es 0,025x o 0,05x la entrada, no el 0,1x de siempre). Un modelo que no está acá
# no vale $0 en silencio: se cuenta aparte (ver sin_precio). No sumar ids adivinados.
# "rapido": el modo rápido (usage.speed == "fast"), sólo en los modelos que lo tienen. Los
# multiplicadores de caché van encima del precio rápido (misma página, "Fast mode pricing").
PRECIOS = {
    "claude-fable-5-2": {"input": 8.00, "output": 40.00, "cache_read": 0.20, "rapido": {"input": 16.00, "output": 80.00}},
    "claude-fable-5-1": {"input": 10.00, "output": 50.00, "cache_read": 0.25},
    "claude-fable-5": {"input": 10.00, "output": 50.00, "cache_read": 1.00},
    "claude-opus-5-5": {"input": 4.00, "output": 20.00, "cache_read": 0.20, "rapido": {"input": 8.00, "output": 40.00}},
    "claude-opus-5": {"input": 5.00, "output": 25.00, "cache_read": 0.50, "rapido": {"input": 10.00, "output": 50.00}},
    "claude-opus-4-8": {"input": 5.00, "output": 25.00, "cache_read": 0.50, "rapido": {"input": 10.00, "output": 50.00}},
    "claude-opus-4-7": {"input": 5.00, "output": 25.00, "cache_read": 0.50},
    "claude-opus-4-6": {"input": 5.00, "output": 25.00, "cache_read": 0.50},
    "claude-sonnet-5-5": {"input": 2.00, "output": 10.00, "cache_read": 0.10},
    "claude-sonnet-5": {"input": 2.00, "output": 10.00, "cache_read": 0.20},
    "claude-sonnet-4-6": {"input": 3.00, "output": 15.00, "cache_read": 0.30},
    # Haiku 5.5 cobra por largo del prompt: un pedido con MÁS de 100.000 tokens de entrada (input +
    # caché leída + caché escrita) paga el tramo alto entero, aunque parte sea caché.
    "claude-haiku-5-5": {"input": 0.10, "output": 0.50, "cache_read": 0.01,
                         "largo": {"desde": 100_000, "input": 0.50, "output": 2.50, "cache_read": 0.05}},
    "claude-haiku-4-5": {"input": 1.00, "output": 5.00, "cache_read": 0.10},
}

RE_REPO = re.compile(r"(?:/Users/[^/\"\s]+/Code/|~/Code/)([A-Za-z0-9_.-]+)(?:/([A-Za-z0-9_.-]+))?")
CLAVES_TOKENS = ("input", "output", "cache_read", "cache_write_5m", "cache_write_1h")
VAULT = "vault"


class ErrorEnvio(Exception):
    """El servidor no recibió el lote (red, 5xx, token). Se reintenta en la próxima corrida.
    `codigo` es el HTTP ("000" sin respuesta): 401, 403 y 404 frenan las corridas (ver pausas)."""

    def __init__(self, mensaje, codigo=""):
        super().__init__(mensaje)
        self.codigo = codigo


class Rechazo(Exception):
    """El servidor rechazó el lote (400/413/422): el dato no le sirve. El mensaje es su motivo."""


def normalizar_modelo(m):
    if not m:
        return ""
    m = m.split("[")[0]
    return re.sub(r"-\d{8}$", "", m)


def normalizar_repo(nombre):
    nombre = nombre.rstrip(".")
    if nombre == "bats-second-brain":
        return VAULT
    return re.sub(r"-worktrees?$", "", nombre)


_RESUELTOS = {}


def resolver_repo(nombre, sub=None, code=None):
    """Lleva una ruta de ~/Code al repo real: un worktree cuenta como su repo base."""
    code = code or CODE
    nombre = nombre.rstrip(".")
    clave = (str(code), nombre, sub)
    if clave in _RESUELTOS:
        return _RESUELTOS[clave]
    d = None
    if sub and (code / nombre / sub).is_dir() and not (code / nombre / ".git").exists():
        d = code / nombre / sub
    elif (code / nombre).is_dir():
        d = code / nombre
    resultado = normalizar_repo(nombre)
    if d is not None:
        r = subprocess.run(["git", "-C", str(d), "rev-parse", "--path-format=absolute", "--git-common-dir"],
                           capture_output=True, text=True)
        if r.returncode == 0 and r.stdout.strip():
            comun = Path(r.stdout.strip())
            base = (comun.parent if comun.name == ".git" else comun).name
            # un worktree del vault es un proyecto propio (radar-compras-sdd), no "vault"
            resultado = normalizar_repo(base) if base != "bats-second-brain" or d == code / base else normalizar_repo(d.name)
    _RESUELTOS[clave] = resultado
    return resultado


def costo(modelo, tok, rapido=False):
    """USD de UN pedido (o de pedidos del mismo tramo): el tramo por largo sale de estos tokens."""
    entrada = sum(tok.get(k, 0) for k in CLAVES_TOKENS if k != "output")
    p = precio(modelo, rapido, entrada)
    if not p:
        return 0
    return (
        tok.get("input", 0) * p["input"]
        + tok.get("output", 0) * p["output"]
        + tok.get("cache_read", 0) * p["cache_read"]
        + tok.get("cache_write_5m", 0) * p["input"] * 1.25
        + tok.get("cache_write_1h", 0) * p["input"] * 2
    ) / 1_000_000


def precio(modelo, rapido=False, entrada=0):
    """Los precios por millón de UN pedido, o None si no hay. `entrada` son sus tokens de entrada
    (input + caché): elige el tramo de los modelos que cobran por largo. En modo rápido, la entrada
    y la salida rápidas y la caché escalada por el mismo factor que la entrada."""
    p = PRECIOS.get(normalizar_modelo(modelo))
    if p and p.get("largo") and entrada > p["largo"]["desde"]:
        p = p["largo"]
    if not p or not rapido:
        return p
    r = p.get("rapido")
    if not r:
        return None
    return {"input": r["input"], "output": r["output"], "cache_read": p["cache_read"] * r["input"] / p["input"]}


def clave_sin_precio(m):
    """El nombre con que un mensaje sin precio se cuenta aparte, o None si tiene precio."""
    if precio(m["modelo"], m.get("rapido", False)):
        return None
    return m["modelo"] + (" (rápido)" if m.get("rapido") else "")


def costo_de(m):
    return costo(m["modelo"], m["tokens"], m.get("rapido", False))


def total_tokens(tok):
    return sum(tok.get(k, 0) for k in CLAVES_TOKENS)


def sin_precio(s):
    """{modelo: tokens} de los mensajes de la sesión (y sus subagentes) cuyo modelo no está en
    PRECIOS. costo() les da 0; esto es lo que hace que un modelo nuevo se note en vez de abaratar."""
    faltan = Counter()
    for m in s["mensajes"]:
        if clave_sin_precio(m):
            faltan[clave_sin_precio(m)] += total_tokens(m["tokens"])
    for x in s["subagentes"]:
        faltan.update(x.get("_sin_precio") or {})
    return dict(faltan)


def desglosar(mensajes):
    """{modelo: {respuestas, tokens, costo}} de una lista de mensajes, cada uno con su precio."""
    d = {}
    for m in mensajes:
        x = d.setdefault(m["modelo"], {"respuestas": 0, "tokens": {k: 0 for k in CLAVES_TOKENS}, "costo": 0.0})
        x["respuestas"] += 1
        x["tokens"] = sumar(x["tokens"], m["tokens"])
        x["costo"] += costo_de(m)
    return d


def juntar_desgloses(*ds):
    salida = {}
    for d in ds:
        for modelo, x in d.items():
            y = salida.setdefault(modelo, {"respuestas": 0, "tokens": {k: 0 for k in CLAVES_TOKENS}, "costo": 0.0})
            y["respuestas"] += x["respuestas"]
            y["tokens"] = sumar(y["tokens"], x["tokens"])
            y["costo"] += x["costo"]
    return salida


def desglose(s):
    """Tokens y USD por modelo de la sesión, subagentes incluidos. Todavía no viaja al servidor:
    `modelos` del bloque es un conteo de respuestas (el panel lo lee así) y guardar tokens y costo
    por modelo pide una columna nueva en semana_bloques. Hoy lo usa `--seco`."""
    return juntar_desgloses(desglosar(s["mensajes"]), *(x.get("_desglose") or {} for x in s["subagentes"]))


def tokens_de(usage):
    cc = usage.get("cache_creation") or {}
    w1h = cc.get("ephemeral_1h_input_tokens", 0) or 0
    w5m = cc.get("ephemeral_5m_input_tokens")
    if w5m is None:
        w5m = (usage.get("cache_creation_input_tokens", 0) or 0) - w1h
    return {
        "input": usage.get("input_tokens", 0) or 0,
        "output": usage.get("output_tokens", 0) or 0,
        "cache_read": usage.get("cache_read_input_tokens", 0) or 0,
        "cache_write_5m": max(w5m or 0, 0),
        "cache_write_1h": w1h,
    }


def sumar(a, b):
    return {k: a.get(k, 0) + b.get(k, 0) for k in CLAVES_TOKENS}


def a_ms(ts):
    if not ts:
        return None
    try:
        return int(datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp() * 1000)
    except ValueError:
        return None


def texto_usuario(contenido):
    if isinstance(contenido, list):
        partes = [c.get("text", "") for c in contenido if isinstance(c, dict) and c.get("type") == "text"]
        contenido = " ".join(partes) if partes else None
    if not isinstance(contenido, str):
        return None
    t = contenido.strip()
    if not t or t.startswith("<") or t.startswith("Caveat:") or t.startswith("[Request interrupted"):
        return None
    return t[:400]


def leer_mensajes(path):
    """Devuelve (mensajes del asistente sin repetir, marcas de actividad, extra)."""
    por_id = {}
    actividad = []
    extra = {"titulo_ia": None, "titulo_custom": None, "primer_mensaje": None, "cwd": None, "entrypoint": None}
    with open(path, errors="replace") as f:
        for linea in f:
            try:
                d = json.loads(linea)
            except json.JSONDecodeError:
                continue
            if not isinstance(d, dict):
                continue
            t = d.get("type")
            if t == "ai-title":
                extra["titulo_ia"] = d.get("aiTitle") or extra["titulo_ia"]
            elif t == "custom-title":
                extra["titulo_custom"] = d.get("customTitle") or extra["titulo_custom"]
            if t not in ("user", "assistant"):
                continue
            ms = a_ms(d.get("timestamp"))
            if ms is None:
                continue
            extra["cwd"] = extra["cwd"] or d.get("cwd")
            extra["entrypoint"] = extra["entrypoint"] or d.get("entrypoint")
            if t == "user":
                if d.get("isMeta"):
                    continue
                txt = texto_usuario((d.get("message") or {}).get("content"))
                if txt:
                    actividad.append(ms)
                    extra["primer_mensaje"] = extra["primer_mensaje"] or txt
                    humano = (d.get("origin") or {}).get("kind", "human") == "human"
                    if humano:
                        extra.setdefault("humanos", []).append(ms)
                    # cada pedido abre un turno: es donde puede cambiar el proyecto (ver por_proyecto)
                    extra.setdefault("turnos", []).append((ms, txt, humano))
                continue
            m = d.get("message") or {}
            mid = m.get("id") or d.get("uuid")
            actividad.append(ms)
            repos = Counter()
            entidades = Counter()
            for b in m.get("content") or []:
                if isinstance(b, dict) and b.get("type") == "tool_use":
                    for nombre, sub in RE_REPO.findall(json.dumps(b.get("input"))):
                        repos[resolver_repo(nombre, sub or None)] += 1
                    if str(b.get("name", "")).endswith("brain_save"):
                        ents = (b.get("input") or {}).get("entities") or []
                        entidades.update(e for e in ents if isinstance(e, str))
            previo = por_id.get(mid)
            if previo:
                previo["repos"].update(repos)
                previo["entidades"].update(entidades)
                if m.get("usage"):
                    previo["tokens"] = tokens_de(m["usage"])
                    previo["rapido"] = m["usage"].get("speed") == "fast"
                continue
            por_id[mid] = {
                "ts": ms,
                "modelo": normalizar_modelo(m.get("model")),
                "tokens": tokens_de(m.get("usage") or {}),
                "rapido": (m.get("usage") or {}).get("speed") == "fast",
                "repos": repos,
                "entidades": entidades,
            }
    mensajes = sorted((x for x in por_id.values() if x["modelo"] and x["modelo"] != "<synthetic>"), key=lambda x: x["ts"])
    return mensajes, sorted(actividad), extra


def parsear_subagentes(path):
    carpeta = path.with_suffix("") / "subagents"
    if not carpeta.is_dir():
        return []
    subs = []
    for f in sorted(carpeta.rglob("agent-*.jsonl")):
        meta_p = f.with_suffix(".meta.json")
        try:
            meta = json.loads(meta_p.read_text()) if meta_p.exists() else {}
        except ValueError:
            meta = {}
        if "workflows" in f.relative_to(carpeta).parts and not meta.get("agentType"):
            meta["agentType"] = "workflow"
        mensajes, actividad, _ = leer_mensajes(f)
        if not actividad:
            continue
        tok = {k: 0 for k in CLAVES_TOKENS}
        modelos = Counter()
        repos_sub = Counter()
        faltan = Counter()
        c = 0.0
        for m in mensajes:
            repos_sub.update(m["repos"])
            if clave_sin_precio(m):
                faltan[clave_sin_precio(m)] += total_tokens(m["tokens"])
            tok = sumar(tok, m["tokens"])
            modelos[m["modelo"]] += 1
            c += costo_de(m)
        subs.append({
            "tipo": meta.get("agentType") or "general-purpose",
            "descripcion": meta.get("description") or "",
            "inicio": actividad[0],
            "fin": actividad[-1],
            "modelos": dict(modelos),
            "tokens": tok,
            "costo": round(c, 6),
            # no viaja: se suma a los repos del bloque, que es donde el servidor lo lee
            "_repos": repos_sub,
            "_sin_precio": dict(faltan),
            "_desglose": desglosar(mensajes),
        })
    return subs


def parsear_sesion(path):
    path = Path(path)
    mensajes, actividad, extra = leer_mensajes(path)
    return {
        "id": path.stem,
        "titulo": extra["titulo_custom"] or extra["titulo_ia"],
        "primer_mensaje": extra["primer_mensaje"],
        "cwd": extra["cwd"],
        # claude -p y el Agent SDK: rutinas que corren solas, no trabajo frente a la pantalla
        "automatica": extra["entrypoint"] == "sdk-cli",
        "humanos": extra.get("humanos", []),
        "turnos": sorted(extra.get("turnos", []), key=lambda t: t[0]),
        "mensajes": mensajes,
        "actividad": actividad,
        "subagentes": parsear_subagentes(path),
    }


RE_CEREBRO = re.compile(r"^[a-z0-9][a-z0-9_-]*$")


def cerebro_de_cwd(cwd, por_defecto, home=None):
    """A qué cerebro pertenece una sesión, por su carpeta: el .onebrain más cercano subiendo
    (sin llegar a la carpeta del usuario), con la misma lectura que state-dir.sh. Sin .onebrain,
    o si la carpeta ya no existe, el cerebro por defecto de la Mac."""
    if not cwd:
        return por_defecto
    home = Path(home or Path.home()).resolve()
    d = Path(cwd)
    while True:
        if d == home or d == d.parent:
            return por_defecto
        f = d / ".onebrain"
        if f.is_file():
            try:
                for linea in f.read_text(errors="replace").splitlines():
                    linea = linea.strip()
                    if linea.startswith("#"):
                        continue
                    if linea.startswith("cerebro") or linea.startswith("team"):
                        linea = linea.split(":", 1)[-1].strip()
                    if RE_CEREBRO.match(linea):
                        return linea
            except OSError:
                pass
            return por_defecto
        d = d.parent


def repo_de_cwd(cwd):
    if not cwd:
        return None
    m = RE_REPO.search(cwd)
    if not m:
        return None
    r = resolver_repo(m.group(1), m.group(2))
    return None if r == VAULT else r


def familia(repo):
    """Repos que son el mismo proyecto para partir: los worktrees sueltos de Orca
    (trama-web-deploy-wt) y los hermanos (clamalac-cerca, clamalac-sucursal) comparten la primera
    palabra. Sólo decide dónde cortar: el bloque manda los repos tal cual y el servidor resuelve."""
    palabra = re.split(r"[-_.]", repo)[0]
    return palabra if len(palabra) >= 3 else repo


def resumir(texto):
    t = " ".join(texto.split())
    if len(t) <= TITULO_MAX:
        return t
    return t[:TITULO_MAX].rsplit(" ", 1)[0] + "…"


def por_proyecto(s, ini, fin):
    """Parte un tramo sin pausas donde cambia el proyecto. Devuelve [(inicio, familia)], el primero
    en `ini`. Cada pedido (mensaje escrito) abre un turno; el turno es del repo que más tocó, y uno
    que no tocó ninguno ("y ahora?") sigue con el de antes. Turnos seguidos del mismo repo forman un
    tramo, y uno de menos de CAMBIO_MIN_MS se suma al anterior: un toque suelto no parte el bloque."""
    cortes = sorted({ini} | {t[0] for t in s.get("turnos", []) if ini < t[0] <= fin})
    tramos = []
    for k, c in enumerate(cortes):
        hasta = cortes[k + 1] if k + 1 < len(cortes) else fin + 1
        peso = Counter()
        for m in s["mensajes"]:
            if c <= m["ts"] < hasta:
                for repo, n in m["repos"].items():
                    if repo != VAULT:
                        peso[familia(repo)] += n
        fam = peso.most_common(1)[0][0] if peso else None
        if fam is None and tramos:
            continue  # sigue con el de antes
        if tramos and (tramos[-1][1] is None or tramos[-1][1] == fam):
            tramos[-1][1] = fam
            continue
        tramos.append([c, fam])

    def dura(j, lista):
        return (lista[j + 1][0] if j + 1 < len(lista) else fin) - lista[j][0]

    juntos = []
    for j, t in enumerate(tramos):
        if juntos and (dura(j, tramos) < CAMBIO_MIN_MS or juntos[-1][1] == t[1]):
            continue  # se suma al anterior
        juntos.append(list(t))
    # uno corto al principio va con el que sigue (no hay anterior al que sumarse)
    if len(juntos) > 1 and dura(0, juntos) < CAMBIO_MIN_MS:
        juntos[1][0] = ini
        juntos.pop(0)
    return [tuple(t) for t in juntos]


def bloques(s):
    """Los bloques de una sesión, con las señales crudas del contrato de /api/semana/bloques.

    Una pausa de más de PAUSA_MS corta un bloque; adentro de cada tramo, también un cambio de
    proyecto (por_proyecto). Los ids: `sesion#n` por pausa, como siempre, y `sesion#n.k` para el
    proyecto k > 0 de ese tramo. Así reenviar una sesión que antes era un solo bloque pisa el viejo
    con su primer proyecto y suma los otros: las horas no se duplican y no hace falta migrar."""
    if not s["actividad"]:
        return []
    pausas = [[s["actividad"][0], s["actividad"][0]]]
    for ms in s["actividad"][1:]:
        if ms - pausas[-1][1] > PAUSA_MS:
            pausas.append([ms, ms])
        else:
            pausas[-1][1] = ms
    partes = [(i, ini, fin, por_proyecto(s, ini, fin)) for i, (ini, fin) in enumerate(pausas)]
    # Una sesión que pasó por más de un proyecto se titula tramo por tramo: el título de la sesión
    # ("Agente enfocado en Lempriere") es lo que se pidió al abrirla, no lo que se hizo después.
    varios = len({f for *_, cortes in partes for _, f in cortes if f}) > 1
    cwd = repo_de_cwd(s["cwd"])
    salida = []
    for i, ini, fin, cortes in partes:
        for k, (desde, _) in enumerate(cortes):
            ultimo = k + 1 == len(cortes)
            hasta = fin if ultimo else cortes[k + 1][0]
            dentro = (lambda ms, d=desde, h=hasta, u=ultimo: d <= ms <= h if u else d <= ms < h)
            msjs = [m for m in s["mensajes"] if dentro(m["ts"])]
            # un subagente que arrancó al final del tramo puede seguir durante la pausa
            subs = [x for x in s["subagentes"] if desde <= x["inicio"] <= fin + PAUSA_MS] if ultimo else \
                [x for x in s["subagentes"] if dentro(x["inicio"])]
            repos = Counter()
            entidades = Counter()
            tok = {k2: 0 for k2 in CLAVES_TOKENS}
            modelos = Counter()
            c = 0.0
            for m in msjs:
                repos.update(m["repos"])
                entidades.update(m["entidades"])
                tok = sumar(tok, m["tokens"])
                modelos[m["modelo"]] += 1
                c += costo_de(m)
            for x in subs:
                tok = sumar(tok, x["tokens"])
                c += x["costo"]
                repos.update(x["_repos"])
            # el vault no dice nada: Bauti trabaja siempre desde ahí
            repos.pop(VAULT, None)
            if varios:
                turnos = [t for t in s.get("turnos", []) if dentro(t[0])]
                pedido = next((t[1] for t in turnos if t[2]), None) or next((t[1] for t in turnos), None)
                titulo = resumir(pedido) if pedido else (repos.most_common(1)[0][0] if repos else s["titulo"])
                primer = pedido
            else:
                titulo = s["titulo"]
                primer = s["primer_mensaje"] if i == 0 else None
            salida.append({
                "bloque_id": f"{s['id']}#{i}" + (f".{k}" if k else ""),
                "sesion": s["id"],
                # un tramo sin ningún mensaje escrito por una persona lo disparó un /loop, un cron o un aviso
                "automatica": s.get("automatica", False) or not any(dentro(h) for h in s.get("humanos", [])),
                "inicio": desde,
                "fin": max(hasta, desde + 60_000),
                "titulo": titulo,
                "primer_mensaje": primer,
                "modelos": dict(modelos),
                "tokens": tok,
                "costo": round(c, 4),
                "repos": dict(repos),
                "entidades": dict(entidades),
                "cwd_repo": cwd,
                "subagentes": [{k2: v for k2, v in x.items() if not k2.startswith("_")} for x in subs],
                "commits": [],
            })
    return salida


def email_git():
    try:
        return subprocess.run(["git", "config", "--global", "user.email"], capture_output=True, text=True).stdout.strip()
    except OSError:
        return ""


def commits(repo, ini, fin, email):
    """Los commits propios en ~/Code/<repo> durante el bloque (y diez minutos después)."""
    if not repo or repo == VAULT:
        return []  # el vault hace commit solo en cada cierre: no dice nada
    d = CODE / repo
    if not (d / ".git").exists():
        return []
    cmd = ["git", "-C", str(d), "log", "--all", f"--since=@{ini // 1000}", f"--until=@{fin // 1000 + 600}",
           "--format=%x1e%h%x09%s", "--name-only"]
    if email:
        cmd.insert(5, f"--author={email}")
    out = subprocess.run(cmd, capture_output=True, text=True).stdout
    salida = []
    for trozo in out.split("\x1e")[1:]:
        lineas = [l for l in trozo.strip().split("\n") if l]
        if not lineas:
            continue
        sha, _, msg = lineas[0].partition("\t")
        salida.append({"sha": sha, "mensaje": msg[:300], "archivos": len(lineas) - 1})
    return salida


def commits_de_repos(repos, ini, fin, email):
    """Los commits de todos los repos que tocó el bloque, sin repetir sha. Port de df3ff2e: el
    prototipo los buscaba en la carpeta del nombre del proyecto ("Lempriere"), que no existe."""
    vistos, salida = set(), []
    for nombre in repos:
        for c in commits(nombre, ini, fin, email):
            if c["sha"] not in vistos:
                vistos.add(c["sha"])
                salida.append(c)
    return salida


# ── Estado y envío ─────────────────────────────────────────────────────────────────────────────

def leer_json(p, defecto):
    try:
        return json.loads(p.read_text())
    except (OSError, ValueError):
        return defecto


def escribir_json(p, datos):
    tmp = p.with_suffix(".tmp")
    tmp.write_text(json.dumps(datos))
    os.replace(str(tmp), str(p))


# Va en la firma de cada archivo: subirla reenvía todo una vez cuando cambia cómo se arman los
# bloques. v2 (29-oct-2026): los tramos por proyecto de por_proyecto. v3 (18-nov-2026): precios al día
# por modelo (Sonnet 5.5, Fable 5.2, Haiku 5.5 por tramo, modo rápido): el costo de lo ya subido cambia.
VERSION_BLOQUES = "v3"


def firma(f):
    st = f.stat()
    sub = f.with_suffix("") / "subagents"
    sub_mtime = max((x.stat().st_mtime for x in sub.rglob("*")), default=0) if sub.is_dir() else 0
    return f"{VERSION_BLOQUES}:{st.st_mtime}:{st.st_size}:{sub_mtime}"


def leer_plan(plan, desde_ts):
    if not plan or not plan.exists():
        return []
    muestras = []
    for l in plan.read_text(errors="replace").splitlines():
        try:
            m = json.loads(l)
        except ValueError:
            continue
        if isinstance(m, dict) and isinstance(m.get("ts"), int) and isinstance(m.get("rate_limits"), dict) and m["ts"] > desde_ts:
            muestras.append({"ts": m["ts"], "rate_limits": m["rate_limits"]})
    return muestras


def recolectar(proyectos, estado, enviar, plan=None, email=None, cerebro=None, por_defecto=None):
    """Sube lo que cambió desde la última corrida. Devuelve cuántos bloques y muestras subió.

    Un archivo se marca como subido sólo cuando todos sus bloques llegaron: si el envío se corta a
    mitad de camino, lo que falta se reintenta en la próxima corrida (el upsert del servidor hace
    que reenviar no duplique)."""
    estado.mkdir(parents=True, exist_ok=True)
    cache_p = estado / "cache.json"
    ultimo_p = estado / "ultimo-envio.json"
    cache = leer_json(cache_p, {})
    ultimo = leer_json(ultimo_p, {})
    email = email_git() if email is None else email

    pendientes = []  # (archivo, firma, bloques)
    faltan = Counter()  # tokens de modelos sin precio en lo que sube esta corrida
    for f in sorted(proyectos.glob("*/*.jsonl")):
        try:
            fi = firma(f)
            if cache.get(str(f)) == fi:
                continue
            s = parsear_sesion(f)
            # Cada sesión va al cerebro de SU carpeta (.onebrain), no al de la sesión que sube:
            # si no, las horas de todos los proyectos terminan en un solo cerebro. Las de otro
            # cerebro se marcan en el cache de ÉSTE (cada cerebro tiene el suyo) para no volver
            # a leerlas en cada corrida.
            if cerebro and cerebro_de_cwd(s["cwd"], por_defecto) != cerebro:
                cache[str(f)] = fi
                continue
            bs = bloques(s)
        except OSError:
            continue  # Claude Code lo borró o lo está rotando: va en la próxima
        faltan.update(sin_precio(s))
        for b in bs:
            b["commits"] = commits_de_repos(b["repos"], b["inicio"], b["fin"], email)
        pendientes.append((str(f), fi, bs))

    # El mismo bloque_id dos veces (dos carpetas de proyecto con el mismo id de sesión) viaja una
    # sola vez: el último gana, igual que en el servidor.
    por_id = {}
    for _, _, bs in pendientes:
        for b in bs:
            por_id[b["bloque_id"]] = b
    todos = list(por_id.values())
    aceptados = set()  # bloque_id que el servidor confirmó
    rechazados, motivo = 0, None
    log_p = estado / "rechazos.log"
    try:
        for i in range(0, len(todos), LOTE):
            lote = todos[i:i + LOTE]
            ids = [b["bloque_id"] for b in lote]
            try:
                resp = enviar("/api/semana/bloques", {"bloques": lote})
            except Rechazo as e:
                # El cuerpo entero no le sirvió: no se marca ninguno y queda anotado.
                rechazados += len(lote)
                motivo = str(e)
                continue
            # El server valida bloque por bloque: se marcan sólo los que confirmó. Lo rechazado se
            # reintenta en la próxima corrida (un plugin o un server actualizado lo puede hacer entrar).
            rech = (resp or {}).get("rechazados") or [] if isinstance(resp, dict) else []
            malos = {x.get("bloque_id") for x in rech if isinstance(x, dict)}
            aceptados.update(b for b in ids if b not in malos)
            if rech:
                rechazados += len(rech)
                motivo = f"{rech[0].get('campo')}: {rech[0].get('motivo')}"
                with open(log_p, "a") as log:
                    for x in rech:
                        log.write(f"{datetime.now().isoformat(timespec='seconds')}\t{x.get('bloque_id')}\t{x.get('campo')}\t{x.get('motivo')}\n")
    finally:
        for f, fi, bs in pendientes:
            if all(b["bloque_id"] in aceptados for b in bs):
                cache[f] = fi
        escribir_json(cache_p, cache)

    muestras = leer_plan(plan, ultimo.get("plan_ts", 0))
    for i in range(0, len(muestras), LOTE):
        lote = muestras[i:i + LOTE]
        try:
            enviar("/api/semana/plan", {"muestras": lote})
        except Rechazo as e:
            rechazados += len(lote)
            motivo = str(e)
        ultimo["plan_ts"] = max(m["ts"] for m in lote)

    ahora = int(time.time() * 1000)
    rech_p = estado / "rechazos.json"
    if rechazados:
        escribir_json(rech_p, {"bloques": rechazados, "motivo": (motivo or "")[:300], "ts": ahora})
    else:
        # Una corrida entera sin errores ni rechazos: el envío está al día.
        ultimo["ok_ts"] = ahora
        if rech_p.exists():
            rech_p.unlink()
    ultimo.pop("pausa", None)  # llegó al server: si había una pausa por 401/404/403, se terminó
    ultimo.update({"ts": ahora, "bloques": len(todos), "plan": len(muestras)})
    escribir_json(ultimo_p, ultimo)
    return {"bloques": len(todos), "plan": len(muestras), "rechazados": rechazados, "sin_precio": dict(faltan)}


def linea_resumen(res):
    """La línea que imprime la corrida. Si algún modelo no tiene precio lo nombra: su costo quedó
    en 0 y hay que sumarlo a PRECIOS."""
    linea = f"semana: subí {res['bloques']} bloques y {res['plan']} muestras del plan"
    if res.get("rechazados"):
        linea += f"; el servidor rechazó {res['rechazados']} ({res.get('motivo') or 'sin motivo'}), se reintentan en la próxima corrida"
    if res.get("sin_precio"):
        lista = ", ".join(f"{m} ({n} tokens)" for m, n in sorted(res["sin_precio"].items()))
        linea += f"; sin precio: {lista}, su costo quedó en 0 hasta sumarlos a PRECIOS"
    return linea


# ── Pausas: un 401, 404 o 403 no se reintenta cada 10 minutos ───────────────────────────────
#
# Cada corrida relee los logs que cambiaron: con un token vencido o un server sin la ruta, eso era
# trabajo tirado cada 10 minutos (QA, 5-oct). 401 frena hasta que cambie el token; 404 (server sin
# Semana) y 403 (Semana apagada en el cerebro) frenan un día. `--ahora` prueba igual.

DIA_S = 86400


def _sha(token):
    import hashlib
    return hashlib.sha256(token.encode()).hexdigest()[:16]


def anotar_pausa(estado, codigo, token, ahora=None):
    estado.mkdir(parents=True, exist_ok=True)
    p = estado / "ultimo-envio.json"
    u = leer_json(p, {}) or {}
    u["pausa"] = {"codigo": str(codigo), "desde": ahora or time.time(), "token": _sha(token)}
    escribir_json(p, u)


def limpiar_pausa(estado):
    p = estado / "ultimo-envio.json"
    u = leer_json(p, None)
    if u and u.pop("pausa", None) is not None:
        escribir_json(p, u)


def debe_correr(estado, token, ahora=None, forzar=False):
    """(True, None) si hay que correr; (False, motivo) si una pausa lo frena."""
    ahora = ahora or time.time()
    pausa = (leer_json(estado / "ultimo-envio.json", {}) or {}).get("pausa")
    if forzar or not pausa:
        return True, None
    if pausa.get("codigo") == "401":
        if pausa.get("token") == _sha(token):
            return False, "el servidor no acepta el token de esta Mac (401)"
        return True, None
    if ahora - pausa.get("desde", 0) < DIA_S:
        return False, "Semana está apagada en este cerebro (403)" if pausa.get("codigo") == "403" else "el servidor no tiene la ruta de Semana (404)"
    return True, None


# ── Que el agente sepa si Semana dejó de andar ────────────────────────────────────────────────

ARREGLO = "onebrain-semana-push --ahora"


def _hace(ms, ahora):
    h = (ahora * 1000 - ms) / 3_600_000
    return f"{int(h)} h" if h < 48 else f"{int(h // 24)} días"


def sesiones_sin_subir(proyectos, ok_ts, ahora):
    """¿Hay sesiones que la Mac tocó después del último envío y que ya debían haber subido? No
    cuentan la cola de los 15 minutos después del envío (el tope de 10 minutos deja el último turno
    de un día para la corrida siguiente) ni lo de los últimos 10 (la sesión que se está abriendo)."""
    desde = ok_ts / 1000 + 15 * 60
    hasta = ahora - 10 * 60
    for f in proyectos.glob("*/*.jsonl"):
        try:
            m = f.stat().st_mtime
        except OSError:
            continue
        if desde < m < hasta:
            return True
    return False


def aviso(proyectos, estado, ahora=None):
    """UNA línea si algo está mal (para el arranque de sesión), o None si está todo bien. Si nunca
    corrió no dice nada: puede ser una Mac sin python3 o recién instalada."""
    ahora = ahora or time.time()
    ultimo = leer_json(estado / "ultimo-envio.json", None)
    if not ultimo:
        return None
    pausa = ultimo.get("pausa") or {}
    if pausa.get("codigo") == "401":
        return "Semana no puede subir tus sesiones: el servidor no acepta el token de esta Mac. Reconectá con `/one-brain:connect <token>`."
    if pausa.get("codigo") == "404":
        return f"Semana no puede subir tus sesiones: el servidor todavía no tiene Semana. Se reintenta mañana; para probar ya, `{ARREGLO}`."
    if pausa.get("codigo") == "403":
        return None  # apagada en el cerebro a propósito: no es un error de esta Mac
    rech = leer_json(estado / "rechazos.json", None)
    if rech and rech.get("bloques"):
        return (f"Semana: el servidor rechazó {rech['bloques']} bloques ({rech.get('motivo') or 'sin motivo'}). "
                f"Corré `{ARREGLO}`; si vuelve a pasar, actualizá el plugin.")
    ok = ultimo.get("ok_ts")
    if ok and ahora * 1000 - ok > 24 * 3_600_000 and sesiones_sin_subir(proyectos, ok, ahora):
        return f"Semana no sube tus sesiones de Claude Code desde hace {_hace(ok, ahora)}. Corré `{ARREGLO}` para ver qué pasa."
    return None


def estado_doctor(proyectos, estado, ahora=None):
    """La línea del doctor: `semana|ok|...`, `semana|aviso|...`."""
    ahora = ahora or time.time()
    ultimo = leer_json(estado / "ultimo-envio.json", None)
    if ultimo and (ultimo.get("pausa") or {}).get("codigo") == "403":
        return "semana|ok|Semana está apagada en este cerebro; la prende el operador de One Brain"
    if not ultimo or not ultimo.get("ok_ts"):
        if leer_json(estado / "rechazos.json", None):
            return f"semana|aviso|el servidor rechazó lo que subió esta Mac; corré `{ARREGLO}`"
        return f"semana|aviso|esta Mac todavía no subió sesiones a Semana; corré `{ARREGLO}`"
    if (ultimo.get("pausa") or {}).get("codigo") == "403":
        return "semana|ok|Semana está apagada en este cerebro; la prende el operador de One Brain"
    linea = aviso(proyectos, estado, ahora)
    if linea:
        return "semana|aviso|" + linea.replace("|", "/")
    return f"semana|ok|último envío hace {_hace(ultimo['ok_ts'], ahora)}"


def preguntar_llave(enviar):
    """Un POST con la lista vacía: el server valida token y llave antes que nada. Levanta
    ErrorEnvio (401, 403 o 404) si no hay que seguir; con 200 no guarda nada."""
    enviar("/api/semana/bloques", {"bloques": []})


def destino_de_llave(archivo):
    """A dónde va la llave de ese archivo: (dirección, None) o (None, motivo). La regla es la del
    shell (ob_destino_de_llave en core/scripts/state-dir.sh); acá sólo se la llama."""
    lib = Path(__file__).resolve().parent.parent / "core" / "scripts" / "state-dir.sh"
    r = subprocess.run(["sh", "-c", '. "$0" && ob_destino_de_llave "$1"', str(lib), str(archivo)],
                       capture_output=True, text=True)
    if r.returncode == 0 and r.stdout:
        return r.stdout, None
    return None, (r.stderr.strip().splitlines() or ["no mando tu llave: no pude saber cuál es su servidor"])[-1].replace("one-brain: ", "")


def enviar_con_curl(url, token, estado):
    """El POST va por curl, como el resto del plugin (capture-lib.sh): el Python de macOS no
    siempre tiene los certificados que urllib necesita. El token viaja por stdin (--config -), no
    por los argumentos, para que no aparezca en `ps`."""
    if not re.match(r"^[A-Za-z0-9_.\-]+$", token):
        raise ErrorEnvio("token con forma inesperada")
    # Sin el .curlrc ni los certificados del entorno; por http, sin proxy (como ob_curl).
    entorno = {k: v for k, v in os.environ.items() if k not in ("CURL_CA_BUNDLE", "SSL_CERT_FILE", "SSL_CERT_DIR", "SSLKEYLOGFILE")}
    if url.startswith("http://"):
        entorno.update(NO_PROXY="*", no_proxy="*")
    config = f'header = "Authorization: Bearer {token}"\nheader = "content-type: application/json"\n'

    def enviar(ruta, cuerpo):
        fd, tmp = tempfile.mkstemp(dir=str(estado), suffix=".json")
        try:
            with os.fdopen(fd, "w") as f:
                json.dump(cuerpo, f)
            r = subprocess.run(
                ["curl", "-q", "-s", "--max-time", "60", "-w", "%{http_code}", "-X", "POST",
                 "--config", "-", "--data-binary", f"@{tmp}", url.rstrip("/") + ruta],
                input=config, capture_output=True, text=True, env=entorno)
        finally:
            os.unlink(tmp)
        salida = r.stdout
        codigo = salida[-3:] if len(salida) >= 3 else "000"
        cuerpo = salida[:-3]
        if codigo == "200":
            try:
                return json.loads(cuerpo)
            except ValueError:
                return {}
        if codigo in ("400", "413", "422"):
            # El cuerpo entero no le sirvió. El motivo sale de su respuesta (campo y regla).
            try:
                m = json.loads(cuerpo).get("error")
            except ValueError:
                m = None
            raise Rechazo(m or f"HTTP {codigo}")
        if codigo == "000":
            raise ErrorEnvio(f"{ruta}: sin respuesta del servidor", codigo)
        raise ErrorEnvio(f"{ruta}: HTTP {codigo}", codigo)

    return enviar


def seco(proyectos, top=3):
    """Lee todas las sesiones y cuenta, sin enviar nada ni tocar el estado: el costo a precio de
    API por modelo y por repo. El repo de un bloque es el que más tocó (si no, el de su cwd): se
    parece al proyecto que resuelve el servidor, pero no es lo mismo."""
    por_repo, desgloses, faltan = Counter(), [], Counter()
    total = 0.0
    for f in sorted(proyectos.glob("*/*.jsonl")):
        try:
            s = parsear_sesion(f)
        except OSError:
            continue
        desgloses.append(desglose(s))
        faltan.update(sin_precio(s))
        for b in bloques(s):
            repo = max(b["repos"], key=b["repos"].get) if b["repos"] else (b["cwd_repo"] or "(sin repo)")
            por_repo[repo] += b["costo"]
            total += b["costo"]
    d = juntar_desgloses(*desgloses)
    lineas = [f"total: USD {total:,.2f}", "por modelo (modelo · respuestas · tokens · USD):"]
    for modelo, x in sorted(d.items(), key=lambda kv: -kv[1]["costo"]):
        lineas.append(f"  {modelo} · {x['respuestas']} · {total_tokens(x['tokens']):,} · {x['costo']:,.2f}")
    lineas.append(f"top {top} repos:")
    lineas += [f"  {repo} · {c:,.2f}" for repo, c in por_repo.most_common(top)]
    # Un subagente que arranca en una pausa (más de 30 min después del último tramo) no cae en
    # ningún bloque: su costo está en el desglose pero no en Semana. Se dice en vez de esconderlo.
    fuera = sum(x["costo"] for x in d.values()) - total
    if fuera > 0.005:
        lineas.append(f"fuera de todo bloque (subagentes en pausas): USD {fuera:,.2f}")
    if faltan:
        lineas.append("sin precio: " + ", ".join(f"{m} ({n:,} tokens)" for m, n in sorted(faltan.items())))
    return "\n".join(lineas)


def main(args):
    claude = Path(os.environ.get("CLAUDE_CONFIG_DIR") or HOME / ".claude")
    estado = Path(os.environ.get("ONE_BRAIN_SEMANA_DIR") or HOME / ".onebrain" / "semana")
    plan = Path(os.environ.get("ONE_BRAIN_SEMANA_PLAN") or HOME / ".semana" / "plan.jsonl")
    if "--aviso" in args:
        # Para el arranque de sesión: una línea sólo si algo está mal; si no, nada.
        linea = aviso(claude / "projects", estado)
        if linea:
            print(linea)
        return 0
    if "--estado" in args:
        print(estado_doctor(claude / "projects", estado))
        return 0
    if "--seco" in args:
        print(seco(claude / "projects"))
        return 0
    cerebro = os.environ.get("ONE_BRAIN_SEMANA_CEREBRO") or None
    por_defecto = os.environ.get("ONE_BRAIN_SEMANA_POR_DEFECTO") or None
    # Las muestras del plan son de la Mac, no de una carpeta: van sólo al cerebro por defecto.
    if cerebro and cerebro != por_defecto:
        plan = None
    token_p = os.environ.get("ONE_BRAIN_TOKEN_FILE")
    token = Path(token_p).read_text().strip() if token_p and Path(token_p).is_file() else ""
    if not token:
        return 0  # sin conectar todavía: nada que subir, y no es un error
    url, motivo = destino_de_llave(token_p)
    if not url:
        print(f"semana: {motivo}")
        return 0
    estado.mkdir(parents=True, exist_ok=True)
    seguir, por_que = debe_correr(estado, token, forzar="--ahora" in args)
    if not seguir:
        if "--ahora" in args:
            print(f"semana: en pausa, {por_que}")
        return 0
    # Una corrida a la vez: dos cierres seguidos no pueden pisarse el cache.
    with open(estado / "lock", "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("semana: ya hay una corrida en curso; probá en un minuto")
            return 0
        try:
            enviar = enviar_con_curl(url, token, estado)
            # Antes de leer los logs (unos 13 s de CPU en una Mac con historia), un lote vacío:
            # si Semana está apagada en el cerebro el server contesta 403 y no se lee nada.
            preguntar_llave(enviar)
            res = recolectar(claude / "projects", estado, enviar, plan=plan,
                             cerebro=cerebro, por_defecto=por_defecto)
        except ErrorEnvio as e:
            if e.codigo in ("401", "403", "404"):
                anotar_pausa(estado, e.codigo, token)
            raise
    if res["rechazados"]:
        res["motivo"] = (leer_json(estado / "rechazos.json", {}) or {}).get("motivo")
    print(linea_resumen(res))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except ErrorEnvio as e:
        claro = {
            "401": "el servidor no acepta el token de esta Mac; reconectá con /one-brain:connect <token>",
            "403": "Semana está apagada en este cerebro; la prende el operador de One Brain",
            "404": "el servidor todavía no tiene Semana; se reintenta mañana",
        }.get(e.codigo)
        print(f"semana: {claro}" if claro else f"semana: no se pudo subir ({e}); se reintenta en la próxima corrida", file=sys.stderr)
        sys.exit(1)
