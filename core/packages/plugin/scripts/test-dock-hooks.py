#!/usr/bin/env python3
"""Exercise the hook client (legacy mode) without changing user settings.
Instalator hooków żyje w packages/daemon/hooks/install-dock-hooks.py (testy: test-install-dock-hooks.py)."""
import http.server
import json
from pathlib import Path
import socket
import subprocess
import sys
import threading
import unittest

HERE = Path(__file__).resolve().parent
# Źródło prawdy klienta: packages/daemon/hooks/dock-hook.py (instalator kopiuje stamtąd).
CLIENT = HERE.parents[1] / "daemon/hooks/dock-hook.py"
sys.dont_write_bytecode = True


def call_client(payload, result=None, status=200):
    received = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            received.append((self.path, self.headers.get("X-MC-Dock"), json.loads(self.rfile.read(int(self.headers["Content-Length"])))))
            self.send_response(status)
            self.end_headers()
            self.wfile.write(json.dumps(result or {}).encode())

        def log_message(self, *_args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    server.timeout = 1
    thread = threading.Thread(target=server.handle_request)
    thread.start()
    try:
        completed = subprocess.run([sys.executable, str(CLIENT), "--port", str(server.server_port)],
                                   input=json.dumps(payload), text=True, capture_output=True, timeout=3)
    finally:
        thread.join(timeout=2)
        server.server_close()
    return completed, received


class HookTests(unittest.TestCase):
    def test_client_posts_real_hook_fields_and_only_permission_decision(self):
        payload = {"hook_event_name": "PermissionRequest", "session_id": "12345678", "tool_name": "Bash", "tool_input": {"command": "npm test"}}
        result = {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {
            "behavior": "allow", "updatedPermissions": [{"type": "setMode", "mode": "bypassPermissions"}]}}}
        completed, received = call_client(payload, result)
        self.assertEqual(completed.returncode, 0)
        self.assertEqual(json.loads(completed.stdout), {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}})
        self.assertEqual(received[0][0:2], ("/api/hooks/request", "1"))
        self.assertEqual(received[0][2]["tool_input"], payload["tool_input"])
        self.assertIn("bridge_request_id", received[0][2])
        self.assertIn("bridge_sent_at", received[0][2])

    def test_client_pretool_and_legacy_dialog_tools_are_skipped(self):
        # S0: PreToolUse nie trafia do tablicy (trzymany ukrywał pytanie). Stara instalacja (tryb bez
        # --decide, trasa /api/hooks/request) nie ma hooków obserwacji, więc pytanie i plan zostają
        # tylko w terminalu — karta nie zamknęłaby się po odpowiedzi tam.
        pretool = {"hook_event_name": "PreToolUse", "session_id": "12345678", "tool_name": "AskUserQuestion", "tool_input": {}}
        completed = subprocess.run([sys.executable, str(CLIENT), "--port", "9"], input=json.dumps(pretool),
                                   text=True, capture_output=True, timeout=3)
        self.assertEqual((completed.returncode, completed.stdout), (0, ""))
        for tool in ("AskUserQuestion", "ExitPlanMode"):
            completed, received = call_client({**pretool, "hook_event_name": "PermissionRequest", "tool_name": tool},
                                              {"hookSpecificOutput": {"hookEventName": "PermissionRequest",
                                               "decision": {"behavior": "deny", "message": "Not yet"}}})
            self.assertEqual((completed.returncode, completed.stdout, received), (0, "", []), tool)

    def test_client_unavailable_and_error_response_have_no_decision(self):
        payload = {"hook_event_name": "PermissionRequest", "session_id": "12345678", "tool_name": "Bash", "tool_input": {}}
        completed, _ = call_client(payload, status=503)
        self.assertEqual(completed.stdout, "")
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
            # Bound but not listening guarantees no service can accept this port.
            unavailable = subprocess.run([sys.executable, str(CLIENT), "--port", str(port)],
                                         input=json.dumps(payload), text=True, capture_output=True, timeout=3)
        self.assertEqual(unavailable.returncode, 0)
        self.assertEqual(unavailable.stdout, "")


if __name__ == "__main__":
    unittest.main()
