#!/usr/bin/env python3
"""Atrapa dockd do testów dyktowania (scripts/testy.sh): tylko POST /api/commander/transcribe na 127.0.0.1,
losowy port (zapisany do pliku z argumentu). Sprawdza żądanie tak jak dock-server.ts i commander-voice.ts
(Host, brak Origin, X-MC-Dock: 1, JSON, mimeType audio/wav, base64 z WAV ≤ 3 MB) i odpowiada po kolei:
200 z tekstem, 409, 503, 422, potem wolno (3 s, do testu anulowania). Niczego nie zapisuje i nie loguje treści.
Użycie: python3 -I Tests/atrapa_dockd.py <plik-z-portem>
"""
import base64
import binascii
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

KOLEJNOSC = [
    (200, {"ok": True, "text": "  Ala ma kota \n"}),
    (409, {"ok": False, "error": "Trwa już transkrypcja. Poczekaj na tekst."}),
    (503, {"ok": False, "error": "Lokalna transkrypcja jest niedostępna. Wpisz wiadomość."}),
    (422, {"ok": False, "error": "Nie udało się odczytać krótkiej wypowiedzi."}),
]


class Atrapa(BaseHTTPRequestHandler):
    licznik = 0

    def log_message(self, *a):  # cisza: bez treści żądań w wyjściu testów
        pass

    def odpowiedz(self, status, obj):
        dane = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(dane)))
        self.end_headers()
        try:
            self.wfile.write(dane)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self):
        port = self.server.server_address[1]
        blad = None
        if self.path != "/api/commander/transcribe":
            blad = "ścieżka"
        elif self.headers.get("Host") not in (f"127.0.0.1:{port}", f"localhost:{port}"):
            blad = "Host"
        elif self.headers.get("Origin") is not None:
            blad = "Origin"
        elif self.headers.get("X-MC-Dock") != "1":
            blad = "X-MC-Dock"
        elif not (self.headers.get("Content-Type") or "").lower().startswith("application/json"):
            blad = "Content-Type"
        dlugosc = int(self.headers.get("Content-Length") or 0)
        if blad is None and not 0 < dlugosc <= 4 * 1024 * 1024 + 1024:
            blad = "rozmiar ciała"
        cialo = self.rfile.read(dlugosc) if dlugosc > 0 else b""
        if blad is None:
            try:
                o = json.loads(cialo)
                if set(o) != {"audio", "mimeType"} or o["mimeType"] != "audio/wav":
                    blad = "klucze ciała"
                else:
                    audio = base64.b64decode(o["audio"], validate=True)
                    if len(audio) > 3 * 1024 * 1024 or audio[:4] != b"RIFF" or audio[8:12] != b"WAVE":
                        blad = "WAV"
            except (ValueError, KeyError, TypeError, binascii.Error):
                blad = "JSON"
        if blad:
            return self.odpowiedz(400, {"ok": False, "error": "atrapa: zły " + blad})
        n = Atrapa.licznik
        Atrapa.licznik += 1
        if n < len(KOLEJNOSC):
            return self.odpowiedz(*KOLEJNOSC[n])
        time.sleep(3)
        self.odpowiedz(200, {"ok": True, "text": "za późno"})


def main():
    serwer = ThreadingHTTPServer(("127.0.0.1", 0), Atrapa)
    serwer.daemon_threads = True
    with open(sys.argv[1], "w") as f:
        f.write(str(serwer.server_address[1]))
    serwer.serve_forever()


if __name__ == "__main__":
    main()
