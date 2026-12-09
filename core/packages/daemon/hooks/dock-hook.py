#!/usr/bin/env python3
"""Klient hooków tablicy agentów (Claude Code, Codex). Tylko biblioteka standardowa.

Tryby:
  --observe [--agent claude|codex] [--port N]
      Obserwacja: czyta payload hooka ze stdin, przycina go do białej listy pól
      (bez tool_input, tool_response, promptu), dokłada mc_agent / mc_pid / mc_ppid /
      mc_tty / mc_env i wysyła POST /hook/observe. Nigdy nie pisze na stdout,
      zawsze kończy się kodem 0 — tablica nie może zmienić zachowania agenta.
  --decide [--port N]
      Decyzja: PermissionRequest(*) — także AskUserQuestion i ExitPlanMode — idzie do
      POST /hook/decide i czeka na pierwszą odpowiedź: z tablicy albo z terminala agenta
      (okno zgody jest widoczne w terminalu równolegle). PreToolUse: bez wysyłki i bez
      wyjścia — trzymany ukrywał pytanie/plan w terminalu. Identyfikator żądania nadaje
      serwer. Odpowiedź przechodzi wyłącznie z białej listy pól.
  (bez trybu)
      Zgodność ze starą instalacją (MC_DESK_BOARD): to samo co --decide, ale POST
      /api/hooks/request z własnym bridge_request_id i BEZ AskUserQuestion/ExitPlanMode —
      takie sesje nie mają hooków obserwacji (PostToolUse, prompt, Stop), więc odpowiedź
      w terminalu nie zamknęłaby karty; pytanie i plan zostają tylko w terminalu, jak przed S0.

Brak tablicy, zamknięte połączenie, zły payload albo timeout = wyjście 0 bez
wyjścia na stdout, czyli brak decyzji (agent pokaże własny dialog), nigdy zgoda.
"""
import argparse
import http.client
import json
import os
import re
import sys
import time
import uuid

MAX_BYTES = 512 * 1024
DEFAULT_PORT = 47823
# Narzędzia-dialogi, których stara instalacja (tryb bez --decide) nie wysyła na tablicę.
LEGACY_SKIP_TOOLS = ("AskUserQuestion", "ExitPlanMode")
# Pola payloadu, które obserwacja przekazuje bez zmian (identyfikatory, nazwy, ścieżki).
OBSERVE_FIELDS = (
    "session_id", "hook_event_name", "cwd", "transcript_path", "permission_mode", "model", "source",
    "reason", "tool_name", "tool_use_id", "agent_id", "agent_type", "notification_type", "error",
    "turn_id", "stop_hook_active",
)
# Przy payloadzie ponad limit (np. PostToolUse z dużym tool_response) ratujemy z początku
# tylko krótkie pola tekstowe najwyższego poziomu; reszta przepada.
RESCUE_FIELDS = ("session_id", "hook_event_name", "tool_name", "tool_use_id", "cwd", "transcript_path", "turn_id")
HEAD_CHARS = 160
# CLAUDE_CODE_ENTRYPOINT (K0-15, K0-25): historia rutyn bierze tylko sesje interaktywne (entrypoint "cli");
# ta sama lista co ENV_KEYS shima Node (src/hook-shim/dock-hook.ts, odstępstwo O-12).
ENV_KEYS = ("MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM", "CLAUDE_CODE_ENTRYPOINT")


class QuietParser(argparse.ArgumentParser):
    """Błąd argumentów bez wypisywania na stderr (hook ma być niewidoczny)."""

    def error(self, message):
        raise ValueError("bad arguments")


def parse_args(argv):
    parser = QuietParser(add_help=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--observe", action="store_true")
    mode.add_argument("--decide", action="store_true")
    parser.add_argument("--agent", choices=("claude", "codex"), default="claude")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    # Nieznane argumenty (nowsza instalacja, starszy klient) nie mogą zepsuć hooka.
    args, _unknown = parser.parse_known_args(argv)
    return args


def read_stdin_head():
    """(surowy początek ≤ MAX_BYTES, czy ucięty). Reszta stdin jest wyczytywana i wyrzucana,
    żeby agent nie dostał EPIPE przy zapisie dużego payloadu."""
    stream = sys.stdin.buffer
    head = stream.read(MAX_BYTES + 1)
    if len(head) <= MAX_BYTES:
        return head, False
    while stream.read(1 << 20):
        pass
    return head[:MAX_BYTES], True


def rescue_fields(head):
    """Pola z białej listy z uciętego JSON-a: tylko proste napisy bez znaków ucieczki."""
    text = head.decode("utf-8", "ignore")
    out = {}
    for key in RESCUE_FIELDS:
        # (?<!\\) — klucz poza napisem (w napisie cudzysłów jest poprzedzony backslashem).
        match = re.search(r'(?<!\\)"' + key + r'"\s*:\s*"([^"\\\x00-\x1f]{1,4096})"', text)
        if match:
            out[key] = match.group(1)
    return out


def tty_name():
    for fd in (0, 1, 2):
        try:
            return os.ttyname(fd)
        except OSError:
            continue
    return None


def trim_observe(payload, agent):
    out = {key: payload[key] for key in OBSERVE_FIELDS if key in payload}
    error = out.get("error")
    if isinstance(error, dict):
        # Tylko klasa błędu — szczegóły bywają treścią odpowiedzi API.
        out["error"] = {k: error[k] for k in ("type", "name") if isinstance(error.get(k), str)}
    elif error is not None and not isinstance(error, str):
        del out["error"]
    prompt = payload.get("prompt")
    if isinstance(prompt, str):
        out["prompt_chars"] = len(prompt)
    message = payload.get("last_assistant_message")
    if isinstance(message, str):
        out["last_assistant_head"] = message[:HEAD_CHARS]
    out["mc_agent"] = agent
    out["mc_pid"] = os.getpid()
    out["mc_ppid"] = os.getppid()
    tty = tty_name()
    if tty:
        out["mc_tty"] = tty
    env = {key: os.environ[key] for key in ENV_KEYS if os.environ.get(key)}
    if env:
        out["mc_env"] = env
    return out


def post(port, path, body, connect_timeout, read_timeout):
    """(status, ciało ≤ MAX_BYTES albo None). Wyjątki sieciowe przechodzą do wołającego."""
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=connect_timeout)
    try:
        connection.connect()
        connection.sock.settimeout(read_timeout)
        connection.request("POST", path, body=body,
                           headers={"Content-Type": "application/json", "X-MC-Dock": "1"})
        response = connection.getresponse()
        data = response.read(MAX_BYTES + 1)
        return response.status, (data if len(data) <= MAX_BYTES else None)
    finally:
        connection.close()


def observe(args):
    head, truncated = read_stdin_head()
    if truncated:
        payload = rescue_fields(head)
    else:
        payload = json.loads(head)
    if not isinstance(payload, dict) or not isinstance(payload.get("session_id"), str):
        return
    body = json.dumps(trim_observe(payload, args.agent), ensure_ascii=False).encode("utf-8")
    if len(body) > MAX_BYTES:
        return
    post(args.port, "/hook/observe", body, 0.3, 2)


def decision_output(event, result):
    """Odpowiedź serwera → wyjście hooka, wyłącznie z białej listy; None = brak decyzji."""
    specific = result.get("hookSpecificOutput") if isinstance(result, dict) else None
    if not isinstance(specific, dict) or specific.get("hookEventName") != event:
        return None
    # Nigdy nie przepuszczamy dowolnego wyjścia ani zmian uprawnień z usługi HTTP.
    if event != "PermissionRequest":
        return None
    decision = specific.get("decision")
    if not isinstance(decision, dict) or decision.get("behavior") not in ("allow", "deny"):
        return None
    return {"hookEventName": event, "decision": {
        key: value for key, value in decision.items() if key in {"behavior", "message", "updatedInput"}
    }}


def decide(args, legacy):
    raw = sys.stdin.buffer.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES:
        return
    payload = json.loads(raw)
    if not isinstance(payload, dict):
        return
    event = payload.get("hook_event_name")
    # Tylko PermissionRequest: PreToolUse (stare wpisy MC_DESK_BOARD) przechodzi bez decyzji,
    # a pytanie/plan rozstrzyga PermissionRequest tego samego wywołania.
    if event != "PermissionRequest":
        return
    if legacy and payload.get("tool_name") in LEGACY_SKIP_TOOLS:
        return
    if legacy:
        payload["bridge_request_id"] = uuid.uuid4().hex
    # Znacznik czasu zostaje: serwer odrzuca żądania starsze niż 30 s (powtórka z bufora).
    payload["bridge_sent_at"] = int(time.time() * 1000)
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    if len(body) > MAX_BYTES:
        return
    status, data = post(args.port, "/api/hooks/request" if legacy else "/hook/decide", body, 0.8, 605)
    if status != 200 or data is None:
        return
    output = decision_output(event, json.loads(data))
    if output is not None:
        print(json.dumps({"hookSpecificOutput": output}, ensure_ascii=False))


def main(argv):
    try:
        args = parse_args(argv)
    except (ValueError, SystemExit):
        return
    if not 1 <= args.port <= 65535:
        return
    try:
        if args.observe:
            observe(args)
        else:
            decide(args, legacy=not args.decide)
    except Exception:
        # Każdy błąd (także RecursionError z patologicznego JSON-a): wyjście 0
        # bez stdout = brak decyzji, nie zgoda. Hook nigdy nie może zgłosić błędu agentowi.
        pass


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except BaseException:
        pass
    sys.exit(0)
