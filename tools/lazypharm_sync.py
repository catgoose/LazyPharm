#!/usr/bin/env python3
"""LazyPharm SavedVariables -> SQLite archive.

The addon records into WoW SavedVariables (LazyPharm.lua), which the client
writes on /reload, logout and exit. This tool reads that file *as data* (a small
restricted parser; the file is never executed), and archives every run's raw
events plus its derived tables into a local SQLite database.

  lazypharm_sync.py import  --db DB  FILE...          one-shot import
  lazypharm_sync.py watch   --db DB  (--wow-dir DIR | FILE...)
  lazypharm_sync.py status  [--state-dir DIR]          is the watcher running?
  lazypharm_sync.py stop    [--state-dir DIR]          stop a running watcher
  lazypharm_sync.py report  --db DB  areas|items|sources [--session UID]
  lazypharm_sync.py find    --wow-dir DIR              list LazyPharm.lua files

Imports are idempotent: events are immutable rows keyed by (session, sequence)
and validated by content hash; session headers and derived tables advance only
when a snapshot's revision is newer. Sessions missing from a later snapshot are
kept. The tool never writes to the SavedVariables file.
"""

from __future__ import annotations

import argparse
import contextlib
import hashlib
import json
import os
import signal
import sqlite3
import sys
import time
from pathlib import Path

ARCHIVE_SCHEMA = 1
ADDON_DB_SCHEMA = 2  # highest LazyPharmDB.schema this importer understands
SESSION_SCHEMA = 2
GLOBAL_NAME = "LazyPharmDB"
SV_FILE = "LazyPharm.lua"
MAX_FILE_BYTES = 256 * 1024 * 1024
MAX_DEPTH = 64

DEFAULT_STATE_DIR = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local" / "share")) / "lazypharm"


# ---------------------------------------------------------------------------
# Restricted SavedVariables parser
# ---------------------------------------------------------------------------


class ParseError(ValueError):
    pass


class LuaTable(dict):
    """A Lua table: a dict whose integer keys 1..n can be read as a list."""

    def array(self):
        out = []
        i = 1
        while i in self:
            out.append(self[i])
            i += 1
        return out


_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b", "f": "\f", "v": "\v", "\\": "\\", '"': '"', "'": "'", "\n": "\n"}


class _Parser:
    """Accepts only `Name = value` assignments of literal data: tables,
    strings, numbers, booleans and nil. Anything else (calls, operators,
    function bodies, references to other names) is a ParseError."""

    def __init__(self, text: str):
        self.s = text
        self.i = 0
        self.n = len(text)

    def error(self, msg):
        line = self.s.count("\n", 0, self.i) + 1
        raise ParseError(f"line {line}: {msg}")

    def skip(self):
        s, n = self.s, self.n
        while self.i < n:
            c = s[self.i]
            if c in " \t\r\n﻿":
                self.i += 1
            elif s.startswith("--", self.i):
                if s.startswith("--[[", self.i):
                    end = s.find("]]", self.i + 4)
                    if end < 0:
                        self.error("unterminated comment")
                    self.i = end + 2
                else:
                    end = s.find("\n", self.i)
                    self.i = n if end < 0 else end + 1
            else:
                break

    def name(self):
        s, j = self.s, self.i
        if j < self.n and (s[j].isalpha() or s[j] == "_"):
            j += 1
            while j < self.n and (s[j].isalnum() or s[j] == "_"):
                j += 1
            word = s[self.i:j]
            self.i = j
            return word
        return None

    def expect(self, ch):
        self.skip()
        if not self.s.startswith(ch, self.i):
            self.error(f"expected {ch!r}")
        self.i += len(ch)

    def string(self):
        q = self.s[self.i]
        self.i += 1
        out = []
        s, n = self.s, self.n
        while True:
            if self.i >= n:
                self.error("unterminated string")
            c = s[self.i]
            if c == q:
                self.i += 1
                return "".join(out)
            if c == "\n":
                self.error("newline in string")
            if c == "\\":
                self.i += 1
                if self.i >= n:
                    self.error("unterminated escape")
                e = s[self.i]
                if e in _ESCAPES:
                    out.append(_ESCAPES[e])
                    self.i += 1
                elif e == "\r":
                    out.append("\n")
                    self.i += 1
                    if s.startswith("\n", self.i):
                        self.i += 1
                elif e.isdigit():
                    j = self.i
                    while j < n and j - self.i < 3 and s[j].isdigit():
                        j += 1
                    code = int(s[self.i:j])
                    if code > 255:
                        self.error("bad decimal escape")
                    out.append(chr(code))
                    self.i = j
                else:
                    self.error(f"unsupported escape \\{e}")
            else:
                out.append(c)
                self.i += 1

    def long_string(self):
        end = self.s.find("]]", self.i + 2)
        if end < 0:
            self.error("unterminated long string")
        text = self.s[self.i + 2:end]
        if text.startswith("\n"):
            text = text[1:]
        self.i = end + 2
        return text

    def number(self):
        s, j = self.s, self.i
        neg = s.startswith("-", j)
        if neg:
            j += 1
        if s.startswith(("0x", "0X"), j):
            k = j + 2
            while k < self.n and s[k] in "0123456789abcdefABCDEF":
                k += 1
            if k == j + 2:
                self.error("bad hex number")
            value = int(s[j + 2:k], 16)
            self.i = k
            return -value if neg else value
        k = j
        while k < self.n and (s[k].isdigit() or s[k] in ".eE" or (s[k] in "+-" and s[k - 1] in "eE")):
            k += 1
        text = s[self.i:k]
        if text in ("", "-"):
            self.error("expected a value")
        try:
            value = float(text) if any(c in text for c in ".eE") else int(text)
        except ValueError:
            self.error(f"bad number {text!r}")
        if isinstance(value, float) and value.is_integer() and abs(value) < 2**53:
            value = int(value)
        self.i = k
        return value

    def value(self, depth):
        if depth > MAX_DEPTH:
            self.error("nesting too deep")
        self.skip()
        if self.i >= self.n:
            self.error("unexpected end of file")
        c = self.s[self.i]
        if c == "{":
            return self.table(depth + 1)
        if c in "\"'":
            return self.string()
        if self.s.startswith("[[", self.i):
            return self.long_string()
        if c.isdigit() or c in "-.":
            return self.number()
        word = self.name()
        if word == "true":
            return True
        if word == "false":
            return False
        if word == "nil":
            return None
        self.error(f"unsupported expression {word or c!r}")

    def table(self, depth):
        self.i += 1  # {
        t = LuaTable()
        pos = 1
        while True:
            self.skip()
            if self.i >= self.n:
                self.error("unterminated table")
            if self.s[self.i] == "}":
                self.i += 1
                return t
            if self.s[self.i] == "[" and not self.s.startswith("[[", self.i):
                self.i += 1
                key = self.value(depth)
                if key is None or isinstance(key, LuaTable):
                    self.error("unsupported table key")
                self.expect("]")
                self.expect("=")
                v = self.value(depth)
                if isinstance(key, float) and key.is_integer():
                    key = int(key)
            else:
                save = self.i
                word = self.name()
                self.skip()
                if word and word not in ("true", "false", "nil") and self.s.startswith("=", self.i) and not self.s.startswith("==", self.i):
                    self.i += 1
                    key, v = word, self.value(depth)
                else:
                    self.i = save
                    key, v = pos, self.value(depth)
                    pos += 1
            if v is not None:
                t[key] = v
            self.skip()
            if self.i < self.n and self.s[self.i] in ",;":
                self.i += 1
            elif self.i < self.n and self.s[self.i] == "}":
                continue
            else:
                self.error("expected ',' or '}'")

    def chunk(self):
        out = {}
        while True:
            self.skip()
            if self.i >= self.n:
                return out
            word = self.name()
            if not word:
                self.error("expected an assignment")
            self.expect("=")
            out[word] = self.value(0)
            self.skip()
            if self.s.startswith(";", self.i):
                self.i += 1


def parse_saved_variables(text: str) -> dict:
    """Returns {global name: value}. Raises ParseError for anything that is
    not plain data, including a truncated (half-written) file."""
    return _Parser(text).chunk()


# ---------------------------------------------------------------------------
# Archive schema
# ---------------------------------------------------------------------------

SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS imports (
  id INTEGER PRIMARY KEY,
  path TEXT NOT NULL,
  sha256 TEXT,
  size INTEGER,
  mtime REAL,
  imported_at TEXT NOT NULL,
  status TEXT NOT NULL,
  sessions_seen INTEGER DEFAULT 0,
  sessions_updated INTEGER DEFAULT 0,
  events_added INTEGER DEFAULT 0,
  message TEXT
);
CREATE TABLE IF NOT EXISTS items (
  item_id INTEGER PRIMARY KEY,
  name TEXT, quality INTEGER, stack_size INTEGER, vendor_sell INTEGER,
  class_id INTEGER, subclass_id INTEGER, item_level INTEGER, bind_type INTEGER,
  updated_at INTEGER
);
CREATE TABLE IF NOT EXISTS sessions (
  uid TEXT PRIMARY KEY,
  local_id TEXT NOT NULL,
  account TEXT NOT NULL,
  char_key TEXT NOT NULL,
  character TEXT, realm TEXT, faction TEXT,
  session_schema INTEGER NOT NULL,
  state TEXT NOT NULL,
  started_at INTEGER, stopped_at INTEGER, saved_at INTEGER,
  active_seconds INTEGER NOT NULL DEFAULT 0,
  dead_seconds INTEGER NOT NULL DEFAULT 0,
  zone TEXT, area TEXT, spot TEXT, map_id INTEGER,
  revision TEXT NOT NULL,
  event_count INTEGER NOT NULL DEFAULT 0,
  events_dropped INTEGER NOT NULL DEFAULT 0,
  deaths INTEGER, deaths_pvp INTEGER, deaths_npc INTEGER, deaths_unknown INTEGER,
  opening_money INTEGER, closing_money INTEGER,
  fee_bps INTEGER, fee_source TEXT, max_age_days REAL,
  summary_live INTEGER,
  est_net REAL, est_net_per_hour REAL, est_net_per_alive_hour REAL,
  wallet_change INTEGER, wallet_transfers INTEGER,
  est_inventory REAL, ah_part REAL, vendor_part REAL,
  valuation_complete INTEGER, unpriced_items INTEGER, stale_quotes INTEGER,
  unknown_source_units INTEGER, unexplained_out_units INTEGER,
  intact_net REAL, de_net_min REAL, de_net_max REAL, scenarios_complete INTEGER,
  content_sha TEXT NOT NULL,
  first_import INTEGER REFERENCES imports(id),
  last_import INTEGER REFERENCES imports(id)
);
CREATE INDEX IF NOT EXISTS sessions_area ON sessions(char_key, zone, area);
CREATE INDEX IF NOT EXISTS sessions_started ON sessions(started_at);
CREATE TABLE IF NOT EXISTS events (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  seq INTEGER NOT NULL,
  at INTEGER, active_offset INTEGER,
  kind TEXT NOT NULL,
  item_id INTEGER, qty INTEGER, money INTEGER,
  source TEXT, reason TEXT, from_category TEXT, profession TEXT,
  link TEXT, transform_id INTEGER, ref TEXT,
  evidence TEXT, confidence TEXT,
  zone TEXT, area TEXT,
  detail TEXT,
  content_sha TEXT NOT NULL,
  import_id INTEGER REFERENCES imports(id),
  PRIMARY KEY (session_uid, seq)
);
CREATE INDEX IF NOT EXISTS events_item ON events(item_id, kind);
CREATE INDEX IF NOT EXISTS events_area ON events(zone, area);
CREATE TABLE IF NOT EXISTS session_items (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  item_id INTEGER NOT NULL,
  opening INTEGER NOT NULL, paused INTEGER NOT NULL,
  expected_close INTEGER NOT NULL, observed_close INTEGER,
  link TEXT,
  PRIMARY KEY (session_uid, item_id)
);
CREATE TABLE IF NOT EXISTS item_flows (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  item_id INTEGER NOT NULL,
  direction TEXT NOT NULL CHECK (direction IN ('in', 'out')),
  category TEXT NOT NULL,
  qty INTEGER NOT NULL,
  PRIMARY KEY (session_uid, item_id, direction, category)
);
CREATE INDEX IF NOT EXISTS item_flows_source ON item_flows(direction, category, item_id);
CREATE TABLE IF NOT EXISTS item_professions (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  item_id INTEGER NOT NULL, profession TEXT NOT NULL, qty INTEGER NOT NULL,
  PRIMARY KEY (session_uid, item_id, profession)
);
CREATE TABLE IF NOT EXISTS money_flows (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  direction TEXT NOT NULL CHECK (direction IN ('in', 'out')),
  category TEXT NOT NULL, amount INTEGER NOT NULL,
  PRIMARY KEY (session_uid, direction, category)
);
CREATE TABLE IF NOT EXISTS transforms (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  transform_id INTEGER NOT NULL, kind TEXT, at INTEGER,
  input_item INTEGER, input_link TEXT, input_qty INTEGER,
  input_found INTEGER, input_ambiguous INTEGER,
  PRIMARY KEY (session_uid, transform_id)
);
CREATE TABLE IF NOT EXISTS transform_outputs (
  session_uid TEXT NOT NULL, transform_id INTEGER NOT NULL,
  item_id INTEGER NOT NULL, qty INTEGER NOT NULL,
  PRIMARY KEY (session_uid, transform_id, item_id),
  FOREIGN KEY (session_uid, transform_id) REFERENCES transforms(session_uid, transform_id)
);
CREATE TABLE IF NOT EXISTS locations (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  ord INTEGER NOT NULL, at INTEGER, zone TEXT, area TEXT,
  PRIMARY KEY (session_uid, ord)
);
CREATE TABLE IF NOT EXISTS deaths (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  ord INTEGER NOT NULL, at INTEGER, cause TEXT, killer TEXT,
  PRIMARY KEY (session_uid, ord)
);
CREATE TABLE IF NOT EXISTS notes (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  ord INTEGER NOT NULL, at INTEGER, text TEXT, tag TEXT,
  PRIMARY KEY (session_uid, ord)
);
-- Frozen valuation basis of a stopped run (its Stop snapshot). A later
-- revaluation would be a separate, explicitly labeled source; these rows are
-- the estimate the run was reported with.
CREATE TABLE IF NOT EXISTS valuations (
  session_uid TEXT NOT NULL REFERENCES sessions(uid),
  item_id INTEGER NOT NULL,
  link TEXT NOT NULL DEFAULT '',
  destination TEXT,
  ah_unit INTEGER, ah_provider TEXT, ah_age_days REAL,
  vendor_sell INTEGER,
  fee_bps INTEGER, fee_source TEXT, max_age_days REAL,
  quote_status TEXT,
  snapshot_at INTEGER,
  basis TEXT NOT NULL DEFAULT 'stop-snapshot',
  PRIMARY KEY (session_uid, item_id, link)
);
CREATE TABLE IF NOT EXISTS conflicts (
  id INTEGER PRIMARY KEY,
  import_id INTEGER REFERENCES imports(id),
  session_uid TEXT, seq INTEGER, message TEXT NOT NULL
);

DROP VIEW IF EXISTS v_item_gain_use;
CREATE VIEW v_item_gain_use AS
SELECT s.uid AS session_uid, s.char_key, s.zone, s.area, s.spot, s.started_at, s.active_seconds,
       f.item_id, i.name, i.stack_size,
       COALESCE(SUM(CASE WHEN f.direction = 'in' AND f.category NOT IN ('mail','bank','trade') THEN f.qty END), 0) AS gained,
       COALESCE(SUM(CASE WHEN f.direction = 'out' AND f.category NOT IN ('mail','bank','trade') THEN f.qty END), 0) AS used,
       COALESCE(SUM(CASE WHEN f.direction = 'in' THEN f.qty ELSE -f.qty END), 0) AS net,
       CASE WHEN s.active_seconds > 0 THEN 3600.0 * COALESCE(SUM(CASE WHEN f.direction = 'in' AND f.category NOT IN ('mail','bank','trade') THEN f.qty END), 0) / s.active_seconds END AS gained_per_hour,
       CASE WHEN s.active_seconds > 0 THEN 3600.0 * COALESCE(SUM(CASE WHEN f.direction = 'out' AND f.category NOT IN ('mail','bank','trade') THEN f.qty END), 0) / s.active_seconds END AS used_per_hour,
       CASE WHEN s.active_seconds > 0 AND i.stack_size > 0 THEN 3600.0 * COALESCE(SUM(CASE WHEN f.direction = 'in' AND f.category NOT IN ('mail','bank','trade') THEN f.qty END), 0) / (s.active_seconds * i.stack_size) END AS stacks_per_hour
FROM sessions s JOIN item_flows f ON f.session_uid = s.uid LEFT JOIN items i ON i.item_id = f.item_id
GROUP BY s.uid, f.item_id;

DROP VIEW IF EXISTS v_source_yields;
CREATE VIEW v_source_yields AS
SELECT s.uid AS session_uid, s.char_key, s.zone, s.area, f.category AS source, f.item_id, i.name, f.qty,
       CASE WHEN s.active_seconds > 0 THEN 3600.0 * f.qty / s.active_seconds END AS per_hour
FROM sessions s JOIN item_flows f ON f.session_uid = s.uid AND f.direction = 'in'
LEFT JOIN items i ON i.item_id = f.item_id;

-- The same flows rebuilt from the immutable raw events alone.
DROP VIEW IF EXISTS v_event_item_flows;
CREATE VIEW v_event_item_flows AS
SELECT session_uid, item_id, direction, category, SUM(qty) AS qty FROM (
  SELECT session_uid, item_id, 'in' AS direction, source AS category, qty FROM events WHERE kind = 'in'
  UNION ALL SELECT session_uid, item_id, 'out', reason, -qty FROM events WHERE kind = 'out'
  UNION ALL SELECT session_uid, item_id, 'in', from_category, -qty FROM events WHERE kind = 'reclass'
  UNION ALL SELECT session_uid, item_id, 'in', source, qty FROM events WHERE kind = 'reclass'
  UNION ALL SELECT session_uid, item_id, 'out', reason, -qty FROM events WHERE kind = 'unbook'
) GROUP BY session_uid, item_id, direction, category HAVING SUM(qty) <> 0;

-- AH and vendor prices captured at each pickup (receipt events).
DROP VIEW IF EXISTS v_pickup_values;
CREATE VIEW v_pickup_values AS
SELECT session_uid, item_id,
       SUM(qty) AS units,
       SUM(CASE WHEN json_extract(detail, '$.ah') IS NOT NULL THEN qty END) AS ah_priced_units,
       SUM(qty * json_extract(detail, '$.ah')) AS ah_total_at_pickup,
       SUM(qty * json_extract(detail, '$.vend')) AS vendor_total
FROM events WHERE kind = 'in' GROUP BY session_uid, item_id;

DROP VIEW IF EXISTS v_area_history;
CREATE VIEW v_area_history AS
SELECT char_key, zone, area, COUNT(*) AS runs, SUM(active_seconds) AS active_seconds,
       SUM(dead_seconds) AS dead_seconds, SUM(deaths) AS deaths,
       SUM(est_net) AS est_net,
       CASE WHEN SUM(active_seconds) > 0 THEN 3600.0 * SUM(est_net) / SUM(active_seconds) END AS est_net_per_hour,
       MIN(COALESCE(valuation_complete, 0)) AS all_complete,
       MIN(started_at) AS first_started, MAX(started_at) AS last_started
FROM sessions GROUP BY char_key, zone, area;
"""


def connect(path: Path) -> sqlite3.Connection:
    path.parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(str(path), timeout=30, isolation_level=None)
    con.execute("PRAGMA foreign_keys = ON")
    con.execute("PRAGMA journal_mode = WAL")
    row = None
    with contextlib.suppress(sqlite3.OperationalError):
        row = con.execute("SELECT value FROM meta WHERE key = 'archive_schema'").fetchone()
    if row and int(row[0]) > ARCHIVE_SCHEMA:
        con.close()
        raise SystemExit(f"{path}: archive schema {row[0]} is newer than this tool ({ARCHIVE_SCHEMA})")
    con.execute("BEGIN IMMEDIATE")
    for stmt in _statements(SCHEMA_SQL):
        con.execute(stmt)
    con.execute("INSERT OR IGNORE INTO meta(key, value) VALUES ('archive_schema', ?)", (str(ARCHIVE_SCHEMA),))
    con.execute("COMMIT")
    return con


def _statements(sql: str):
    buf = []
    for line in sql.splitlines():
        if line.strip().startswith("--"):
            continue
        buf.append(line)
        if line.rstrip().endswith(";"):
            stmt = "\n".join(buf).strip()
            buf = []
            if stmt:
                yield stmt
    rest = "\n".join(buf).strip()
    if rest:
        yield rest


# ---------------------------------------------------------------------------
# Import
# ---------------------------------------------------------------------------

STATE_RANK = {"recording": 0, "paused": 0, "stopped": 1}


def _sha(obj) -> str:
    return hashlib.sha256(json.dumps(obj, sort_keys=True, separators=(",", ":"), default=str).encode()).hexdigest()


def _num(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def _int(v):
    v = _num(v)
    return int(v) if v is not None else None


def _str(v):
    return v if isinstance(v, str) else None


def _tbl(v) -> LuaTable:
    return v if isinstance(v, LuaTable) else LuaTable()


def account_label(path: Path) -> str:
    """Opaque, stable label for the WoW account folder holding the file, so
    sessions from different accounts never collide and the account name itself
    is not copied into the archive."""
    parts = path.resolve().parts
    acct = ""
    if "SavedVariables" in parts:
        k = len(parts) - 1 - parts[::-1].index("SavedVariables")
        acct = parts[k - 1] if k >= 1 else ""
    return hashlib.sha256(acct.encode()).hexdigest()[:12]


def revision(sess: LuaTable):
    seq = _int(sess.get("seq")) or 0
    active = _int(sess.get("active")) or 0
    rank = STATE_RANK.get(_str(sess.get("state")) or "", 0)
    saved = _int(sess.get("savedAt")) or 0
    return [seq, active, rank, saved]


def _rev_key(text: str):
    return tuple(json.loads(text))


def _plain(v):
    if isinstance(v, LuaTable):
        if all(isinstance(k, int) for k in v) and sorted(v) == list(range(1, len(v) + 1)):
            return [_plain(x) for x in v.array()]
        return {str(k): _plain(x) for k, x in v.items()}
    return v


EVENT_COLUMNS = {"n", "k", "at", "t", "id", "q", "m", "src", "why", "from", "prof", "link", "tr", "ref", "ev", "conf", "z", "a"}


class Importer:
    def __init__(self, con: sqlite3.Connection, log=None):
        self.con = con
        self.log = log or (lambda msg: None)

    def import_file(self, path: Path) -> dict:
        path = Path(path)
        st = path.stat()
        if st.st_size > MAX_FILE_BYTES:
            return self._record(path, None, st, "rejected", message="file too large")
        raw = path.read_bytes()
        sha = hashlib.sha256(raw).hexdigest()
        try:
            text = raw.decode("utf-8")
            data = parse_saved_variables(text)
        except (UnicodeDecodeError, ParseError) as exc:
            return self._record(path, sha, st, "invalid", message=str(exc))
        db = data.get(GLOBAL_NAME)
        if not isinstance(db, LuaTable):
            return self._record(path, sha, st, "invalid", message=f"no {GLOBAL_NAME} table")
        schema = _int(db.get("schema"))
        if schema is None or schema > ADDON_DB_SCHEMA:
            return self._record(path, sha, st, "unsupported-schema", message=f"LazyPharmDB schema {db.get('schema')!r}")
        return self._import(path, sha, st, db)

    def _record(self, path, sha, st, status, **counts):
        con = self.con
        con.execute("BEGIN IMMEDIATE")
        cur = con.execute(
            "INSERT INTO imports(path, sha256, size, mtime, imported_at, status, sessions_seen, sessions_updated, events_added, message)"
            " VALUES (?,?,?,?,datetime('now'),?,?,?,?,?)",
            (str(path), sha, st.st_size, st.st_mtime, status, counts.get("seen", 0), counts.get("updated", 0), counts.get("events", 0), counts.get("message")),
        )
        con.execute("COMMIT")
        result = {"status": status, "import_id": cur.lastrowid, "sha256": sha, **counts}
        self.log(f"{path.name}: {status} {counts}")
        return result

    def _import(self, path, sha, st, db: LuaTable) -> dict:
        con = self.con
        acct = account_label(path)
        seen = updated = events_added = 0
        notes = []
        status = "ok"
        con.execute("BEGIN IMMEDIATE")
        try:
            cur = con.execute(
                "INSERT INTO imports(path, sha256, size, mtime, imported_at, status) VALUES (?,?,?,?,datetime('now'),'running')",
                (str(path), sha, st.st_size, st.st_mtime),
            )
            import_id = cur.lastrowid
            for char_key, char in sorted(_tbl(db.get("chars")).items(), key=lambda kv: str(kv[0])):
                if not isinstance(char, LuaTable) or not isinstance(char_key, str):
                    continue
                runs = []
                if isinstance(char.get("current"), LuaTable):
                    runs.append(char["current"])
                runs.extend(r for r in _tbl(char.get("history")).array() if isinstance(r, LuaTable))
                skipped = len(_tbl(char.get("unreadable")).array())
                if skipped:
                    notes.append(f"{skipped} run(s) the addon could not read were not imported")
                for sess in runs:
                    seen += 1
                    res = self._session(import_id, acct, char_key, sess)
                    if res == "conflict":
                        status = "conflict"
                    elif res == "unsupported":
                        notes.append(f"session {sess.get('id')!r} schema {sess.get('schema')!r} skipped")
                    elif isinstance(res, int):
                        updated += 1
                        events_added += res
            con.execute(
                "UPDATE imports SET status = ?, sessions_seen = ?, sessions_updated = ?, events_added = ?, message = ? WHERE id = ?",
                (status, seen, updated, events_added, "; ".join(notes) or None, import_id),
            )
            con.execute("COMMIT")
        except Exception:
            con.execute("ROLLBACK")
            raise
        self.log(f"{path.name}: {status}, {seen} run(s) seen, {updated} updated, {events_added} new event(s)")
        return {"status": status, "import_id": import_id, "sha256": sha, "seen": seen, "updated": updated, "events": events_added, "notes": notes}

    def _conflict(self, import_id, uid, seq, msg):
        self.con.execute("INSERT INTO conflicts(import_id, session_uid, seq, message) VALUES (?,?,?,?)", (import_id, uid, seq, msg))
        self.log(f"conflict: {uid} {seq if seq is not None else ''} {msg}")

    def _session(self, import_id, acct, char_key, sess: LuaTable):
        """Returns the number of new events (session updated), None when the
        archive already has this or a newer revision, "conflict" or
        "unsupported"."""
        con = self.con
        if _int(sess.get("schema")) != SESSION_SCHEMA:
            return "unsupported"
        local_id = _str(sess.get("id"))
        if not local_id:
            return "unsupported"
        uid = f"{acct}:{char_key}:{local_id}"
        rev = revision(sess)
        header_sha = _sha(_plain(LuaTable((k, v) for k, v in sess.items() if k != "events")))
        events = [e for e in _tbl(sess.get("events")).array() if isinstance(e, LuaTable)]

        # Immutable events: verify what exists, then add what is new.
        existing = {seq: h for seq, h in con.execute("SELECT seq, content_sha FROM events WHERE session_uid = ?", (uid,))}
        fresh = []
        for e in events:
            seq = _int(e.get("n"))
            if seq is None:
                continue
            h = _sha(_plain(e))
            if seq in existing:
                if existing[seq] != h:
                    self._conflict(import_id, uid, seq, "event content differs from the archived event; archive kept")
                    return "conflict"
            else:
                fresh.append((seq, e, h))

        row = con.execute("SELECT revision, content_sha FROM sessions WHERE uid = ?", (uid,)).fetchone()
        if row:
            old = _rev_key(row[0])
            if tuple(rev) < old:
                return None  # an older save (e.g. a restored backup): keep the archive
            if tuple(rev) == old:
                if row[1] == header_sha and not fresh:
                    return None
                self._conflict(import_id, uid, None, f"same revision {rev} with different content; archive kept")
                return "conflict"

        self._write_header(import_id, acct, char_key, uid, local_id, sess, rev, header_sha, len(events), bool(row))
        for seq, e, h in fresh:
            detail = {k: _plain(v) for k, v in e.items() if k not in EVENT_COLUMNS}
            con.execute(
                "INSERT INTO events(session_uid, seq, at, active_offset, kind, item_id, qty, money, source, reason, from_category, profession,"
                " link, transform_id, ref, evidence, confidence, zone, area, detail, content_sha, import_id)"
                " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (
                    uid, seq, _int(e.get("at")), _int(e.get("t")), _str(e.get("k")) or "?", _int(e.get("id")), _int(e.get("q")), _int(e.get("m")),
                    _str(e.get("src")), _str(e.get("why")), _str(e.get("from")), _str(e.get("prof")), _str(e.get("link")), _int(e.get("tr")),
                    _str(e.get("ref")), _str(e.get("ev")), _str(e.get("conf")), _str(e.get("z")), _str(e.get("a")),
                    json.dumps(detail, sort_keys=True) if detail else None, h, import_id,
                ),
            )
        self._write_derived(uid, sess)
        return len(fresh)

    def _write_header(self, import_id, acct, char_key, uid, local_id, sess, rev, header_sha, event_count, exists):
        d = _tbl(sess.get("deaths"))
        m = _tbl(sess.get("money"))
        closing = _tbl(sess.get("closing"))
        snap = _tbl(sess.get("snapshot"))
        summ = _tbl(sess.get("summary"))
        values = {
            "uid": uid, "local_id": local_id, "account": acct, "char_key": char_key,
            "character": _str(sess.get("character")), "realm": _str(sess.get("realm")), "faction": _str(sess.get("faction")),
            "session_schema": _int(sess.get("schema")), "state": _str(sess.get("state")) or "?",
            "started_at": _int(sess.get("startedAt")), "stopped_at": _int(sess.get("stoppedAt")), "saved_at": _int(sess.get("savedAt")),
            "active_seconds": _int(sess.get("active")) or 0, "dead_seconds": _int(sess.get("dead")) or 0,
            "zone": _str(sess.get("zone")), "area": _str(sess.get("area")), "spot": _str(sess.get("spot")), "map_id": _int(sess.get("mapID")),
            "revision": json.dumps(rev), "event_count": event_count, "events_dropped": _int(sess.get("eventsDropped")) or 0,
            "deaths": _int(d.get("count")), "deaths_pvp": _int(d.get("pvp")), "deaths_npc": _int(d.get("npc")), "deaths_unknown": _int(d.get("unknown")),
            "opening_money": _int(m.get("opening")), "closing_money": _int(closing.get("money")),
            "fee_bps": _int(snap.get("feeBps")), "fee_source": _str(snap.get("feeSource")), "max_age_days": _num(snap.get("maxAgeDays")),
            "summary_live": 1 if summ.get("live") else (0 if summ else None),
            "est_net": _num(summ.get("net")), "est_net_per_hour": _num(summ.get("netPerHour")), "est_net_per_alive_hour": _num(summ.get("netPerAliveHour")),
            "wallet_change": _int(summ.get("wallet")), "wallet_transfers": _int(summ.get("transfers")),
            "est_inventory": _num(summ.get("inventory")), "ah_part": _num(summ.get("ahPart")), "vendor_part": _num(summ.get("vendorPart")),
            "valuation_complete": (1 if summ.get("complete") else 0) if summ else None,
            "unpriced_items": _int(summ.get("unpriced")), "stale_quotes": _int(summ.get("stale")),
            "unknown_source_units": _int(summ.get("unknownIn")), "unexplained_out_units": _int(summ.get("unclassifiedOut")),
            "intact_net": _num(summ.get("intact")), "de_net_min": _num(summ.get("deMin")), "de_net_max": _num(summ.get("deMax")),
            "scenarios_complete": (1 if summ.get("scenariosComplete") else 0) if summ else None,
            "content_sha": header_sha, "last_import": import_id,
        }
        if exists:
            sets = ", ".join(f"{k} = :{k}" for k in values if k != "uid")
            self.con.execute(f"UPDATE sessions SET {sets} WHERE uid = :uid", values)
        else:
            values["first_import"] = import_id
            cols = ", ".join(values)
            self.con.execute(f"INSERT INTO sessions({cols}) VALUES ({', '.join(':' + k for k in values)})", values)

    def _write_derived(self, uid, sess):
        con = self.con
        for table in ("transform_outputs", "transforms", "session_items", "item_flows", "item_professions", "money_flows", "locations", "deaths", "notes", "valuations"):
            con.execute(f"DELETE FROM {table} WHERE session_uid = ?", (uid,))
        closing_counts = _tbl(_tbl(sess.get("closing")).get("counts"))
        for item_id, it in _tbl(sess.get("items")).items():
            if not isinstance(item_id, int) or not isinstance(it, LuaTable):
                continue
            in_by, out_by = _tbl(it.get("inBy")), _tbl(it.get("outBy"))
            opening, paused = _int(it.get("opening")) or 0, _int(it.get("paused")) or 0
            expected = opening + paused + sum(_int(v) or 0 for v in in_by.values()) - sum(_int(v) or 0 for v in out_by.values())
            con.execute(
                "INSERT INTO session_items(session_uid, item_id, opening, paused, expected_close, observed_close, link) VALUES (?,?,?,?,?,?,?)",
                (uid, item_id, opening, paused, expected, _int(closing_counts.get(item_id)), _str(it.get("link"))),
            )
            for direction, flows in (("in", in_by), ("out", out_by)):
                for cat, q in flows.items():
                    if _int(q):
                        con.execute("INSERT INTO item_flows VALUES (?,?,?,?,?)", (uid, item_id, direction, str(cat), _int(q)))
            for prof, q in _tbl(it.get("prof")).items():
                if _int(q):
                    con.execute("INSERT INTO item_professions VALUES (?,?,?,?)", (uid, item_id, str(prof), _int(q)))
        m = _tbl(sess.get("money"))
        for direction, key in (("in", "inBy"), ("out", "outBy")):
            for cat, amount in _tbl(m.get(key)).items():
                if _int(amount):
                    con.execute("INSERT INTO money_flows VALUES (?,?,?,?)", (uid, direction, str(cat), _int(amount)))
        for tid, tr in _tbl(sess.get("transforms")).items():
            if not isinstance(tr, LuaTable):
                continue
            inp = _tbl(tr.get("input"))
            con.execute(
                "INSERT INTO transforms VALUES (?,?,?,?,?,?,?,?,?)",
                (uid, _int(tid), _str(tr.get("kind")), _int(tr.get("at")), _int(inp.get("itemID")), _str(inp.get("link")), _int(inp.get("qty")),
                 None if "found" not in inp else int(bool(inp.get("found"))), 1 if inp.get("ambiguous") else 0),
            )
            for out_id, q in _tbl(tr.get("outputs")).items():
                con.execute("INSERT INTO transform_outputs VALUES (?,?,?,?)", (uid, _int(tid), _int(out_id), _int(q)))
        for i, loc in enumerate(_tbl(sess.get("locations")).array(), 1):
            loc = _tbl(loc)
            con.execute("INSERT INTO locations VALUES (?,?,?,?,?)", (uid, i, _int(loc.get("at")), _str(loc.get("zone")), _str(loc.get("area"))))
        for i, e in enumerate(_tbl(_tbl(sess.get("deaths")).get("log")).array(), 1):
            e = _tbl(e)
            con.execute("INSERT INTO deaths VALUES (?,?,?,?,?)", (uid, i, _int(e.get("at")), _str(e.get("cause")), _str(e.get("killer"))))
        for i, n in enumerate(_tbl(sess.get("notes")).array(), 1):
            n = _tbl(n)
            con.execute("INSERT INTO notes VALUES (?,?,?,?,?)", (uid, i, _int(n.get("at")), _str(n.get("text")), _str(n.get("tag"))))
        self._write_valuations(uid, sess)

    def _write_valuations(self, uid, sess):
        snap = sess.get("snapshot")
        if not isinstance(snap, LuaTable) or _str(sess.get("state")) != "stopped":
            return
        con = self.con
        quotes, link_quotes = _tbl(snap.get("quotes")), _tbl(snap.get("linkQuotes"))
        fee, fee_src, max_age, at = _int(snap.get("feeBps")), _str(snap.get("feeSource")), _num(snap.get("maxAgeDays")), _int(snap.get("at"))

        def status(q):
            if not isinstance(q, LuaTable) or not _num(q.get("unit")):
                return "missing"
            age = _num(q.get("ageDays"))
            if age is None:
                return "unknown-age"
            return "stale" if max_age is not None and age > max_age else "ok"

        for item_id, entry in _tbl(snap.get("items")).items():
            if not isinstance(item_id, int):
                continue
            entry = _tbl(entry)
            info = _tbl(entry.get("info"))
            if info:
                con.execute(
                    "INSERT INTO items(item_id, name, quality, stack_size, vendor_sell, class_id, subclass_id, item_level, bind_type, updated_at)"
                    " VALUES (?,?,?,?,?,?,?,?,?,?) ON CONFLICT(item_id) DO UPDATE SET name=excluded.name, quality=excluded.quality,"
                    " stack_size=excluded.stack_size, vendor_sell=excluded.vendor_sell, class_id=excluded.class_id, subclass_id=excluded.subclass_id,"
                    " item_level=excluded.item_level, bind_type=excluded.bind_type, updated_at=excluded.updated_at WHERE excluded.updated_at >= COALESCE(items.updated_at, 0)",
                    (item_id, _str(info.get("name")), _int(info.get("quality")), _int(info.get("stackSize")), _int(info.get("sellPrice")),
                     _int(info.get("classID")), _int(info.get("subclassID")), _int(info.get("itemLevel")), _int(info.get("bindType")), at),
                )
            q = quotes.get(item_id)
            q = q if isinstance(q, LuaTable) else None
            con.execute(
                "INSERT INTO valuations(session_uid, item_id, link, destination, ah_unit, ah_provider, ah_age_days, vendor_sell, fee_bps, fee_source, max_age_days, quote_status, snapshot_at)"
                " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (uid, item_id, "", _str(entry.get("disposition")), _int(q.get("unit")) if q else None, _str(q.get("provider")) if q else None,
                 _num(q.get("ageDays")) if q else None, _int(info.get("sellPrice")), fee, fee_src, max_age, status(q), at),
            )
        for link, q in link_quotes.items():
            if not isinstance(link, str) or not isinstance(q, LuaTable):
                continue
            item_id = _int(q.get("itemID"))
            if item_id is None:
                continue
            entry = _tbl(_tbl(snap.get("items")).get(item_id))
            con.execute(
                "INSERT OR REPLACE INTO valuations(session_uid, item_id, link, destination, ah_unit, ah_provider, ah_age_days, vendor_sell, fee_bps, fee_source, max_age_days, quote_status, snapshot_at)"
                " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (uid, item_id, link, _str(entry.get("disposition")), _int(q.get("unit")), _str(q.get("provider")), _num(q.get("ageDays")),
                 _int(_tbl(entry.get("info")).get("sellPrice")), fee, fee_src, max_age, status(q), at),
            )


# ---------------------------------------------------------------------------
# Discovery and watching
# ---------------------------------------------------------------------------


def find_files(wow_dir: Path):
    """LazyPharm.lua under each account's SavedVariables. Only this addon's
    file is ever opened; other files in those folders are not read."""
    base = Path(wow_dir) / "WTF" / "Account"
    if not base.is_dir():
        return []
    return sorted(p for p in base.glob(f"*/SavedVariables/{SV_FILE}") if p.is_file())


class Watcher:
    """Polls candidate files. A file is imported once its size and mtime have
    been unchanged for `settle` seconds; a file that fails to parse (for
    example while the client is still writing it) is retried after it changes
    again or after `retry` seconds. Already archived content is skipped."""

    def __init__(self, con, files_fn, interval=2.0, settle=2.0, retry=30.0, log=print):
        self.importer = Importer(con, log)
        self.con = con
        self.files_fn = files_fn
        self.interval, self.settle, self.retry = interval, settle, retry
        self.log = log
        self.state = {}
        self.running = True

    def _done(self, sha):
        row = self.con.execute("SELECT 1 FROM imports WHERE sha256 = ? AND status IN ('ok', 'conflict', 'unsupported-schema') LIMIT 1", (sha,)).fetchone()
        return row is not None

    def poll(self, now=None):
        now = time.monotonic() if now is None else now
        results = []
        for path in self.files_fn():
            try:
                res = self._poll_file(path, now)
            except OSError as exc:
                # The client may replace or lock the file mid-check: try again
                # on a later poll; nothing was written to the archive.
                self.log(f"{path.name}: {exc.__class__.__name__}: {exc}; will retry")
                s = self.state.get(path)
                if s is not None:
                    s["failed_at"] = now
                continue
            if res:
                results.append(res)
        return results

    def _poll_file(self, path, now):
        try:
            st = path.stat()
        except FileNotFoundError:
            self.state.pop(path, None)
            return None
        sig = (st.st_size, st.st_mtime_ns)
        s = self.state.setdefault(path, {"sig": None, "since": now, "handled": None, "failed_at": None})
        if s["sig"] != sig:
            s["sig"], s["since"], s["failed_at"] = sig, now, None
            return None
        if now - s["since"] < self.settle or s["handled"] == sig:
            return None
        if s["failed_at"] is not None and now - s["failed_at"] < self.retry:
            return None
        sha = hashlib.sha256(path.read_bytes()).hexdigest()
        if self._done(sha):
            s["handled"] = sig
            return None
        res = self.importer.import_file(path)
        if res["status"] in ("invalid", "rejected"):
            s["failed_at"] = now
        else:
            s["handled"] = sig
        return res

    def run(self, max_seconds=None):
        start = time.monotonic()
        while self.running:
            try:
                self.poll()
            except (sqlite3.Error, OSError) as exc:
                self.log(f"{exc.__class__.__name__}, will retry: {exc}")
            if max_seconds is not None and time.monotonic() - start >= max_seconds:
                break
            time.sleep(self.interval)


def _pidfile(state_dir: Path) -> Path:
    return Path(state_dir) / "watch.pid"


def _alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    cmdline = Path(f"/proc/{pid}/cmdline")
    if cmdline.exists():
        return b"lazypharm_sync" in cmdline.read_bytes()
    return True


def running_pid(state_dir: Path):
    pf = _pidfile(state_dir)
    try:
        pid = int(pf.read_text().split()[0])
    except (OSError, ValueError, IndexError):
        return None
    return pid if _alive(pid) else None


# ---------------------------------------------------------------------------
# Reports
# ---------------------------------------------------------------------------


def _fmt_money(c):
    if c is None:
        return "?"
    sign = "-" if c < 0 else ""
    c = abs(int(round(c)))
    return f"{sign}{c // 10000}g {c // 100 % 100:02d}s {c % 100:02d}c"


def _rate(x):
    return "?" if x is None else f"{x:.1f}"


def report(con, kind, session=None, out=sys.stdout):
    if kind == "areas":
        rows = con.execute("SELECT char_key, zone, area, runs, active_seconds, deaths, est_net, est_net_per_hour, all_complete FROM v_area_history ORDER BY last_started DESC")
        print("Character\tZone\tArea\tRuns\tActive h\tDeaths\tEst. net\tEst. net/h\tComplete", file=out)
        for ck, zone, area, runs, active, deaths, net, nph, complete in rows:
            print(f"{ck}\t{zone or '?'}\t{area or 'Unknown area'}\t{runs}\t{(active or 0) / 3600:.2f}\t{deaths or 0}\t{_fmt_money(net)}\t{_fmt_money(nph)}\t{'yes' if complete else 'no'}", file=out)
        return
    if session in (None, "latest"):
        row = con.execute("SELECT uid FROM sessions ORDER BY started_at DESC LIMIT 1").fetchone()
        if not row:
            print("no sessions archived", file=out)
            return
        session = row[0]
    if kind == "items":
        print("Item\tGained\tUsed\tNet\tGained/h\tUsed/h\tStacks/h", file=out)
        for item_id, name, gained, used, net, gph, uph, sph in con.execute(
            "SELECT item_id, name, gained, used, net, gained_per_hour, used_per_hour, stacks_per_hour FROM v_item_gain_use WHERE session_uid = ? ORDER BY gained DESC, item_id",
            (session,),
        ):
            print(f"{name or 'item:' + str(item_id)}\t{gained}\t{used}\t{net}\t{_rate(gph)}\t{_rate(uph)}\t{_rate(sph) if sph is not None else 'unknown'}", file=out)
    elif kind == "sources":
        print("Source\tItem\tQty\tPer hour", file=out)
        for src, item_id, name, qty, ph in con.execute(
            "SELECT source, item_id, name, qty, per_hour FROM v_source_yields WHERE session_uid = ? ORDER BY source, qty DESC", (session,)
        ):
            print(f"{src}\t{name or 'item:' + str(item_id)}\t{qty}\t{_rate(ph)}", file=out)
    else:
        raise SystemExit(f"unknown report {kind!r}")


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def _files(args):
    if args.files:
        return lambda: [Path(f) for f in args.files]
    if args.wow_dir:
        return lambda: find_files(Path(args.wow_dir))
    raise SystemExit("give SavedVariables files or --wow-dir")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    default_db = str(DEFAULT_STATE_DIR / "lazypharm.sqlite3")

    p = sub.add_parser("import", help="import SavedVariables files once")
    p.add_argument("--db", default=default_db)
    p.add_argument("--wow-dir")
    p.add_argument("files", nargs="*")

    p = sub.add_parser("watch", help="import automatically whenever the client saves")
    p.add_argument("--db", default=default_db)
    p.add_argument("--wow-dir")
    p.add_argument("--interval", type=float, default=2.0)
    p.add_argument("--settle", type=float, default=2.0)
    p.add_argument("--retry", type=float, default=30.0)
    p.add_argument("--state-dir", default=str(DEFAULT_STATE_DIR))
    p.add_argument("--max-seconds", type=float, help=argparse.SUPPRESS)
    p.add_argument("files", nargs="*")

    for name in ("status", "stop"):
        p = sub.add_parser(name)
        p.add_argument("--state-dir", default=str(DEFAULT_STATE_DIR))

    p = sub.add_parser("report", help="print an archived report")
    p.add_argument("--db", default=default_db)
    p.add_argument("kind", choices=["areas", "items", "sources"])
    p.add_argument("--session")

    p = sub.add_parser("find", help="list LazyPharm SavedVariables files")
    p.add_argument("--wow-dir", required=True)

    args = ap.parse_args(argv)
    stamp = lambda msg: print(time.strftime("%Y-%m-%d %H:%M:%S ") + msg, flush=True)  # noqa: E731

    if args.cmd == "find":
        files = find_files(Path(args.wow_dir))
        for f in files:
            print(f)
        if not files:
            print("no LazyPharm.lua yet (the client writes it on /reload or logout)", file=sys.stderr)
        return 0
    if args.cmd == "status":
        pid = running_pid(Path(args.state_dir))
        print(f"watcher running (pid {pid})" if pid else "watcher not running")
        return 0 if pid else 1
    if args.cmd == "stop":
        pid = running_pid(Path(args.state_dir))
        if not pid:
            print("watcher not running")
            return 1
        os.kill(pid, signal.SIGTERM)
        for _ in range(50):
            if not _alive(pid):
                break
            time.sleep(0.1)
        print(f"stopped watcher (pid {pid})")
        return 0
    if args.cmd == "report":
        con = connect(Path(args.db))
        report(con, args.kind, args.session)
        return 0
    if args.cmd == "import":
        con = connect(Path(args.db))
        imp = Importer(con, stamp)
        files = _files(args)()
        if not files:
            print("nothing to import", file=sys.stderr)
            return 1
        bad = 0
        for f in files:
            res = imp.import_file(f)
            bad += res["status"] not in ("ok",)
        return 1 if bad else 0
    if args.cmd == "watch":
        state_dir = Path(args.state_dir)
        state_dir.mkdir(parents=True, exist_ok=True)
        other = running_pid(state_dir)
        if other and other != os.getpid():
            print(f"another watcher is running (pid {other})", file=sys.stderr)
            return 1
        con = connect(Path(args.db))
        w = Watcher(con, _files(args), args.interval, args.settle, args.retry, stamp)

        def stop(*_):
            w.running = False

        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)
        pf = _pidfile(state_dir)
        pf.write_text(f"{os.getpid()}\n")
        stamp(f"watching {args.wow_dir or ', '.join(args.files)} -> {args.db}")
        try:
            w.run(args.max_seconds)
        finally:
            with contextlib.suppress(OSError):
                if pf.read_text().split()[0] == str(os.getpid()):
                    pf.unlink()
            stamp("watcher stopped")
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
