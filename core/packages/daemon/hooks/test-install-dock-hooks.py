#!/usr/bin/env python3
"""Testy instalatora hooków (install-dock-hooks.py) wyłącznie na katalogach tymczasowych:
HOME podmieniony na katalog testu, każda ścieżka podana flagą. Uruchamiane z `npm run test`
pakietu @mc/daemon (scripts/test.mjs) po test-dock-hook.py."""
import hashlib
import http.server
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time
import tempfile
import threading
import unittest

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
INSTALLER = HERE / "install-dock-hooks.py"
SHIM = HERE / "dock-hook.py"
spec = importlib.util.spec_from_file_location("installer", INSTALLER)
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)

PORT = 47897
PY = sys.executable
HEADERS = {"X-MC-Dock": "1", "X-MC-Dock-Install": "2", "X-MC-Terminal": "$MC_TERMINAL_ID",
           "X-MC-Term-Session": "$TERM_SESSION_ID", "X-MC-Term-Program": "$TERM_PROGRAM"}
ENV_VARS = ["MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM"]
OBSERVE = ["UserPromptSubmit", "Stop", "StopFailure", "SubagentStart", "SubagentStop", "PreCompact", "PostCompact"]
LEGACY = "MC_DESK_BOARD=1 /opt/homebrew/opt/python@3.14/bin/python3.14 /Users/x/.modular-context/dock/dock-hook.py --port 47823"


def expected_claude(port, client):
    """Wzorzec 13 grup zbudowany w teście (niezależnie od tabeli instalatora). S0: bez PreToolUse."""
    def http(route, timeout):
        return {"type": "http", "url": "http://127.0.0.1:%d/hook/%s" % (port, route), "timeout": timeout,
                "headers": dict(HEADERS), "allowedEnvVars": list(ENV_VARS)}
    command = "MC_DOCK=2 %s %s/dock-hook.py --observe --agent claude --port %d" % (PY, client, port)
    out = [("PermissionRequest", {"matcher": "*", "hooks": [http("decide", 620)]}),
           ("SessionStart", {"matcher": "startup|resume|clear|compact|fork",
                             "hooks": [{"type": "command", "command": command, "async": True, "timeout": 5}]})]
    out += [(event, {"hooks": [http("observe", 5)]}) for event in OBSERVE]
    out.append(("SessionEnd", {"hooks": [http("observe", 1)]}))
    out.append(("Notification", {"matcher": "permission_prompt|idle_prompt|agent_needs_input|agent_completed",
                                 "hooks": [http("observe", 5)]}))
    out += [(event, {"matcher": "*", "hooks": [http("observe-lite", 5)]}) for event in ("PostToolUse", "PostToolUseFailure")]
    return out


def legacy_group(matcher):
    return {"matcher": matcher, "hooks": [{"type": "command", "command": LEGACY, "timeout": 620}]}


def foreign_fixture():
    """Stare wpisy + cudze hooki (grupa mieszana stary+obcy, obce Stop i PreToolUse:Write, inne klucze)."""
    return {
        "model": "sonnet",
        "permissions": {"ask": ["Bash"]},
        "hooks": {
            "Stop": [{"hooks": [{"type": "command", "command": "obcy-stop"}]}],
            "PreToolUse": [
                {"matcher": "Write", "hooks": [{"type": "command", "command": "obcy-guard"}]},
                {"matcher": "AskUserQuestion|ExitPlanMode", "hooks": [
                    {"type": "command", "command": "obcy-ask", "timeout": 3},
                    {"type": "command", "command": LEGACY, "timeout": 620}]},
            ],
            "PermissionRequest": [legacy_group("*")],
        },
        "env": {"FOO": "1"},
    }


def foreign_cleaned():
    """foreign_fixture bez starych wpisów — stan, do którego wraca --uninstall."""
    data = foreign_fixture()
    data["hooks"]["PreToolUse"][1]["hooks"] = [{"type": "command", "command": "obcy-ask", "timeout": 3}]
    del data["hooks"]["PermissionRequest"]
    return data


def dump(data):
    return (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode("utf-8")


class Sandbox:
    def __init__(self, folder):
        self.root = Path(folder)
        self.claude = self.root / "claude/settings.json"
        self.local = self.root / "claude/settings.local.json"
        self.codex = self.root / "codex/hooks.json"
        self.client = self.root / "client"
        self.claude.parent.mkdir()

    def run(self, *extra, port=PORT, claude=None, local=None):
        env = dict(os.environ, HOME=str(self.root / "home"))
        cmd = [sys.executable, str(INSTALLER), "--claude-settings", str(claude or self.claude),
               "--claude-local-settings", str(local or self.local), "--codex-hooks", str(self.codex),
               "--client-dir", str(self.client), "--port", str(port), "--python", PY, *extra]
        return subprocess.run(cmd, capture_output=True, text=True, timeout=20, env=env)

    def backups(self):
        """Kopie *.bak (bez plików .bak.path z pełną ścieżką źródła)."""
        folder = self.client / "backups"
        return sorted(p for p in folder.iterdir() if p.name.endswith(".bak")) if folder.exists() else []

    def snapshot(self):
        """Wszystkie pliki w piaskownicy (ścieżka → bajty) — do „nic nie zapisano"."""
        return {str(p): p.read_bytes() for p in self.root.rglob("*") if p.is_file()}


def mode(path):
    return stat.S_IMODE(path.stat().st_mode)


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="mc-install-test-")
        self.box = Sandbox(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def assertOk(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_clean_file_gets_full_table(self):
        result = self.box.run("--install")
        self.assertOk(result)
        data = json.loads(self.box.claude.read_text())
        expected = expected_claude(PORT, self.box.client)
        self.assertEqual(list(data["hooks"].keys()), [event for event, _ in expected])
        for event, group in expected:
            self.assertEqual(data["hooks"][event], [group], event)
        self.assertEqual(data["hooks"]["SessionEnd"][0]["hooks"][0]["timeout"], 1)
        self.assertTrue(data["hooks"]["PostToolUse"][0]["hooks"][0]["url"].endswith("/hook/observe-lite"))
        self.assertEqual(sum(len(g[0]["hooks"]) for g in data["hooks"].values()), 13)
        self.assertNotIn("PreToolUse", data["hooks"], "pytania i plany idą przez PermissionRequest")
        self.assertIn("Zainstalowano hooki tablicy (Claude: 13).", result.stdout)
        self.assertIn("zrestartuj sesje claude code", result.stdout.lower())
        self.assertIn("/hooks", result.stdout)
        self.assertEqual(self.box.claude.read_bytes(), dump(data))
        self.assertEqual((self.box.client / "dock-hook.py").read_bytes(), SHIM.read_bytes())
        self.assertEqual((self.box.client / "dock-hook.sha256").read_text(),
                         hashlib.sha256(SHIM.read_bytes()).hexdigest() + "\n")
        self.assertEqual(self.box.backups(), [], "brak pliku = brak kopii")
        self.assertFalse(self.box.codex.exists(), "bez --codex plik Codexa nie powstaje")

    def test_old_entries_removed_foreign_kept_in_place(self):
        self.box.claude.write_bytes(dump(foreign_fixture()))
        self.assertOk(self.box.run("--install"))
        data = json.loads(self.box.claude.read_text())
        text = json.dumps(data)
        self.assertNotIn("MC_DESK_BOARD", text)
        self.assertEqual(list(data.keys()), ["model", "permissions", "hooks", "env"])
        self.assertEqual((data["model"], data["permissions"], data["env"]), ("sonnet", {"ask": ["Bash"]}, {"FOO": "1"}))
        hooks = data["hooks"]
        # Obce zdarzenia zostają na swoich miejscach; zdarzenie opróżnione z samych starych wpisów
        # (PermissionRequest) wraca w kolejności tabeli.
        self.assertEqual(list(hooks.keys())[:2], ["Stop", "PreToolUse"])
        self.assertEqual(hooks["Stop"][0], {"hooks": [{"type": "command", "command": "obcy-stop"}]})
        self.assertEqual(hooks["PreToolUse"][0], {"matcher": "Write", "hooks": [{"type": "command", "command": "obcy-guard"}]})
        self.assertEqual(hooks["PreToolUse"][1], {"matcher": "AskUserQuestion|ExitPlanMode",
                                                  "hooks": [{"type": "command", "command": "obcy-ask", "timeout": 3}]})
        expected = dict(expected_claude(PORT, self.box.client))
        self.assertEqual(len(hooks["PreToolUse"]), 2, "w PreToolUse tylko cudze grupy")
        self.assertEqual(hooks["Stop"][1], expected["Stop"], "nasze na końcu listy")
        self.assertEqual(hooks["PermissionRequest"], [expected["PermissionRequest"]])
        self.assertEqual(installer.count_ours_current(data), 13)

    def test_install_twice_is_byte_identical_with_one_backup(self):
        self.box.claude.write_bytes(dump(foreign_fixture()))
        self.assertOk(self.box.run("--install"))
        first = self.box.claude.read_bytes()
        shim_mtime = (self.box.client / "dock-hook.py").stat().st_mtime_ns
        second = self.box.run("--install")
        self.assertOk(second)
        self.assertIn("bez zmian", second.stdout)
        self.assertEqual(self.box.claude.read_bytes(), first)
        self.assertEqual(len(self.box.backups()), 1)
        self.assertEqual((self.box.client / "dock-hook.py").stat().st_mtime_ns, shim_mtime)
        # Czysta funkcja: install(install(x)) == install(x).
        groups = installer.claude_groups(PORT, PY, self.box.client)
        once = installer.plan_file(foreign_fixture(), groups)
        self.assertEqual(installer.serialize(installer.plan_file(once, groups)), installer.serialize(once))

    def test_uninstall_restores_fixture_without_old_entries(self):
        self.box.claude.write_bytes(dump(foreign_fixture()))
        self.assertOk(self.box.run("--install"))
        result = self.box.run("--uninstall")
        self.assertOk(result)
        self.assertEqual(self.box.claude.read_bytes(), dump(foreign_cleaned()))
        self.assertTrue((self.box.client / "dock-hook.py").exists(), "shim zostaje")
        self.assertEqual(len(self.box.backups()), 2)
        again = self.box.run("--uninstall")
        self.assertOk(again)
        self.assertIn("bez zmian", again.stdout)
        self.assertEqual(len(self.box.backups()), 2)
        # Czysty plik: install → uninstall daje pusty obiekt bez klucza hooks.
        self.box.claude.write_bytes(b'{"model": "opus"}\n')
        self.assertOk(self.box.run("--install"))
        self.assertOk(self.box.run("--uninstall"))
        self.assertEqual(json.loads(self.box.claude.read_text()), {"model": "opus"})
        # Uninstall bez pliku nie tworzy pliku.
        self.box.claude.unlink()
        self.assertOk(self.box.run("--uninstall"))
        self.assertFalse(self.box.claude.exists())

    def test_uninstall_preview_writes_nothing(self):
        self.box.claude.write_bytes(dump(foreign_fixture()))
        before = self.box.snapshot()
        result = self.box.run("--uninstall", "--preview")
        self.assertOk(result)
        self.assertIn("MC_DESK_BOARD", result.stdout)
        self.assertEqual(self.box.snapshot(), before)

    def test_refuses_when_old_entry_stays_in_local_settings(self):
        self.box.claude.write_bytes(dump(foreign_fixture()))
        self.box.local.write_bytes(dump({"hooks": {"PermissionRequest": [legacy_group("*")]}}))
        before = self.box.snapshot()
        for extra in (("--install",), ()):
            result = self.box.run(*extra)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertIn("ODMOWA: stary wpis MC_DESK_BOARD w " + str(self.box.local), result.stderr)
            self.assertIn("--claude-settings " + str(self.box.local) + " --uninstall", result.stderr)
        self.assertEqual(self.box.snapshot(), before)
        self.assertFalse(self.box.client.exists(), "ani shima, ani katalogu backups")
        # Zamiana ról: settings.json nadal ma stary wpis → odmowa.
        swapped = self.box.run("--install", claude=self.box.local, local=self.box.claude)
        self.assertEqual(swapped.returncode, 2)
        self.assertEqual(self.box.snapshot(), before)
        # Wyjście: --uninstall na pliku local (przy obcym starym wpisie tylko ostrzeżenie), potem instalacja.
        cleared = self.box.run("--uninstall", claude=self.box.local, local=self.box.claude)
        self.assertOk(cleared)
        self.assertIn("ostrzeżenie: wpisy tablicy (2) zostają w " + str(self.box.claude), cleared.stderr)
        self.assertIn("--claude-settings " + str(self.box.claude) + " --uninstall", cleared.stderr)
        self.assertNotIn("MC_DESK_BOARD", self.box.local.read_text())
        self.assertOk(self.box.run("--install"))
        self.assertNotIn("MC_DESK_BOARD", self.box.claude.read_text())

    def test_refuses_install_into_local_while_settings_json_has_old_entry(self):
        """Review e6: zapis do settings.local.json nie może ominąć starego wpisu w settings.json,
        nawet gdy --claude-local-settings wskazuje ten sam plik co --claude-settings."""
        self.box.claude.write_bytes(dump(foreign_fixture()))
        self.box.local.write_bytes(dump({"hooks": {"PermissionRequest": [legacy_group("*")]}}))
        before = self.box.snapshot()
        result = self.box.run("--install", claude=self.box.local, local=self.box.local)
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("ODMOWA: stary wpis MC_DESK_BOARD w " + str(self.box.claude), result.stderr)
        self.assertIn("--claude-settings " + str(self.box.claude) + " --uninstall", result.stderr)
        self.assertEqual(self.box.snapshot(), before)
        # Po sprzątnięciu settings.json instalacja do local przechodzi, a domyślna potem odmawia
        # (pełny zestaw MC_DOCK=2 w local = podwójne decyzje).
        self.assertOk(self.box.run("--uninstall"))
        self.assertOk(self.box.run("--install", claude=self.box.local, local=self.box.local))
        second = self.box.run("--install")
        self.assertEqual(second.returncode, 2, second.stdout + second.stderr)
        self.assertIn("ODMOWA: wpisy MC_DOCK=2 (13) także w " + str(self.box.local), second.stderr)
        self.assertEqual(installer.count_ours_current(json.loads(self.box.claude.read_text())), 0)

    def test_refuses_second_full_set_in_local(self):
        self.box.local.write_bytes(dump(installer.plan_file({}, installer.claude_groups(PORT, PY, self.box.client))))
        before = self.box.snapshot()
        result = self.box.run("--install")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("Claude Code wysłałby zdarzenia i decyzje dwa razy", result.stderr)
        self.assertIn("--claude-settings " + str(self.box.local) + " --uninstall", result.stderr)
        self.assertEqual(self.box.snapshot(), before)
        # Odinstalowanie settings.json ostrzega o zestawie w local.
        self.box.claude.write_bytes(b"{}\n")
        warn = self.box.run("--uninstall")
        self.assertOk(warn)
        self.assertIn("ostrzeżenie: wpisy tablicy (13) zostają w " + str(self.box.local), warn.stderr)

    def test_uninstall_restores_pre_install_shape(self):
        """Review e1: puste zdarzenie i pusty obiekt hooks wracają; plik i katalog utworzone przez
        instalator znikają; cudze klucze nietknięte."""
        for original in ({"model": "x", "hooks": {"Stop": [], "PreToolUse": [{"matcher": "W", "hooks": [{"type": "command", "command": "obcy"}]}]}},
                         {"hooks": {}}, {"model": "x"}):
            self.box.claude.write_bytes(dump(original))
            self.assertOk(self.box.run("--install"))
            self.assertOk(self.box.run("--install", port=PORT + 1))  # reinstalacja nie gubi pamięci „utworzone przez nas"
            self.assertOk(self.box.run("--uninstall"))
            self.assertEqual(self.box.claude.read_bytes(), dump(original), original)
        self.assertFalse((self.box.client / "install-state.json").exists(), "stan pusty po odinstalowaniu")
        # Plik i katalog Codexa utworzone przez instalator: po --uninstall (bez --codex) znikają.
        self.assertFalse(self.box.codex.parent.exists())
        self.assertOk(self.box.run("--install", "--codex"))
        self.assertEqual(mode(self.box.codex.parent), 0o700)
        self.assertOk(self.box.run("--uninstall"))
        self.assertFalse(self.box.codex.exists())
        self.assertFalse(self.box.codex.parent.exists())
        # Plik ustawień utworzony przez instalator: po odinstalowaniu usunięty (kopia w backups).
        self.box.claude.unlink()
        self.assertOk(self.box.run("--install"))
        result = self.box.run("--uninstall")
        self.assertOk(result)
        self.assertFalse(self.box.claude.exists())
        self.assertTrue(self.box.claude.parent.exists(), "katalog istniał przed instalacją")

    def test_uninstall_without_codex_flag_cleans_codex(self):
        self.box.codex.parent.mkdir()
        foreign = {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "obcy-codex"}]}]}}
        self.box.codex.write_bytes(dump(foreign))
        self.assertOk(self.box.run("--install", "--codex"))
        preview = self.box.run("--uninstall", "--preview")
        self.assertIn("=== " + str(self.box.codex) + " (zmiana)", preview.stdout)
        result = self.box.run("--uninstall")
        self.assertOk(result)
        self.assertIn(str(self.box.codex), result.stdout)
        self.assertEqual(self.box.codex.read_bytes(), dump(foreign))
        # Nieczytelny hooks.json Codexa nie blokuje odinstalowania Claude.
        self.assertOk(self.box.run("--install"))
        self.box.codex.write_text("{nie json")
        broken = self.box.run("--uninstall")
        self.assertOk(broken)
        self.assertIn("ostrzeżenie: pomijam " + str(self.box.codex), broken.stderr)
        self.assertFalse(self.box.claude.exists(), "settings.json utworzony przez instalator — usunięty")

    def test_codex_file(self):
        self.box.codex.parent.mkdir()
        foreign = {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "obcy-codex"}]}]}}
        self.box.codex.write_bytes(dump(foreign))
        result = self.box.run("--install", "--codex")
        self.assertOk(result)
        self.assertIn("Claude: 13, Codex: 6", result.stdout)
        data = json.loads(self.box.codex.read_text())
        command = "MC_DOCK=2 %s %s/dock-hook.py --observe --agent codex --port %d" % (PY, self.box.client, PORT)
        self.assertEqual(data["hooks"]["Stop"][0], foreign["hooks"]["Stop"][0])
        events = ["SessionStart", "UserPromptSubmit", "Stop", "SessionEnd", "Interrupt", "PermissionRequest"]
        self.assertEqual(list(data["hooks"].keys()), ["Stop"] + [e for e in events if e != "Stop"])
        for event in events:
            ours = [g for g in data["hooks"][event] if installer.is_ours(g["hooks"][0])]
            self.assertEqual(len(ours), 1, event)
            hook = ours[0]["hooks"][0]
            if event == "PermissionRequest":
                # Zgoda Codexa: hook synchroniczny, shim czeka na decyzję z widgetu (--wait).
                self.assertEqual(hook, {"type": "command", "command": command + " --wait 3>&1", "timeout": 45})
            else:
                self.assertEqual(hook, {"type": "command", "command": command, "timeout": 5, "async": True})
            self.assertEqual(ours[0].get("matcher"), "*" if event == "PermissionRequest" else None)
        self.assertEqual(mode(self.box.codex), 0o600)
        first = self.box.codex.read_bytes()
        self.assertOk(self.box.run("--install", "--codex"))
        self.assertEqual(self.box.codex.read_bytes(), first, "idempotencja")
        # Zmiana portu: jedno zdanie o unieważnieniu zatwierdzenia.
        moved = self.box.run("--install", "--codex", port=47898)
        self.assertOk(moved)
        self.assertIn("unieważnia", moved.stdout)
        self.assertOk(self.box.run("--uninstall", "--codex", port=47898))
        self.assertEqual(json.loads(self.box.codex.read_text()), foreign)

    def test_codex_file_untouched_without_flag(self):
        self.box.codex.parent.mkdir()
        self.box.codex.write_text("{nie json")
        self.assertOk(self.box.run("--install"))
        self.assertEqual(self.box.codex.read_text(), "{nie json")
        self.assertEqual(self.box.run("--install", "--codex").returncode, 3)

    def test_preview_writes_nothing_and_shows_diff(self):
        self.box.claude.write_bytes(dump(foreign_fixture()))
        before = self.box.snapshot()
        result = self.box.run()
        self.assertOk(result)
        self.assertIn("=== " + str(self.box.claude) + " (zmiana)", result.stdout)
        self.assertRegex(result.stdout, r'(?m)^-\s+"command": "MC_DESK_BOARD=1 ')
        self.assertRegex(result.stdout, r'(?m)^\+\s+"url": "http://127\.0\.0\.1:%d/hook/decide"' % PORT)
        self.assertRegex(result.stdout, r"shim: .*/dock-hook\.py \(nowy\) sha256 [0-9a-f]{64}")
        self.assertIn("Podgląd — nic nie zapisano. Zatwierdź: --install", result.stdout)
        self.assertEqual(self.box.snapshot(), before)
        self.assertFalse(self.box.client.exists())
        # Podgląd po instalacji: bez zmian.
        self.assertOk(self.box.run("--install"))
        again = self.box.run("--preview")
        self.assertIn("(bez zmian)", again.stdout)
        self.assertIn("(aktualny)", again.stdout)

    def test_permissions(self):
        self.box.claude.write_bytes(dump(foreign_fixture()))
        os.chmod(self.box.claude, 0o644)
        self.assertOk(self.box.run("--install", "--codex"))
        for path in (self.box.claude, self.box.codex, self.box.client / "dock-hook.py",
                     self.box.client / "dock-hook.sha256", *self.box.backups()):
            self.assertEqual(mode(path), 0o600, path)
        for path in (self.box.client, self.box.client / "backups"):
            self.assertEqual(mode(path), 0o700, path)

    def test_backup_bytes_and_name(self):
        original = dump(foreign_fixture()).replace(b"  ", b"    ")  # inne formatowanie niż nasze
        self.box.claude.write_bytes(original)
        self.assertOk(self.box.run("--install"))
        backups = self.box.backups()
        self.assertEqual(len(backups), 1)
        tag = hashlib.sha256(str(self.box.claude).encode()).hexdigest()[:8]
        self.assertRegex(backups[0].name, r"^settings\.json-%s-\d{8}T\d{6}\.\d{6}Z\.bak$" % tag)
        self.assertEqual(backups[0].read_bytes(), original)
        self.assertEqual(Path(str(backups[0]) + ".path").read_text(), str(self.box.claude) + "\n")
        # settings.local.json ma inną nazwę kopii niż settings.json.
        self.box.local.write_bytes(dump({"model": "x"}))
        self.assertOk(self.box.run("--uninstall"))
        self.assertOk(self.box.run("--install", claude=self.box.local, local=self.box.local))
        names = [p.name for p in self.box.backups()]
        self.assertTrue(any(n.startswith("settings.local.json-") for n in names), names)

    def test_changed_shim_is_backed_up_and_diff_paths_clean(self):
        self.box.client.mkdir(mode=0o700)
        old = b"# stary shim v1\n"
        (self.box.client / "dock-hook.py").write_bytes(old)
        self.box.claude.write_bytes(dump(foreign_fixture()))
        preview = self.box.run()
        self.assertIn("(zmieniony)", preview.stdout)
        self.assertNotIn("a//", preview.stdout)
        self.assertIn("--- " + str(self.box.claude) + " (teraz)", preview.stdout)
        self.assertOk(self.box.run("--install"))
        shims = [p for p in self.box.backups() if p.name.startswith("dock-hook.py-")]
        self.assertEqual(len(shims), 1)
        self.assertEqual(shims[0].read_bytes(), old)
        self.assertEqual(mode(shims[0]), 0o600)

    def test_port_change_leaves_single_set(self):
        self.assertOk(self.box.run("--install"))
        self.assertOk(self.box.run("--install", port=47899))
        data = json.loads(self.box.claude.read_text())
        self.assertEqual(installer.count_ours_current(data), 13)
        text = json.dumps(data)
        self.assertNotIn(":%d/" % PORT, text)
        self.assertNotIn("--port %d" % PORT, text)
        self.assertIn("http://127.0.0.1:47899/hook/decide", text)

    def test_bad_json_and_symlink(self):
        self.box.claude.write_text("{nie json")
        result = self.box.run("--install")
        self.assertEqual(result.returncode, 3, result.stderr)
        self.box.claude.write_text('{"hooks": []}')
        self.assertEqual(self.box.run("--install").returncode, 3)
        self.box.claude.write_text('{"hooks": {"Stop": [{"matcher": "x"}]}}')
        self.assertEqual(self.box.run("--install").returncode, 3)
        self.box.claude.unlink()
        target = self.box.root / "real.json"
        target.write_text("{}")
        self.box.claude.symlink_to(target)
        result = self.box.run("--install")
        self.assertEqual(result.returncode, 2)
        self.assertIn("dowiązaniem", result.stderr)
        self.assertEqual(target.read_text(), "{}")
        self.assertEqual(self.box.run("--port", "70000").returncode, 2)

    def test_default_python_is_not_resolved(self):
        python = installer.default_python()
        if os.path.exists(installer.DEFAULT_PYTHON):
            self.assertEqual(python, installer.DEFAULT_PYTHON)
        else:
            self.assertEqual(python, sys.executable)

    def test_server_preflight(self):
        """Stary serwer tablicy (bez pola hooks w /api/health, albo 404) → odmowa bez --force-offline;
        nowy → bez ostrzeżeń; brak serwera → tylko ostrzeżenie."""
        def serve(body, status=200, caps=None, caps_delay=0.0, caps_status=None):
            class Handler(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    if self.path == "/api/capabilities" and caps_delay:
                        time.sleep(caps_delay)
                    out = caps if caps is not None and self.path == "/api/capabilities" else body
                    is_caps = self.path == "/api/capabilities"
                    self.send_response(caps_status if is_caps and caps_status else status)
                    self.send_header("Content-Type", "application/json")
                    self.end_headers()
                    self.wfile.write(out)

                def log_message(self, *args):
                    pass
            server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)
            return server.server_address[1]

        for old_port in (serve(b'{"ok": true, "pending": 0}'), serve(b"Not found", 404)):
            before = self.box.snapshot()
            refused = self.box.run("--install", port=old_port)
            self.assertEqual(refused.returncode, 2, refused.stdout + refused.stderr)
            self.assertIn("bez tras /hook/* (stary kod tablicy)", refused.stderr)
            self.assertIn("--force-offline", refused.stderr)
            self.assertEqual(self.box.snapshot(), before)
            self.assertIn("serwer: na porcie %d działa serwer bez tras /hook/*" % old_port, self.box.run(port=old_port).stdout)
            forced = self.box.run("--install", "--force-offline", port=old_port)
            self.assertOk(forced)
            self.assertIn("ostrzeżenie: na porcie %d działa serwer bez tras" % old_port, forced.stderr)
        new_port = serve(b'{"ok": true, "hooks": {"observed": 0}}',
                         caps=b'{"ok": true, "controlBridge": {"protocol": 1, "terminalDialogs": true}}')
        fresh = self.box.run("--install", port=new_port)
        self.assertOk(fresh)
        self.assertEqual(fresh.stderr, "")
        self.assertEqual(installer.probe_server(new_port), "ok")
        # S0: serwer z trasami /hook/*, ale sprzed S0 (bez terminalDialogs) — instalacja z ostrzeżeniem.
        stale_port = serve(b'{"ok": true, "hooks": {"observed": 0}}',
                           caps=b'{"ok": true, "controlBridge": {"protocol": 1, "respond": true}}')
        self.assertEqual(installer.probe_server(stale_port), "stale")
        stale = self.box.run("--install", port=stale_port)
        self.assertOk(stale)
        self.assertIn("ostrzeżenie: na porcie %d działa starszy kod tablicy" % stale_port, stale.stderr)
        # /api/capabilities nie odpowiada w czasie (zawieszony albo zajęty serwer) — nie twierdzimy,
        # że to stary kod: „unknown” z osobnym komunikatem, instalacja przechodzi.
        slow_port = serve(b'{"ok": true, "hooks": {"observed": 0}}',
                          caps=b'{"ok": true, "controlBridge": {"terminalDialogs": true}}', caps_delay=1.0)
        self.assertEqual(installer.probe_server(slow_port, timeout=0.2), "unknown")
        # 404 z /api/capabilities = serwer bez handshake'u → nadal „stale”.
        no_caps = serve(b'{"ok": true, "hooks": {"observed": 0}}', caps=b"Not found", caps_status=404)
        self.assertEqual(installer.probe_server(no_caps), "stale")
        none = self.box.run("--install")
        self.assertOk(none)
        self.assertIn("ostrzeżenie: na porcie %d nic nie nasłuchuje" % PORT, none.stderr)

    def _install_pre_s0(self, port=PORT):
        """Instalacja tabelą sprzed S0 (z PreToolUse AskUserQuestion|ExitPlanMode → decide) w procesie,
        tak jak zrobił ją poprzedni instalator: plik ustawień + install-state.json."""
        old_table = [("PreToolUse", "AskUserQuestion|ExitPlanMode", "decide", 620)] + list(installer.CLAUDE_TABLE)
        saved = installer.CLAUDE_TABLE
        installer.CLAUDE_TABLE = old_table
        try:
            args = ["--install", "--force-offline", "--claude-settings", str(self.box.claude),
                    "--claude-local-settings", str(self.box.local), "--codex-hooks", str(self.box.codex),
                    "--client-dir", str(self.box.client), "--port", str(port), "--python", PY]
            import contextlib
            import io
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(installer.main(args), 0)
        finally:
            installer.CLAUDE_TABLE = saved
        data = json.loads(self.box.claude.read_text())
        self.assertEqual(installer.count_ours_current(data), 14)
        self.assertEqual(data["hooks"]["PreToolUse"][-1]["matcher"], "AskUserQuestion|ExitPlanMode")
        return data

    def test_migration_from_pre_s0_install(self):
        """S0: ponowne --install na instalacji z PreToolUse(Ask|Plan) usuwa ten wpis bez ręcznej pracy;
        podgląd domyślnie nic nie zapisuje; odinstalowanie wraca do stanu sprzed pierwszej instalacji."""
        for original in ({"model": "x"},
                         {"model": "x", "hooks": {"PreToolUse": [{"matcher": "Write", "hooks": [{"type": "command", "command": "obcy"}]}]}},
                         {"hooks": {"PreToolUse": []}}):
            self.box.claude.write_bytes(dump(original))
            self._install_pre_s0()
            before = self.box.snapshot()
            preview = self.box.run()
            self.assertOk(preview)
            self.assertRegex(preview.stdout, r'(?m)^-\s+"matcher": "AskUserQuestion\|ExitPlanMode"')
            self.assertEqual(self.box.snapshot(), before, "podgląd nic nie zapisuje")
            migrated = self.box.run("--install")
            self.assertOk(migrated)
            data = json.loads(self.box.claude.read_text())
            self.assertEqual(installer.count_ours_current(data), 13)
            self.assertNotIn("AskUserQuestion|ExitPlanMode", json.dumps(data))
            if "PreToolUse" in original.get("hooks", {}):
                self.assertEqual(data["hooks"]["PreToolUse"], original["hooks"]["PreToolUse"], "cudze PreToolUse zostaje")
            else:
                self.assertNotIn("PreToolUse", data["hooks"], "zdarzenie utworzone przez instalator znika")
            state = json.loads((self.box.client / "install-state.json").read_text())
            self.assertNotIn("PreToolUse", state["files"][str(self.box.claude)]["events"])
            again = self.box.run("--install")
            self.assertIn("bez zmian", again.stdout)
            self.assertOk(self.box.run("--uninstall"))
            self.assertEqual(self.box.claude.read_bytes(), dump(original), original)

    def test_migration_without_install_state(self):
        """S0: migracja instalacji bez install-state.json (instalator sprzed rekordu stanu albo plik
        skasowany): wpis PreToolUse(Ask|Plan) znika, cudze grupy zostają, nowy rekord stanu nie ma
        PreToolUse, odinstalowanie zostawia wyłącznie cudze wpisy."""
        foreign = [{"matcher": "Write", "hooks": [{"type": "command", "command": "obcy"}]}]
        for original in ({"model": "x"}, {"model": "x", "hooks": {"PreToolUse": foreign}}):
            self.box.claude.write_bytes(dump(original))
            self._install_pre_s0()
            (self.box.client / "install-state.json").unlink()
            migrated = self.box.run("--install")
            self.assertOk(migrated)
            data = json.loads(self.box.claude.read_text())
            self.assertEqual(installer.count_ours_current(data), 13)
            self.assertNotIn("AskUserQuestion|ExitPlanMode", json.dumps(data))
            if "hooks" in original:
                self.assertEqual(data["hooks"]["PreToolUse"], foreign, "cudze PreToolUse zostaje")
            else:
                self.assertNotIn("PreToolUse", data["hooks"], "puste po naszym wpisie zdarzenie znika")
            state = json.loads((self.box.client / "install-state.json").read_text())
            self.assertNotIn("PreToolUse", state["files"][str(self.box.claude)]["events"])
            self.assertIn("bez zmian", self.box.run("--install").stdout)
            self.assertOk(self.box.run("--uninstall"))
            after = json.loads(self.box.claude.read_text()) if self.box.claude.exists() else {}
            self.assertEqual(installer.count_ours_current(after), 0)
            self.assertNotIn("X-MC-Dock-Install", json.dumps(after))
            self.assertEqual(after.get("model"), "x")
            self.assertEqual(after.get("hooks", {}).get("PreToolUse", []), foreign if "hooks" in original else [])

    def test_is_ours_recognition(self):
        self.assertTrue(installer.is_ours({"type": "command", "command": LEGACY}))
        self.assertTrue(installer.is_ours({"type": "command", "command": "MC_DOCK=2 /x/python3 /y --observe"}))
        self.assertTrue(installer.is_ours({"type": "http", "url": "http://127.0.0.1:1/hook/observe",
                                           "headers": {"X-MC-Dock-Install": "2"}}))
        self.assertFalse(installer.is_ours({"type": "http", "url": "http://127.0.0.1:1/hook/observe",
                                            "headers": {"X-MC-Dock": "1"}}), "cudzy http bez nagłówka instalacji")
        self.assertFalse(installer.is_ours({"type": "http", "url": "http://localhost:1/hook/observe",
                                            "headers": {"X-MC-Dock-Install": "2"}}))
        self.assertFalse(installer.is_ours({"type": "command", "command": "echo MC_DOCK=2 "}))


if __name__ == "__main__":
    unittest.main()
