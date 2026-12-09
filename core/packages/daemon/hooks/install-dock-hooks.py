#!/usr/bin/env python3
"""Instalator hooków tablicy agentów (krok 10). Tylko biblioteka standardowa.

ZAMROŻONY instalator — wyrocznia dla testu różnicowego Python ↔ TS (src/hooks/install.parity.test.ts)
do WP4: następcą jest `dockd hooks install|uninstall|status` (src/hooks/), zmiany zachowania wyłącznie
tam, a ten plik (razem z dock-hook.py i testami hooks/test-*.py) zostaje bez zmian logiki.

Domyślnie PODGLĄD: diff każdego pliku, który zostałby zmieniony, nic nie zapisuje.
  --install     zapis: Claude Code (~/.claude/settings.json) i — z --codex — globalny
                ~/.codex/hooks.json; kopia shima <client-dir>/dock-hook.py + dock-hook.sha256
  --uninstall   usuwa wpisy MC_DOCK=2 i stare MC_DESK_BOARD=1 z pliku Claude i (zawsze, gdy
                istnieje) z hooks.json Codexa; z --preview: tylko podgląd; shim zostaje

Jeden atomowy zapis na plik: usuwa wszystkie nasze wpisy (stare „MC_DESK_BOARD=1 ”,
command „MC_DOCK=2 ” i http z nagłówkiem X-MC-Dock-Install: 2 na dowolnym porcie) i dokłada
bieżącą tabelę na koniec list zdarzeń. Cudze hooki i pozostałe klucze zostają nietknięte.
Przed zapisem kopia do <client-dir>/backups/<nazwa>-<sha8 ścieżki>-<czas UTC>.bak (0600; obok
<…>.bak.path z pełną ścieżką źródła), także zmienionego shima; pliki 0600, katalogi 0700.
<client-dir>/install-state.json pamięta, co instalator utworzył (plik, klucz hooks, zdarzenia),
żeby --uninstall przywrócił stan sprzed instalacji (puste zdarzenia i {} zostają, plik utworzony
przez instalator znika). Odmowa (exit 2), gdy w którymkolwiek znanym pliku ustawień Claude
(settings.json i settings.local.json obok --claude-settings, oraz --claude-local-settings)
zostałby stary wpis MC_DESK_BOARD albo drugi zestaw MC_DOCK=2 — dwa zestawy hooków dałyby
podwójne decyzje. Przed --install sonda GET /api/health na --port: serwer bez tras /hook/*
(stary kod tablicy) = odmowa (wymuszenie: --force-offline); brak serwera = ostrzeżenie.

Migracja (S0): ponowne --install na instalacji z wpisem PreToolUse(AskUserQuestion|ExitPlanMode)
→ /hook/decide usuwa ten wpis (zdarzenie znika, gdy utworzył je instalator) i zostawia resztę zestawu;
pytania i plany idą od tej pory przez PermissionRequest(*). Znacznik instalacji zostaje „2”: zestaw
rozpoznajemy po nagłówku, a nie po wersji tabeli, więc jedno przejście sprząta stare wpisy, a starszy
kod tablicy (doctor, poprzedni instalator) nadal rozpoznaje nowe wpisy jako nasze.

Kody wyjścia: 0 OK / bez zmian / podgląd · 1 błąd I/O albo wyścig zapisu ·
2 odmowa, dowiązanie, zły argument · 3 uszkodzony JSON albo zła struktura pliku.
Po instalacji: zrestartuj sesje Claude Code; w Codexie zatwierdź hooki przez /hooks.
"""
import argparse
import copy
import datetime
import difflib
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import sys
import tempfile
import urllib.error
import urllib.request

LEGACY_MARKER = "MC_DESK_BOARD=1 "
MARKER = "MC_DOCK=2 "
INSTALL_HEADER = "X-MC-Dock-Install"
INSTALL_VERSION = "2"
HTTP_URL_RE = re.compile(r"^http://127\.0\.0\.1:\d+/hook/")
ENV_VARS = ["MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM"]
DEFAULT_PORT = 47823
DEFAULT_PYTHON = "/opt/homebrew/bin/python3"
SHIM_SOURCE = Path(__file__).resolve().parent / "dock-hook.py"

# Tabela Claude Code: (zdarzenie, matcher albo None, trasa http albo None = shim command, timeout s).
# SessionStart idzie przez shim (Claude 2.1.30x pomija hooki http dla SessionStart i Setup).
# Decyzje (zgody, pytania AskUserQuestion, plany ExitPlanMode) wyłącznie przez PermissionRequest:
# trzymany hook nie ukrywa okna w terminalu (Claude Code 2.1.303), PreToolUse trzymany — ukrywał.
CLAUDE_TABLE = [
    ("PermissionRequest", "*", "decide", 620),
    ("SessionStart", "startup|resume|clear|compact|fork", None, 5),
    ("UserPromptSubmit", None, "observe", 5),
    ("Stop", None, "observe", 5),
    ("StopFailure", None, "observe", 5),
    ("SubagentStart", None, "observe", 5),
    ("SubagentStop", None, "observe", 5),
    ("PreCompact", None, "observe", 5),
    ("PostCompact", None, "observe", 5),
    ("SessionEnd", None, "observe", 1),
    ("Notification", "permission_prompt|idle_prompt|agent_needs_input|agent_completed", "observe", 5),
    ("PostToolUse", "*", "observe-lite", 5),
    ("PostToolUseFailure", "*", "observe-lite", 5),
]
# Codex: tylko command (brak typu http), async, timeout 5 s; matcher wyłącznie dla PermissionRequest.
# PermissionRequest synchroniczny: polecenie z --wait, bez async, timeout CODEX_WAIT_TIMEOUT s; decyzja shima
# idzie na deskryptor 3, który powłoka Codexa łączy ze stdout haka (launcher wycisza stdout node).
CODEX_EVENTS = ["SessionStart", "UserPromptSubmit", "Stop", "SessionEnd", "Interrupt", "PermissionRequest"]
CODEX_WAIT_TIMEOUT = 45


class Refusal(Exception):
    """Odmowa instalacji (exit 2)."""


# ── Rozpoznawanie wpisów ────────────────────────────────────────────────────────────────


def is_legacy(hook):
    return (isinstance(hook, dict) and hook.get("type") == "command"
            and isinstance(hook.get("command"), str) and hook["command"].startswith(LEGACY_MARKER))


def is_ours(hook):
    """Nasz wpis: stary command MC_DESK_BOARD, command MC_DOCK=2 albo http na /hook/ z naszym
    nagłówkiem instalacji (port dowolny — zmiana portu sprząta poprzedni zestaw)."""
    if not isinstance(hook, dict):
        return False
    if hook.get("type") == "command":
        command = hook.get("command")
        return isinstance(command, str) and (command.startswith(LEGACY_MARKER) or command.startswith(MARKER))
    if hook.get("type") == "http":
        url = hook.get("url")
        headers = hook.get("headers")
        return (isinstance(url, str) and bool(HTTP_URL_RE.match(url)) and isinstance(headers, dict)
                and headers.get(INSTALL_HEADER) == INSTALL_VERSION)
    return False


def walk_hooks(data):
    """Każdy obiekt hooka w data["hooks"], tolerancyjnie (do sprawdzeń, nie do zapisu)."""
    hooks = data.get("hooks") if isinstance(data, dict) else None
    if not isinstance(hooks, dict):
        return
    for groups in hooks.values():
        if not isinstance(groups, list):
            continue
        for group in groups:
            if isinstance(group, dict) and isinstance(group.get("hooks"), list):
                for hook in group["hooks"]:
                    yield hook


def count_legacy(data):
    return sum(1 for hook in walk_hooks(data) if is_legacy(hook))


def count_ours_current(data):
    """Wpisy bieżącej instalacji (bez starych MC_DESK_BOARD)."""
    return sum(1 for hook in walk_hooks(data) if is_ours(hook) and not is_legacy(hook))


# ── Wpisy do zapisania ──────────────────────────────────────────────────────────────────


def shim_command(python, client_dir, agent, port):
    return (MARKER + shlex.quote(python) + " " + shlex.quote(str(client_dir / "dock-hook.py"))
            + " --observe --agent " + agent + " --port " + str(port))


def http_hook(port, route, timeout):
    return {
        "type": "http",
        "url": "http://127.0.0.1:%d/hook/%s" % (port, route),
        "timeout": timeout,
        "headers": {
            "X-MC-Dock": "1",
            INSTALL_HEADER: INSTALL_VERSION,
            "X-MC-Terminal": "$MC_TERMINAL_ID",
            "X-MC-Term-Session": "$TERM_SESSION_ID",
            "X-MC-Term-Program": "$TERM_PROGRAM",
        },
        "allowedEnvVars": list(ENV_VARS),
    }


def claude_groups(port, python, client_dir):
    """[(zdarzenie, grupa)] w kolejności tabeli."""
    out = []
    for event, matcher, route, timeout in CLAUDE_TABLE:
        if route is None:
            hook = {"type": "command", "command": shim_command(python, client_dir, "claude", port),
                    "async": True, "timeout": timeout}
        else:
            hook = http_hook(port, route, timeout)
        group = {"matcher": matcher, "hooks": [hook]} if matcher is not None else {"hooks": [hook]}
        out.append((event, group))
    return out


def codex_groups(port, python, client_dir):
    command = shim_command(python, client_dir, "codex", port)
    out = []
    for event in CODEX_EVENTS:
        hook = {"type": "command", "command": command, "timeout": 5, "async": True}
        if event == "PermissionRequest":
            hook = {"type": "command", "command": command + " --wait 3>&1", "timeout": CODEX_WAIT_TIMEOUT}
        group = {"matcher": "*", "hooks": [hook]} if event == "PermissionRequest" else {"hooks": [hook]}
        out.append((event, group))
    return out


# ── Czysty plan pliku ───────────────────────────────────────────────────────────────────


def plan_file(data, install_groups, created_events=None, created_hooks_key=None):
    """data (sparsowany plik albo {}) → nowe dane. install_groups=None = odinstalowanie.

    Usuwa nasze wpisy ze WSZYSTKICH zdarzeń; grupa opróżniona przez nas znika (pusta od
    początku zostaje), pozostałe klucze grupy zostają. Zdarzenie opróżnione przez nas znika
    tylko, gdy utworzył je instalator: created_events (z install-state.json) albo — bez zapisu
    stanu (instalacja sprzed tej wersji) — gdy to my je opróżniliśmy. Klucz hooks opróżniony
    przy odinstalowaniu znika na tej samej zasadzie (created_hooks_key). Przy instalacji nasze
    grupy idą na koniec list, nowe zdarzenia w kolejności tabeli. ValueError przy złej
    strukturze istniejącego pliku."""
    if not isinstance(data, dict):
        raise ValueError("korzeń pliku nie jest obiektem JSON")
    out = copy.deepcopy(data)
    hooks = out.get("hooks", {})
    if not isinstance(hooks, dict):
        raise ValueError("klucz hooks nie jest obiektem")
    cleaned = {}
    removed_any = False
    refill = {event for event, _group in install_groups} if install_groups is not None else set()
    for event, groups in hooks.items():
        if not isinstance(groups, list):
            raise ValueError("zdarzenie " + str(event) + " nie jest listą")
        kept = []
        touched = False
        for group in groups:
            if not isinstance(group, dict) or not isinstance(group.get("hooks"), list):
                raise ValueError("zła grupa hooków w zdarzeniu " + str(event))
            rest = [hook for hook in group["hooks"] if not is_ours(hook)]
            if len(rest) == len(group["hooks"]):
                kept.append(group)
                continue
            touched = True
            if rest:
                kept.append({**group, "hooks": rest})
        removed_any = removed_any or touched
        # Zdarzenie opróżnione przez nas znika, gdy to my je utworzyliśmy; puste od początku zostaje.
        # Przy instalacji zdarzenie z tabeli zostaje na swoim miejscu (zaraz je wypełnimy) — inaczej
        # ponowna instalacja przestawiałaby kolejność kluczy i nie byłaby idempotentna.
        ours_event = created_events is None or event in created_events
        if kept or not touched or not ours_event or event in refill:
            cleaned[event] = kept
    if install_groups is not None:
        for event, group in install_groups:
            cleaned.setdefault(event, []).append(copy.deepcopy(group))
        out["hooks"] = cleaned
    elif "hooks" in out:
        ours_key = created_hooks_key if created_hooks_key is not None else True
        if cleaned or not removed_any or not ours_key:
            out["hooks"] = cleaned
        else:
            # Odinstalowanie opróżniło hooks utworzone przez instalator — klucz znika.
            del out["hooks"]
    return out


def serialize(data):
    return (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode("utf-8")


# ── Pliki ───────────────────────────────────────────────────────────────────────────────


def atomic_write(path, data, mode=0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix=path.name + ".", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(name, mode)
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def ensure_dir(path):
    """Katalog 0700 (tworzony albo zaostrzany, gdy należy do nas). Dowiązanie = odmowa."""
    if path.is_symlink():
        raise Refusal("katalog jest dowiązaniem: " + str(path))
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    st = path.stat()
    if (st.st_mode & 0o777) != 0o700 and st.st_uid == os.getuid():
        os.chmod(path, 0o700)


def read_json(path):
    """(oryginalne bajty albo None, dane). JSON nieczytelny → ValueError."""
    if not path.exists():
        return None, {}
    raw = path.read_bytes()
    try:
        return raw, json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError("uszkodzony JSON w " + str(path) + ": " + type(error).__name__)


def same_content(original_data, new_data, original_bytes):
    if original_bytes is None:
        return False
    # Porównanie z zachowaniem kolejności kluczy: przeformatowanie samo w sobie nie jest zmianą.
    return json.dumps(original_data, ensure_ascii=False) == json.dumps(new_data, ensure_ascii=False)


class FilePlan:
    def __init__(self, path, label, original_bytes, original_data, new_data):
        self.path = path
        self.label = label
        self.original_bytes = original_bytes
        self.new_data = new_data
        self.new_bytes = serialize(new_data)
        self.changed = not same_content(original_data, new_data, original_bytes)
        self.had_ours = count_ours_current(original_data) > 0
        # Odinstalowanie: plik utworzony przez instalator, po zmianie pusty → usunięcie.
        self.delete = False
        # Instalacja: co utworzymy (wpis install-state.json) — wg pliku bez naszych wpisów i wg surowego.
        self.created = None
        self.created_raw = None

    def status(self):
        if self.delete:
            return "usunięcie pliku utworzonego przez instalator"
        if self.original_bytes is None:
            return "nowy plik" if self.changed else "brak pliku"
        return "zmiana" if self.changed else "bez zmian"

    def diff(self):
        if not self.changed:
            return ""
        before = self.original_bytes.decode("utf-8", "replace").splitlines(keepends=True) if self.original_bytes else []
        after = [] if self.delete else self.new_bytes.decode("utf-8").splitlines(keepends=True)
        name = str(self.path)
        return "".join(difflib.unified_diff(before, after, name + " (teraz)", name + " (po zapisie)"))


def backup_label(path):
    """Nazwa kopii: nazwa pliku + skrót pełnej ścieżki (settings.json Claude ≠ hooks.json Codexa ≠
    settings.local.json, także przy podmienionych ścieżkach)."""
    return path.name + "-" + hashlib.sha256(str(path).encode("utf-8")).hexdigest()[:8]


def plan_target(path, install_groups, create, record=None):
    """Plan jednego pliku. record = wpis install-state.json tego pliku (co utworzył instalator)."""
    if path.is_symlink():
        raise Refusal("plik jest dowiązaniem, wskaż jego cel jawnie: " + str(path))
    original_bytes, data = read_json(path)
    label = backup_label(path)
    if original_bytes is None and not create:
        # Odinstalowanie bez pliku: nic do zrobienia, pliku nie tworzymy.
        plan = FilePlan(path, label, None, {}, {})
        plan.changed = False
        return plan
    if install_groups is None:
        created_events = set(record["events"]) if record else None
        created_key = record["hooks_key"] if record else None
        plan = FilePlan(path, label, original_bytes, data, plan_file(data, None, created_events, created_key))
        # Plik utworzony przez instalator, po odinstalowaniu pusty: usuwamy (po kopii).
        plan.delete = bool(record and record.get("file") and plan.new_data == {} and original_bytes is not None)
        if plan.delete:
            plan.changed = True
        return plan
    # Zdarzenie, które wypadło z tabeli (PreToolUse po S0), znika tylko, gdy utworzył je instalator
    # (rekord install-state.json); puste od początku zostaje. Bez rekordu: jak dawniej.
    created_events = set(record["events"]) if record else None
    plan = FilePlan(path, label, original_bytes, data, plan_file(data, install_groups, created_events))
    # Co utworzy instalator. Pierwsza instalacja (bez wpisu w install-state.json): „nasze" = to,
    # czego nie byłoby w pliku bez wpisów tablicy (także starych MC_DESK_BOARD) — zdarzenie z samymi
    # naszymi wpisami utworzył instalator, puste od początku nie. Reinstalacja: wpis stanu jest
    # źródłem prawdy, dokładamy tylko to, czego w pliku jeszcze nie ma (created_raw).
    stripped = plan_file(data, None)
    raw_hooks = data.get("hooks") if isinstance(data, dict) else None
    hooks = stripped.get("hooks")
    events = [event for event, _group in install_groups]
    base = {"file": original_bytes is None, "dir": not path.parent.exists()}
    existing = set(hooks.keys()) if isinstance(hooks, dict) else set()
    plan.created = dict(base, hooks_key=not isinstance(hooks, dict),
                        events=sorted(e for e in set(events) if e not in existing))
    present = set(raw_hooks.keys()) if isinstance(raw_hooks, dict) else set()
    plan.created_raw = dict(base, hooks_key=not isinstance(raw_hooks, dict),
                            events=sorted(e for e in set(events) if e not in present))
    return plan


def merge_record(previous, plan, table_events=None):
    """Wpis install-state.json po instalacji: to, co utworzyliśmy wcześniej, zostaje naszym.
    table_events: zdarzenia bieżącej tabeli — zdarzenie, które wypadło z tabeli (np. PreToolUse po S0),
    instalator właśnie usunął z pliku (albo zostało w nim z cudzymi hookami), więc znika z rekordu."""
    if not previous:
        return plan.created
    created = plan.created_raw
    events = set(previous.get("events", [])) | set(created["events"])
    if table_events is not None:
        events &= set(table_events)
    return {
        "file": bool(previous.get("file")) or created["file"],
        "dir": bool(previous.get("dir")) or created["dir"],
        "hooks_key": bool(previous.get("hooks_key")) or created["hooks_key"],
        "events": sorted(events),
    }


def write_backup(backups_dir, label, payload, source):
    ensure_dir(backups_dir)
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
    backup = backups_dir / (label + "-" + stamp + ".bak")
    atomic_write(backup, payload)
    atomic_write(backup.with_name(backup.name + ".path"), (str(source) + "\n").encode("utf-8"))
    print("Kopia zapasowa: " + str(backup) + " (" + str(source) + ")")
    return backup


def commit_plan(plan, backups_dir):
    """Zapis jednego pliku: backup → kontrola wyścigu → atomowy zapis 0600 (albo usunięcie)."""
    if not plan.changed:
        return False
    current = plan.path.read_bytes() if plan.path.exists() else None
    if current != plan.original_bytes:
        raise RuntimeError("plik zmienił się w trakcie instalacji, spróbuj ponownie: " + str(plan.path))
    if plan.original_bytes is not None:
        write_backup(backups_dir, plan.label, plan.original_bytes, plan.path)
    # Ponowny odczyt tuż przed zapisem: inny pisarz (np. Claude Code) mógł zmienić plik w trakcie.
    current = plan.path.read_bytes() if plan.path.exists() else None
    if current != plan.original_bytes:
        raise RuntimeError("plik zmienił się w trakcie instalacji, spróbuj ponownie: " + str(plan.path))
    if getattr(plan, "delete", False):
        plan.path.unlink()
        return True
    if not plan.path.parent.exists():
        ensure_dir(plan.path.parent)
    atomic_write(plan.path, plan.new_bytes)
    return True


# ── Stan instalacji ─────────────────────────────────────────────────────────────────────


def read_state(path):
    """install-state.json → {"files": {ścieżka: wpis}}; brak albo nieczytelny = pusty stan."""
    try:
        data = json.loads(path.read_text("utf-8"))
    except (OSError, ValueError):
        return {"files": {}}
    files = data.get("files") if isinstance(data, dict) else None
    out = {}
    if isinstance(files, dict):
        for key, record in files.items():
            if isinstance(record, dict) and isinstance(record.get("events", []), list):
                out[key] = {"file": record.get("file") is True, "dir": record.get("dir") is True,
                            "hooks_key": record.get("hooks_key") is True,
                            "events": [e for e in record.get("events", []) if isinstance(e, str)]}
    return {"files": out}


def write_state(path, state):
    if path.is_symlink():
        raise Refusal("plik stanu jest dowiązaniem: " + str(path))
    if not state["files"]:
        if path.exists():
            path.unlink()
        return
    atomic_write(path, serialize(state))


# ── Sonda serwera tablicy ───────────────────────────────────────────────────────────────


def probe_server(port, timeout=0.5):
    """GET /api/health: "ok" (serwer z trasami /hook/*, który trzyma pytania i plany z PermissionRequest
    — controlBridge.terminalDialogs w /api/capabilities), "stale" (trasy /hook/* są, ale kod sprzed S0:
    pytania i plany zobaczysz tylko w terminalu, bez zawieszeń; także 404 z /api/capabilities),
    "unknown" (trasy /hook/* są, ale /api/capabilities nie odpowiedziało: przekroczony czas albo zerwane
    połączenie — wersji nie da się potwierdzić), "old" (odpowiada, ale bez tras hooków: stary kod
    tablicy albo obcy serwer), "none" (nic nie nasłuchuje)."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def get(path):
        with opener.open("http://127.0.0.1:%d%s" % (port, path), timeout=timeout) as response:
            return json.loads(response.read(65536).decode("utf-8"))
    try:
        data = get("/api/health")
    except urllib.error.HTTPError as error:
        error.close()
        return "old"
    except (urllib.error.URLError, OSError):
        return "none"
    except ValueError:
        return "old"
    if not (isinstance(data, dict) and isinstance(data.get("hooks"), dict)):
        return "old"
    try:
        caps = get("/api/capabilities")
    except urllib.error.HTTPError as error:
        error.close()
        return "stale"  # serwer odpowiedział błędem (np. 404): trasy sprzed handshake'u
    except ValueError:
        return "stale"
    except (urllib.error.URLError, OSError):
        return "unknown"  # czas minął albo połączenie zerwane — nie wiemy, jaki to kod
    bridge = caps.get("controlBridge") if isinstance(caps, dict) else None
    return "ok" if isinstance(bridge, dict) and bridge.get("terminalDialogs") is True else "stale"


# ── Program ─────────────────────────────────────────────────────────────────────────────


def default_python():
    if os.path.isfile(DEFAULT_PYTHON) and os.access(DEFAULT_PYTHON, os.X_OK):
        # Bez realpath: ścieżka przez dowiązanie brew przetrwa aktualizację Pythona,
        # a zaufanie Codexa liczy hash z treści wpisu.
        return DEFAULT_PYTHON
    return sys.executable


def parse_args(argv):
    parser = argparse.ArgumentParser(
        prog="install-dock-hooks.py",
        description="Hooki tablicy agentów (Claude Code, opcjonalnie Codex). Domyślnie podgląd.")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--install", action="store_true", help="zapisz zmiany pokazane w podglądzie")
    mode.add_argument("--uninstall", action="store_true", help="usuń wpisy MC_DOCK=2 i MC_DESK_BOARD=1")
    parser.add_argument("--preview", action="store_true", help="tylko podgląd (domyślne bez --install)")
    parser.add_argument("--codex", action="store_true", help="także globalny ~/.codex/hooks.json")
    parser.add_argument("--force-offline", action="store_true",
                        help="instaluj mimo serwera bez tras /hook/* na --port (stary kod tablicy)")
    home = Path.home()
    parser.add_argument("--claude-settings", type=Path, default=home / ".claude/settings.json")
    parser.add_argument("--claude-local-settings", type=Path, default=home / ".claude/settings.local.json")
    parser.add_argument("--codex-hooks", type=Path, default=home / ".codex/hooks.json")
    parser.add_argument("--client-dir", type=Path, default=home / ".modular-context/dock")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    parser.add_argument("--python", default=None, help="absolutna ścieżka pythona w poleceniach shima")
    args = parser.parse_args(argv)
    if not 1 <= args.port <= 65535:
        parser.error("--port musi być w zakresie 1..65535")
    if args.python is None:
        args.python = default_python()
    if not os.path.isabs(args.python):
        parser.error("--python musi być ścieżką absolutną")
    return args


def absolute(path):
    return path.expanduser().absolute()


def shim_status(target, source_bytes):
    if target.is_symlink():
        raise Refusal("shim jest dowiązaniem: " + str(target))
    if not target.exists():
        return "nowy"
    return "aktualny" if target.read_bytes() == source_bytes else "zmieniony"


def other_claude_files(claude_path, local_path):
    """Pozostałe znane pliki ustawień Claude Code: settings.json i settings.local.json z katalogu
    --claude-settings oraz --claude-local-settings — zawsze, niezależnie od pliku zapisu."""
    out = []
    for path in (claude_path.parent / "settings.json", claude_path.parent / "settings.local.json", local_path):
        path = absolute(path)
        if path != claude_path and path not in out:
            out.append(path)
    return out


def uninstall_hint(path):
    return "install-dock-hooks.py --claude-settings " + shlex.quote(str(path)) + " --uninstall"


def run(argv):
    args = parse_args(argv)
    uninstall = args.uninstall
    write = (args.install or args.uninstall) and not args.preview
    client_dir = absolute(args.client_dir)
    backups_dir = client_dir / "backups"
    state_path = client_dir / "install-state.json"
    claude_path = absolute(args.claude_settings)
    local_path = absolute(args.claude_local_settings)
    codex_path = absolute(args.codex_hooks)
    shim_target = client_dir / "dock-hook.py"
    sha_target = client_dir / "dock-hook.sha256"
    state = read_state(state_path)
    record = lambda path: state["files"].get(str(path))

    # 1. Preflight: parsowanie i plany wszystkich plików, bez zapisu.
    source_bytes = SHIM_SOURCE.read_bytes()
    sha = hashlib.sha256(source_bytes).hexdigest()
    claude_plan = plan_target(claude_path, None if uninstall else claude_groups(args.port, args.python, client_dir),
                              create=not uninstall, record=record(claude_path))
    codex_plan = None
    if args.codex:
        codex_plan = plan_target(codex_path, None if uninstall else codex_groups(args.port, args.python, client_dir),
                                 create=not uninstall, record=record(codex_path))
    elif uninstall and codex_path.exists():
        # Odinstalowanie sprząta też Codexa (bez --codex nieczytelny plik Codexa nie blokuje Claude).
        try:
            codex_plan = plan_target(codex_path, None, create=False, record=record(codex_path))
        except (ValueError, Refusal) as error:
            print("ostrzeżenie: pomijam " + str(codex_path) + " (" + str(error) + ")", file=sys.stderr)
    # Pozostałe pliki ustawień Claude: stary wpis albo drugi zestaw = podwójne decyzje.
    others = []
    for path in other_claude_files(claude_path, local_path):
        _bytes, data = read_json(path)
        others.append((path, count_legacy(data), count_ours_current(data)))
    if not uninstall:
        for path, legacy, _ours in others:
            if legacy:
                raise Refusal("stary wpis MC_DESK_BOARD w " + str(path) + " — najpierw usuń go: " + uninstall_hint(path))
        for path, _legacy, ours in others:
            if ours:
                raise Refusal("wpisy MC_DOCK=2 (" + str(ours) + ") także w " + str(path)
                              + " — Claude Code wysłałby zdarzenia i decyzje dwa razy; najpierw: " + uninstall_hint(path))
        if count_legacy(claude_plan.new_data):
            raise Refusal("stary wpis MC_DESK_BOARD zostałby w " + str(claude_path))
    else:
        for path, legacy, ours in others:
            if legacy or ours:
                print("ostrzeżenie: wpisy tablicy (" + str(legacy + ours) + ") zostają w " + str(path)
                      + " — usuń: " + uninstall_hint(path), file=sys.stderr)
    status = None if uninstall else shim_status(shim_target, source_bytes)
    if not uninstall and sha_target.is_symlink():
        raise Refusal("plik sha256 jest dowiązaniem: " + str(sha_target))
    plans = [plan for plan in (codex_plan, claude_plan) if plan is not None]
    server = None if uninstall else probe_server(args.port)
    server_note = {
        "ok": "serwer tablicy na porcie %d ma trasy /hook/*" % args.port,
        "none": "na porcie %d nic nie nasłuchuje — hooki zadziałają po starcie demona albo pluginu "
                "(do tego czasu Claude Code przechodzi fail-open)" % args.port,
        "old": "na porcie %d działa serwer bez tras /hook/* (stary kod tablicy) — po instalacji tablica "
               "przestanie dostawać decyzje do przeładowania pluginu albo startu dockd" % args.port,
        "stale": "na porcie %d działa starszy kod tablicy — do przeładowania pluginu albo restartu dockd "
                 "pytania i plany będą tylko w terminalu agenta (bez zawieszeń)" % args.port,
        "unknown": "na porcie %d serwer tablicy nie potwierdził wersji (brak odpowiedzi z /api/capabilities) — "
                   "jeśli to starszy kod, pytania i plany będą tylko w terminalu agenta (bez zawieszeń)" % args.port,
    }.get(server)

    if not write:
        for plan in plans:
            print("=== " + str(plan.path) + " (" + plan.status() + ")")
            text = plan.diff()
            if text:
                sys.stdout.write(text if text.endswith("\n") else text + "\n")
        if status is not None:
            print("shim: " + str(shim_target) + " (" + status + ") sha256 " + sha)
        if server_note:
            print("serwer: " + server_note)
        print("Podgląd — nic nie zapisano. Zatwierdź: " + ("--uninstall" if uninstall else "--install"))
        return 0

    if uninstall:
        changed = [plan for plan in plans if commit_plan(plan, backups_dir)]
        for plan in changed:
            if plan.delete and record(plan.path) and record(plan.path).get("dir"):
                try:
                    plan.path.parent.rmdir()  # tylko pusty katalog utworzony przez instalator
                except OSError:
                    pass
        for plan in plans:
            state["files"].pop(str(plan.path), None)
        if changed and client_dir.exists():
            write_state(state_path, state)
        if not changed:
            print("Brak wpisów tablicy do usunięcia — bez zmian.")
        else:
            print("Usunięto hooki tablicy z: " + ", ".join(str(plan.path) for plan in changed)
                  + ". Shim zostaje. Zrestartuj sesje Claude Code.")
        return 0

    if server == "old" and not args.force_offline:
        raise Refusal(server_note + ". Przeładuj plugin (albo uruchom dockd) i powtórz; wymuszenie: --force-offline")
    if server_note and server != "ok":
        print("ostrzeżenie: " + server_note, file=sys.stderr)

    # 2. Shim i plik sha, potem Codex, na końcu Claude (hooki nigdy nie wskazują brakującego shima).
    ensure_dir(client_dir)
    shim_changed = status != "aktualny"
    if status == "zmieniony":
        write_backup(backups_dir, backup_label(shim_target), shim_target.read_bytes(), shim_target)
    if shim_changed:
        atomic_write(shim_target, source_bytes)
    else:
        os.chmod(shim_target, 0o600)
    sha_line = (sha + "\n").encode("ascii")
    if not sha_target.exists() or sha_target.read_bytes() != sha_line:
        atomic_write(sha_target, sha_line)
    codex_changed = codex_plan is not None and commit_plan(codex_plan, backups_dir)
    claude_changed = commit_plan(claude_plan, backups_dir)
    before_state = serialize(state)
    for plan in plans:
        if plan.created is not None and count_ours_current(plan.new_data):
            table = [e for e, _m, _r, _t in CLAUDE_TABLE] if plan is claude_plan else list(CODEX_EVENTS)
            state["files"][str(plan.path)] = merge_record(record(plan.path), plan, table)
    if serialize(state) != before_state:
        write_state(state_path, state)
    if not (shim_changed or codex_changed or claude_changed):
        print("Hooki tablicy już zainstalowane — bez zmian.")
        return 0
    counts = "Claude: " + str(count_ours_current(claude_plan.new_data))
    if codex_plan is not None:
        counts += ", Codex: " + str(count_ours_current(codex_plan.new_data))
    message = ("Zainstalowano hooki tablicy (" + counts + "). Zrestartuj sesje Claude Code; "
               "w Codexie zatwierdź hooki przez /hooks.")
    if codex_changed and codex_plan.had_ours:
        message += " Zmiana polecenia w Codexie unieważnia wcześniejsze zatwierdzenie."
    print(message)
    return 0


def main(argv=None):
    try:
        return run(sys.argv[1:] if argv is None else argv)
    except Refusal as error:
        print("ODMOWA: " + str(error), file=sys.stderr)
        return 2
    except ValueError as error:
        print("BŁĄD: " + str(error), file=sys.stderr)
        return 3
    except (OSError, RuntimeError) as error:
        if isinstance(error, RuntimeError):
            detail = str(error)
        else:
            filename = getattr(error, "filename", None)
            detail = type(error).__name__ + (": " + str(filename) if filename else "")
        print("BŁĄD: " + detail, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
