#!/usr/bin/env python3
"""Testy klienta hooków (dock-hook.py) bez serwera tablicy i bez zmian w ustawieniach użytkownika.
Uruchamiane z `npm run test` pakietu @mc/daemon (scripts/test.mjs)."""
import http.server
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time
import unittest

sys.dont_write_bytecode = True
CLIENT = Path(__file__).resolve().parent / "dock-hook.py"
SID = "abcdef12-3456-7890-abcd-ef1234567890"


def free_port():
    """Port zajęty bez nasłuchu — gwarantuje odmowę połączenia."""
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    return sock, sock.getsockname()[1]


def run_client(args, payload, env=None, port=None):
    full_env = {k: v for k, v in os.environ.items()
                if k not in ("MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM", "CLAUDE_CODE_ENTRYPOINT")}
    full_env.update(env or {})
    data = payload if isinstance(payload, (bytes, str)) else json.dumps(payload)
    started = time.monotonic()
    completed = subprocess.run([sys.executable, str(CLIENT), *args, *(["--port", str(port)] if port else [])],
                               input=data.encode() if isinstance(data, str) else data,
                               capture_output=True, timeout=5, env=full_env)
    return completed, time.monotonic() - started


def with_server(args, payload, result=None, status=200, env=None, expect_request=True):
    received = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"]))
            received.append({"path": self.path, "dock": self.headers.get("X-MC-Dock"),
                             "type": self.headers.get("Content-Type"), "body": json.loads(body)})
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(result if result is not None else {}).encode())

        def log_message(self, *_args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    server.timeout = 2 if expect_request else 0.3
    thread = threading.Thread(target=server.handle_request)
    thread.start()
    try:
        completed, elapsed = run_client(args, payload, env, server.server_port)
    finally:
        thread.join(timeout=3)
        server.server_close()
    return completed, received, elapsed


class ObserveTests(unittest.TestCase):
    def test_observe_without_server_is_silent_and_fast(self):
        sock, port = free_port()
        with sock:
            completed, elapsed = run_client(["--observe"], {"session_id": SID, "hook_event_name": "Stop"}, port=port)
        self.assertEqual(completed.returncode, 0)
        self.assertEqual(completed.stdout, b"")
        self.assertEqual(completed.stderr, b"")
        self.assertLess(elapsed, 1.0)

    def test_observe_trims_payload_and_adds_agent_and_env(self):
        payload = {"session_id": SID, "hook_event_name": "UserPromptSubmit", "cwd": "/w", "transcript_path": "/t.jsonl",
                   "turn_id": "turn-1", "prompt": "TAJNY prompt", "tool_input": {"command": "cat .env"},
                   "tool_response": {"stdout": "sekret"}, "last_assistant_message": "a" * 500, "nieznane": 1,
                   "error": {"type": "rate_limit", "details": "treść odpowiedzi"}}
        completed, received, _ = with_server(["--observe", "--agent", "codex"], payload,
                                             result={"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "allow"}},
                                             env={"MC_TERMINAL_ID": "mc-3", "TERM_SESSION_ID": "w0t1p0:X"})
        self.assertEqual(completed.returncode, 0)
        self.assertEqual(completed.stdout, b"", "observe nigdy nie pisze decyzji")
        self.assertEqual(len(received), 1)
        req = received[0]
        self.assertEqual((req["path"], req["dock"], req["type"]), ("/hook/observe", "1", "application/json"))
        body = req["body"]
        for secret in ("prompt", "tool_input", "tool_response", "last_assistant_message", "nieznane"):
            self.assertNotIn(secret, body)
        self.assertNotIn("TAJNY", json.dumps(body))
        self.assertNotIn("treść odpowiedzi", json.dumps(body, ensure_ascii=False))
        self.assertEqual(body["prompt_chars"], len("TAJNY prompt"))
        self.assertEqual(body["last_assistant_head"], "a" * 160)
        self.assertEqual(body["error"], {"type": "rate_limit"})
        self.assertEqual(body["mc_agent"], "codex")
        self.assertEqual(body["mc_env"], {"MC_TERMINAL_ID": "mc-3", "TERM_SESSION_ID": "w0t1p0:X"})
        self.assertIsInstance(body["mc_pid"], int)
        self.assertIsInstance(body["mc_ppid"], int)
        for key in ("session_id", "hook_event_name", "cwd", "transcript_path", "turn_id"):
            self.assertEqual(body[key], payload[key])

    def test_observe_session_start_claude_carries_terminal_env(self):
        """Krok 10: SessionStart Claude'a idzie przez shim (http nie działa dla SessionStart), więc
        wiązanie z terminalem musi przyjść w mc_env — tak samo jak nagłówki X-MC-* hooków http."""
        payload = {"session_id": SID, "hook_event_name": "SessionStart", "cwd": "/w", "transcript_path": "/t.jsonl",
                   "source": "resume", "model": "claude-opus", "prompt": "TAJNE"}
        completed, received, _ = with_server(["--observe", "--agent", "claude", "--port-ignored"], payload,
                                             env={"MC_TERMINAL_ID": "obsidian:abc:0:3", "TERM_SESSION_ID": "w1t0p0:Y",
                                                  "TERM_PROGRAM": "Apple_Terminal", "CLAUDE_CODE_ENTRYPOINT": "cli"})
        self.assertEqual((completed.returncode, completed.stdout, completed.stderr), (0, b"", b""))
        body = received[0]["body"]
        self.assertEqual(received[0]["path"], "/hook/observe")
        self.assertEqual(body["mc_agent"], "claude")
        self.assertEqual(body["source"], "resume")
        # K0-15: CLAUDE_CODE_ENTRYPOINT w mc_env (historia rutyn, K0-25) — jak shim Node (O-12).
        self.assertEqual(body["mc_env"], {"MC_TERMINAL_ID": "obsidian:abc:0:3", "TERM_SESSION_ID": "w1t0p0:Y",
                                          "TERM_PROGRAM": "Apple_Terminal", "CLAUDE_CODE_ENTRYPOINT": "cli"})
        self.assertNotIn("prompt", body)
        self.assertNotIn("TAJNE", json.dumps(body))

    def test_observe_oversized_payload_keeps_only_top_level_ids(self):
        payload = {"session_id": SID, "hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_use_id": "exec-1",
                   "tool_response": {"stdout": "z" * (700 * 1024), "tool_name": "podróbka"}}
        completed, received, _ = with_server(["--observe", "--agent", "codex"], payload)
        self.assertEqual(completed.returncode, 0)
        body = received[0]["body"]
        self.assertEqual((body["session_id"], body["hook_event_name"], body["tool_name"], body["tool_use_id"]),
                         (SID, "PostToolUse", "Bash", "exec-1"))
        self.assertNotIn("tool_response", body)

    def test_observe_garbage_and_unknown_args_exit_zero(self):
        sock, port = free_port()
        with sock:
            for args, data in ((["--observe"], b"{nie json"), (["--observe", "--nowa-flaga"], b"[]"), (["--port", "x"], b"{}")):
                completed, _ = run_client(args, data, port=port)
                self.assertEqual((completed.returncode, completed.stdout, completed.stderr), (0, b"", b""), args)


class DecideTests(unittest.TestCase):
    def test_decide_posts_to_hook_decide_without_own_request_id_and_whitelists_answer(self):
        payload = {"hook_event_name": "PermissionRequest", "session_id": SID, "tool_name": "Bash",
                   "tool_input": {"command": "npm test"}}
        result = {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {
            "behavior": "allow", "updatedPermissions": [{"type": "setMode", "mode": "bypassPermissions"}]}}, "extra": 1}
        completed, received, _ = with_server(["--decide"], payload, result)
        self.assertEqual(completed.returncode, 0)
        self.assertEqual(json.loads(completed.stdout),
                         {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}})
        req = received[0]
        self.assertEqual((req["path"], req["dock"]), ("/hook/decide", "1"))
        self.assertNotIn("bridge_request_id", req["body"])
        self.assertIsInstance(req["body"]["bridge_sent_at"], int)
        self.assertEqual(req["body"]["tool_input"], payload["tool_input"])

    def test_decide_permission_request_for_dialog_tools_and_pretool_skipped(self):
        # S0: pytanie i plan idą przez PermissionRequest (okno widoczne w terminalu równolegle).
        ask = {"hook_event_name": "PermissionRequest", "session_id": SID, "tool_name": "AskUserQuestion",
               "tool_input": {"questions": [{"question": "Który?", "options": [{"label": "A"}]}]}}
        answered = {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow",
                    "updatedInput": {**ask["tool_input"], "answers": {"Który?": "A"}}}}, "additionalContext": "x"}
        completed, received, _ = with_server(["--decide"], ask, answered)
        self.assertEqual(received[0]["path"], "/hook/decide")
        self.assertEqual(json.loads(completed.stdout), {"hookSpecificOutput": answered["hookSpecificOutput"]})
        plan = {**ask, "tool_name": "ExitPlanMode", "tool_input": {"plan": "# P"}}
        completed, _, _ = with_server(["--decide"], plan, {"hookSpecificOutput": {"hookEventName": "PermissionRequest",
                                      "decision": {"behavior": "deny", "message": "Dodaj krok", "interrupt": True}}})
        self.assertEqual(json.loads(completed.stdout)["hookSpecificOutput"],
                         {"hookEventName": "PermissionRequest", "decision": {"behavior": "deny", "message": "Dodaj krok"}})
        # Odpowiedź w formacie PreToolUse nie przechodzi dla PermissionRequest.
        completed, _, _ = with_server(["--decide"], ask, {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "allow"}})
        self.assertEqual(completed.stdout, b"")
        # PreToolUse (stare wpisy) i inne zdarzenia: żadnego żądania i żadnego wyjścia.
        for payload in ({**ask, "hook_event_name": "PreToolUse"}, {**plan, "hook_event_name": "PreToolUse"},
                        {**ask, "hook_event_name": "Stop"}):
            for args in (["--decide"], []):
                completed, received, _ = with_server(args, payload, expect_request=False)
                self.assertEqual((completed.returncode, completed.stdout, received), (0, b"", []), payload)

    def test_decide_error_status_has_no_decision(self):
        payload = {"hook_event_name": "PermissionRequest", "session_id": SID, "tool_name": "Bash", "tool_input": {}}
        completed, _, _ = with_server(["--decide"], payload, {"hookSpecificOutput": {"hookEventName": "PermissionRequest",
                                      "decision": {"behavior": "allow"}}}, status=503)
        self.assertEqual(completed.stdout, b"")

    def test_legacy_mode_keeps_old_route_and_request_id(self):
        payload = {"hook_event_name": "PermissionRequest", "session_id": SID, "tool_name": "Bash", "tool_input": {}}
        completed, received, _ = with_server([], payload)
        self.assertEqual(completed.returncode, 0)
        self.assertEqual(received[0]["path"], "/api/hooks/request")
        self.assertIn("bridge_request_id", received[0]["body"])
        # Stara instalacja nie ma hooków obserwacji: pytanie i plan zostają tylko w terminalu
        # (karta nie zamknęłaby się po odpowiedzi w terminalu).
        for tool, tool_input in (("AskUserQuestion", {"questions": []}), ("ExitPlanMode", {"plan": "# P"})):
            completed, received, _ = with_server([], {**payload, "tool_name": tool, "tool_input": tool_input}, expect_request=False)
            self.assertEqual((completed.returncode, completed.stdout, received), (0, b"", []), tool)


if __name__ == "__main__":
    unittest.main()
