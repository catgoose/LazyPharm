"""Offline tests for the LazyPharm SQLite importer and watcher.

Fixtures are produced by make_fixture.lua with the real addon modules and the
client's SavedVariables layout. Run:  python3 -m unittest discover -s LazyPharm/tools/tests
"""

import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parent
ADDON = TOOLS.parent
sys.path.insert(0, str(TOOLS))

import lazypharm_sync as sync  # noqa: E402

LUA = shutil.which("lua5.1") or shutil.which("lua")
POTION, LEATHER = 3385, 4304


def make_fixture(path: Path, stage: int):
    subprocess.run([LUA, str(HERE / "make_fixture.lua"), str(ADDON), str(path), str(stage)], check=True, timeout=20)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="lazypharm-test-"))
        self.sv_dir = self.tmp / "WTF" / "Account" / "ACCT" / "SavedVariables"
        self.sv_dir.mkdir(parents=True)
        self.sv = self.sv_dir / "LazyPharm.lua"
        self.db_path = self.tmp / "archive" / "lazypharm.sqlite3"
        self.con = sync.connect(self.db_path)
        self.imp = sync.Importer(self.con)

    def tearDown(self):
        self.con.close()
        shutil.rmtree(self.tmp, ignore_errors=True)

    def q(self, sql, *args):
        return self.con.execute(sql, args).fetchall()

    def one(self, sql, *args):
        return self.con.execute(sql, args).fetchone()[0]


class ParserTests(unittest.TestCase):
    def test_values_and_layout(self):
        text = '\nX = {\n\t["a"] = "q\\"uote\\n\\\\",\n\t[3] = -1.5,\n\t{ 1, 2, }, -- [1]\n\t["t"] = true,\n\tname = nil,\n\t[2] = 0x1F,\n}\nY = 7\n'
        g = sync.parse_saved_variables(text)
        self.assertEqual(g["Y"], 7)
        x = g["X"]
        self.assertEqual(x["a"], 'q"uote\n\\')
        self.assertEqual(x[3], -1.5)
        self.assertEqual(x[1].array(), [1, 2])
        self.assertEqual(x[2], 31)
        self.assertIs(x["t"], True)
        self.assertNotIn("name", x)

    def test_lua_code_is_rejected_not_executed(self):
        marker = Path(tempfile.gettempdir()) / f"lazypharm-pwned-{os.getpid()}"
        for text in (
            f'LazyPharmDB = os.execute("touch {marker}")',
            'LazyPharmDB = { ["x"] = (function() return 1 end)() }',
            "LazyPharmDB = { [1] = 1 + 2 }",
            "LazyPharmDB = OtherGlobal",
            "os.execute('x')",
            'LazyPharmDB = { ["a"] = 1 ',  # truncated
        ):
            with self.assertRaises(sync.ParseError, msg=text):
                sync.parse_saved_variables(text)
        self.assertFalse(marker.exists())


class ImportTests(Base):
    def test_complete_facts_and_reports(self):
        make_fixture(self.sv, 1)
        before = self.sv.read_bytes(), self.sv.stat().st_mtime_ns
        res = self.imp.import_file(self.sv)
        self.assertEqual((self.sv.read_bytes(), self.sv.stat().st_mtime_ns), before, "input file never written")
        self.assertEqual(res["status"], "ok")
        self.assertEqual(res["seen"], 2)
        rows = self.q("SELECT zone, area, spot, state, character, faction FROM sessions ORDER BY started_at")
        self.assertEqual(rows[0], ("Hyjal", "Summit of Eternity", None, "stopped", "Tester-Forever", "Horde"))
        self.assertEqual(rows[1], ("Hyjal", "Nordrassil", "Ridge", "recording", "Tester-Forever", "Horde"))
        summit = self.one("SELECT uid FROM sessions WHERE area = 'Summit of Eternity'")
        self.assertNotIn("ACCT", summit, "account folder name is not copied")

        # Potion: +5 acquired, -3 consumed, opening 10, closing 12.
        g = dict(((r[0], r[1]), r[2]) for r in self.q("SELECT item_id, direction || ':' || category, qty FROM item_flows WHERE session_uid = ?", summit))
        self.assertEqual(g[(POTION, "in:unknown")], 5)
        self.assertEqual(g[(POTION, "out:consumed")], 3)
        self.assertEqual(g[(LEATHER, "in:skinning")], 80)
        self.assertEqual(g[(LEATHER, "in:loot")], 6)
        it = self.q("SELECT opening, expected_close, observed_close FROM session_items WHERE session_uid = ? AND item_id = ?", summit, POTION)[0]
        self.assertEqual(it, (10, 12, 12))

        # The same report recreated from the immutable raw events alone.
        ev = dict(((r[0], r[1] + ":" + r[2]), r[3]) for r in self.q("SELECT item_id, direction, category, qty FROM v_event_item_flows WHERE session_uid = ?", summit))
        self.assertEqual(ev, g)
        cnt = self.q("SELECT kind, COUNT(*) FROM events WHERE session_uid = ? AND item_id = ? GROUP BY kind ORDER BY kind", summit, POTION)
        self.assertEqual(cnt, [("in", 5), ("out", 3)])

        # Rates over 1800 active seconds, gross gains kept beside use.
        r = self.q("SELECT gained, used, net, gained_per_hour, used_per_hour, stacks_per_hour FROM v_item_gain_use WHERE session_uid = ? AND item_id = ?", summit, LEATHER)[0]
        self.assertEqual(r[:3], (86, 0, 86))
        self.assertAlmostEqual(r[3], 172)
        self.assertAlmostEqual(r[5], 172 / 20)
        y = dict(self.q("SELECT source, per_hour FROM v_source_yields WHERE session_uid = ? AND item_id = ?", summit, LEATHER))
        self.assertAlmostEqual(y["skinning"], 160)
        self.assertAlmostEqual(y["loot"], 12)
        pot = self.q("SELECT gained_per_hour, used_per_hour FROM v_item_gain_use WHERE session_uid = ? AND item_id = ?", summit, POTION)[0]
        self.assertAlmostEqual(pot[0], 10)
        self.assertAlmostEqual(pot[1], 6)

        # Prices captured at each pickup are archived with the receipts.
        pv = self.q("SELECT units, ah_priced_units, ah_total_at_pickup, vendor_total FROM v_pickup_values WHERE session_uid = ? AND item_id = ?", summit, LEATHER)[0]
        self.assertEqual(pv, (86, 86, 86000, 86 * 150))

        # Prices, money, deaths, notes, locations and context.
        v = self.q("SELECT destination, ah_unit, ah_provider, vendor_sell, fee_bps, quote_status FROM valuations WHERE session_uid = ? AND item_id = ? AND link = ''", summit, LEATHER)[0]
        self.assertEqual(v, ("AH", 1000, "Auctionator", 150, 500, "ok"))
        self.assertEqual(self.one("SELECT amount FROM money_flows WHERE session_uid = ? AND category = 'loot'", summit), 1234)
        self.assertEqual(self.q("SELECT cause, killer FROM deaths WHERE session_uid = ?", summit), [("pvp", "Rogue")])
        self.assertEqual(self.one("SELECT text FROM notes WHERE session_uid = ?", summit), 'Ganked at the shrine "twice"\nback\\slash')
        est = self.q("SELECT est_net, valuation_complete, summary_live FROM sessions WHERE uid = ?", summit)[0]
        self.assertIsNotNone(est[0])
        self.assertEqual(est[1:], (1, 0))
        live = self.one("SELECT uid FROM sessions WHERE area = 'Nordrassil'")
        self.assertEqual([r[0] for r in self.q("SELECT area FROM events WHERE session_uid = ? AND kind = 'in' ORDER BY seq", live)], ["Nordrassil", "Darkwhisper Gorge"])
        self.assertEqual(self.one("SELECT summary_live FROM sessions WHERE uid = ?", live), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM valuations WHERE session_uid = ?", live), 0, "live runs have no frozen valuation")

    def test_reimport_restart_progress_and_retention(self):
        make_fixture(self.sv, 1)
        self.imp.import_file(self.sv)
        n_events = self.one("SELECT COUNT(*) FROM events")
        again = self.imp.import_file(self.sv)
        self.assertEqual((again["status"], again["updated"], again["events"]), ("ok", 0, 0))
        # A fresh connection (watcher restart) adds nothing either.
        self.con.close()
        self.con = sync.connect(self.db_path)
        self.imp = sync.Importer(self.con)
        self.assertEqual(self.imp.import_file(self.sv)["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM events"), n_events)

        live = self.one("SELECT uid FROM sessions WHERE area = 'Nordrassil'")
        first = self.one("SELECT uid FROM sessions WHERE area = 'Summit of Eternity'")
        make_fixture(self.sv, 2)
        res = self.imp.import_file(self.sv)
        self.assertEqual(res["status"], "ok")
        self.assertEqual(self.q("SELECT state, active_seconds FROM sessions WHERE uid = ?", live), [("stopped", 1200)])
        self.assertEqual(self.one("SELECT qty FROM item_flows WHERE session_uid = ? AND item_id = ?", live, LEATHER), 6)
        self.assertEqual(self.one("SELECT COUNT(*) FROM sessions WHERE uid = ?", first), 1, "omitted old run survives in SQL")
        self.assertEqual(self.one("SELECT COUNT(*) FROM events WHERE session_uid = ?", first) > 0, True)
        # Area history: two Summit of Eternity runs grouped, Nordrassil separate.
        areas = {(r[1], r[2]): r for r in self.q("SELECT char_key, zone, area, runs, active_seconds FROM v_area_history")}
        self.assertEqual(areas[("Hyjal", "Summit of Eternity")][3], 2)
        self.assertEqual(areas[("Hyjal", "Summit of Eternity")][4], 3600)
        self.assertEqual(areas[("Hyjal", "Nordrassil")][3], 1)
        # Importing the older stage-1 file again (e.g. a restored backup) changes nothing.
        make_fixture(self.sv, 1)
        before = self.q("SELECT uid, revision, state FROM sessions ORDER BY uid")
        self.imp.import_file(self.sv)
        self.assertEqual(self.q("SELECT uid, revision, state FROM sessions ORDER BY uid"), before)

    def test_conflicts_truncation_and_schema(self):
        make_fixture(self.sv, 1)
        self.imp.import_file(self.sv)
        snapshot = self.q("SELECT session_uid, seq, content_sha FROM events ORDER BY 1, 2")
        sessions = self.q("SELECT * FROM sessions ORDER BY uid")
        text = self.sv.read_text()

        # Half-written file.
        self.sv.write_text(text[: len(text) // 2])
        self.assertEqual(self.imp.import_file(self.sv)["status"], "invalid")
        # Conflicting immutable event: same id and sequence, different content.
        self.sv.write_text(text.replace('"loot:ap1"', '"loot:forged"'))
        res = self.imp.import_file(self.sv)
        self.assertEqual(res["status"], "conflict")
        self.assertGreaterEqual(self.one("SELECT COUNT(*) FROM conflicts"), 1)
        # Unsupported newer schemas.
        self.sv.write_text(text.replace('\n\t["schema"] = 2,\n', '\n\t["schema"] = 3,\n'))
        self.assertEqual(self.imp.import_file(self.sv)["status"], "unsupported-schema")
        self.sv.write_text("LazyPharmDB = { [\"schema\"] = 2, [\"chars\"] = { [\"X-Y\"] = { [\"history\"] = { { [\"schema\"] = 9, [\"id\"] = \"z\" } } } } }\n")
        res = self.imp.import_file(self.sv)
        self.assertEqual(res["updated"], 0)
        self.assertTrue(any("schema" in n for n in res["notes"]))
        # Lua code in the file is not executed and writes nothing.
        self.sv.write_text('LazyPharmDB = os.execute("rm -rf /")\n')
        self.assertEqual(self.imp.import_file(self.sv)["status"], "invalid")

        self.assertEqual(self.q("SELECT session_uid, seq, content_sha FROM events ORDER BY 1, 2"), snapshot)
        self.assertEqual(self.q("SELECT * FROM sessions ORDER BY uid"), sessions)
        statuses = [r[0] for r in self.q("SELECT status FROM imports ORDER BY id")]
        self.assertEqual(statuses, ["ok", "invalid", "conflict", "unsupported-schema", "ok", "invalid"])


class WatcherTests(Base):
    def test_poll_waits_for_a_stable_valid_file(self):
        logs = []
        w = sync.Watcher(self.con, lambda: sync.find_files(self.tmp), interval=0, settle=2, retry=5, log=logs.append)
        self.assertEqual(w.poll(0), [], "no file yet: waits")
        make_fixture(self.sv, 1)
        full = self.sv.read_text()
        self.sv.write_text(full[:1000])
        self.assertEqual(w.poll(10), [], "new file: waits to settle")
        res = w.poll(13)
        self.assertEqual([r["status"] for r in res], ["invalid"], "half-written file rejected")
        self.assertEqual(self.one("SELECT COUNT(*) FROM sessions"), 0)
        self.assertEqual(w.poll(14), [], "retry backs off")
        self.sv.write_text(full)
        os.utime(self.sv, (time.time() + 5, time.time() + 5))
        self.assertEqual(w.poll(15), [])
        self.assertEqual([r["status"] for r in w.poll(18)], ["ok"])
        self.assertEqual(w.poll(30), [], "unchanged file is not reimported")

    def test_transient_file_errors_are_retried(self):
        logs = []
        make_fixture(self.sv, 1)
        w = sync.Watcher(self.con, lambda: [self.sv], interval=0, settle=0, retry=1, log=logs.append)
        w.poll(0)
        real = Path.read_bytes

        def vanished(path):
            raise FileNotFoundError("save rotated between stat and read")

        Path.read_bytes = vanished
        try:
            self.assertEqual(w.poll(1), [], "a vanished file is skipped, not fatal")
            w.running = True
            w.run(max_seconds=0)  # the loop survives it too
        finally:
            Path.read_bytes = real
        self.assertTrue(any("will retry" in m for m in logs))
        self.assertEqual(self.one("SELECT COUNT(*) FROM sessions"), 0)
        later = time.monotonic() + 5  # run() polled on the monotonic clock
        self.assertEqual([r["status"] for r in w.poll(later)], ["ok"], "retried once the file is readable")

    def test_watch_process_imports_and_stops(self):
        state = self.tmp / "state"
        cmd = [sys.executable, str(TOOLS / "lazypharm_sync.py"), "watch", "--db", str(self.db_path), "--wow-dir", str(self.tmp),
               "--interval", "0.1", "--settle", "0.3", "--state-dir", str(state), "--max-seconds", "20"]
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        try:
            deadline = time.time() + 10
            while not (state / "watch.pid").exists() and time.time() < deadline:
                time.sleep(0.05)
            status = subprocess.run([sys.executable, str(TOOLS / "lazypharm_sync.py"), "status", "--state-dir", str(state)], capture_output=True, text=True, timeout=10)
            self.assertIn("running", status.stdout)
            make_fixture(self.sv, 1)
            con = sqlite3.connect(str(self.db_path))
            n = 0
            while time.time() < deadline:
                n = con.execute("SELECT COUNT(*) FROM sessions").fetchone()[0]
                if n:
                    break
                time.sleep(0.1)
            con.close()
            self.assertEqual(n, 2, "watcher imported the save")
            stop = subprocess.run([sys.executable, str(TOOLS / "lazypharm_sync.py"), "stop", "--state-dir", str(state)], capture_output=True, text=True, timeout=10)
            self.assertIn("stopped", stop.stdout)
            proc.wait(timeout=10)
            self.assertFalse((state / "watch.pid").exists())
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=5)
            proc.stdout.close()
        # Saves made while the watcher was stopped are caught up on the next run.
        make_fixture(self.sv, 2)
        subprocess.run([sys.executable, str(TOOLS / "lazypharm_sync.py"), "import", "--db", str(self.db_path), str(self.sv)], check=True, capture_output=True, timeout=20)
        self.assertEqual(self.one("SELECT COUNT(*) FROM sessions"), 3)


if __name__ == "__main__":
    unittest.main()
