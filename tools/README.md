# LazyPharm sync: SavedVariables to SQLite

The addon cannot write to a database. The game saves LazyPharm's data to
`WTF/Account/<account>/SavedVariables/LazyPharm.lua` when you `/reload`, log
out or exit. `lazypharm_sync.py` watches that file and copies each saved run
into a local SQLite database. Runs stay in the database even after the addon no
longer keeps them.

It uses only the Python 3 standard library. It reads the file as plain data
and never runs it as Lua. It never writes to the file. No network access, and
no admin or system service.

The addon works the same whether the watcher is running or not. When the
watcher starts again, it imports whatever the game saved while it was stopped.
Changes made in game since the last save are not visible until the next
`/reload` or logout.

## Paths

| What | Default |
| --- | --- |
| Script | `~/.local/share/lazypharm/lazypharm_sync.py` |
| Database | `~/.local/share/lazypharm/lazypharm.sqlite3` |
| Watcher log | `~/.local/share/lazypharm/watch.log` |
| Watcher PID file | `~/.local/share/lazypharm/watch.pid` |

`$XDG_DATA_HOME` replaces `~/.local/share` when it is set.

## Commands

```bash
S=~/.local/share/lazypharm/lazypharm_sync.py
WOW="$HOME/games/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_"

# Start watching in the background (checks every 2 s; imports once a save is stable)
setsid nohup python3 "$S" watch --wow-dir "$WOW" >> ~/.local/share/lazypharm/watch.log 2>&1 < /dev/null &

python3 "$S" status                  # is the watcher running?
python3 "$S" stop                    # stop it
python3 "$S" find --wow-dir "$WOW"   # which LazyPharm.lua files exist
python3 "$S" import --wow-dir "$WOW" # one-shot import without the watcher

python3 "$S" report areas                    # runs grouped by character, Zone and Area
python3 "$S" report items  [--session UID]   # gained/used/net and rates (default: latest run)
python3 "$S" report sources [--session UID]  # yields by source (skinning, loot, ...)
```

Only one watcher runs at a time. A file that fails to parse, for example while
the game is still writing it, is left alone. The watcher tries it again after
the file changes or after 30 seconds. Every import attempt is logged in the
`imports` table.

### Starting it at login (optional)

The watcher does not start itself after a reboot. To have it start at login,
you can add a user-level systemd unit, which needs no admin rights:

```ini
# ~/.config/systemd/user/lazypharm-sync.service
[Unit]
Description=LazyPharm SavedVariables to SQLite

[Service]
ExecStart=/usr/bin/python3 %h/.local/share/lazypharm/lazypharm_sync.py watch --wow-dir "%h/games/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_"
Restart=on-failure

[Install]
WantedBy=default.target
```

Then run `systemctl --user enable --now lazypharm-sync`. If you use the unit,
stop the `nohup` watcher first.

## What is stored

- **`sessions`**: one row per run, with character, realm, faction, start and
  stop times, active and dead seconds, the originating **Zone** and **Area**,
  the optional farm-spot label, the run's state, and the headline estimates
  saved with it. These are frozen at Stop; a run still in progress has a live
  estimate, marked by `summary_live`.
- **`events`**: the raw facts, in order. Each event has its wall time, its
  active-time offset, the zone and area at that moment, the item, a signed
  quantity, the source or reason, its evidence and confidence, and any link to
  a disenchant. Receipts also carry the AH quote, AH cut, vendor price and
  modeled DE value captured at pickup. Event types are receipts (`in`),
  losses (`out`), reclassified receipts (`reclass`), withdrawn losses
  (`unbook`), money, pause/resume/stop, area changes, deaths and notes. Events
  are never changed once archived.
- **`item_flows`, `money_flows`, `session_items`, `transforms`,
  `transform_outputs`, `locations`, `deaths`, `notes`**: the run's totals as
  the addon last saved them. `session_items` holds the opening count, the
  count changed while paused, the expected closing count and the observed
  closing count.
- **`valuations`**: the prices a stopped run was valued with. This includes AH
  or Vendor, the Auctionator unit price and its age, the vendor sell price, the
  AH cut and whether the quote was ok, stale or missing. A run is never
  repriced later.
- **Views**: `v_item_gain_use`, `v_source_yields`, `v_area_history`,
  `v_pickup_values` (AH and vendor totals at each pickup's price, from the
  receipt events), and `v_event_item_flows`, which rebuilds the flow totals from
  the raw events.

Reimporting the same file, or restarting the watcher, adds nothing. If a run
in the file changed, its totals are updated and its new events are added. An
older copy of a run never replaces a newer one. If an event conflicts with one
already archived, the database keeps what it has and records the conflict in
`conflicts`. Data written by a newer addon version is refused. Account folder
names are not copied; runs are tagged with a short hash of the folder name.

## Backup and export

```bash
sqlite3 ~/.local/share/lazypharm/lazypharm.sqlite3 ".backup lazypharm-backup.sqlite3"
sqlite3 -header -csv ~/.local/share/lazypharm/lazypharm.sqlite3 "SELECT * FROM v_area_history" > areas.csv
```

## Tests

`bash LazyPharm/tests/check.sh` includes the importer tests. They build saved
files with the real addon modules and cover the parser, repeat imports,
conflicts, half-written files, newer schemas and a time-limited watcher
process.
