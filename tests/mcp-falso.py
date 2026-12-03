"""Un /api/mcp falso para los tests de `ob` (y de onebrain-save, que es `ob guardar`).

Contesta `initialize` con un Mcp-Session-Id y cada `tools/call` con el texto que se le pasa como
primer argumento (el JSON que devolvería la tool). Imprime el puerto al arrancar: ésa es la señal de
que ya acepta conexiones. Sin dependencias, como mock-server.py.

Uso: python3 mcp-falso.py '<json de la tool>' [puerto]
"""
import json
import sys
import uuid
from http.server import BaseHTTPRequestHandler, HTTPServer

RESPUESTA = sys.argv[1] if len(sys.argv) > 1 else "{}"


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        largo = int(self.headers.get("Content-Length") or 0)
        pedido = json.loads(self.rfile.read(largo) or b"{}")
        extra = {}
        if pedido.get("method") == "initialize":
            resultado = {"protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {"name": "falso", "version": "0"}}
            extra["mcp-session-id"] = str(uuid.uuid4())
        else:
            resultado = {"content": [{"type": "text", "text": RESPUESTA}]}
        cuerpo = json.dumps({"jsonrpc": "2.0", "id": pedido.get("id"), "result": resultado}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(cuerpo)))
        for k, v in extra.items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(cuerpo)

    def log_message(self, *_):
        pass


servidor = HTTPServer(("127.0.0.1", int(sys.argv[2]) if len(sys.argv) > 2 else 0), Handler)
print(servidor.server_address[1], flush=True)
servidor.serve_forever()
