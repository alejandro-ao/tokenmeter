"""One-off: recover daily Claude totals from an old tokenlog HTML report.

Claude Code deletes its logs after a while, so days that predate the current logs only
survive in the report's embedded data. Adds the part of each day that the app is missing.

    python3 recover_from_report.py report.html usage.sqlite3 [--write]
"""
import collections, json, sqlite3, sys

report, database = sys.argv[1:3]
text = open(report, encoding="utf-8").read()
data, _ = json.JSONDecoder().raw_decode(text, text.index("const DATA = ") + len("const DATA = "))
db = sqlite3.connect(database)
have = dict(db.execute(
    "SELECT day, sum(input + output + cache_read + cache_write) FROM events WHERE agent = 'claude' GROUP BY day"))
have_model = {(d, m): t for d, m, t in db.execute(
    "SELECT day, provider || ':' || model, sum(input + output + cache_read + cache_write)"
    " FROM events WHERE agent = 'claude' GROUP BY 1, 2")}

# The report has per-day model totals but not per agent, so only trust models Claude alone used.
only_claude = {m["name"] for m in data["models"] if set(m["agents"]) == {"claude"}}
by_day = collections.defaultdict(dict)
for row in data["modelDaily"]:
    if row["name"] in only_claude:
        by_day[row["date"]][row["name"]] = row["value"]

rows = []
for day in data["daily"]:
    date = day["date"]
    missing = day["agents"].get("claude", 0) - have.get(date, 0)
    if missing <= 0:
        continue
    for name, value in by_day[date].items():
        part = min(missing, value - have_model.get((date, name), 0))
        if part > 0:
            provider, model = name.split(":", 1)
            rows.append((date, "claude", provider, model, part))
            missing -= part
    if missing:
        rows.append((date, "claude", "anthropic", "unknown", missing))

models = collections.Counter()
for r in rows:
    models[r[3]] += r[4]
print(f"{len(rows)} rows, {len({r[0] for r in rows})} days, {sum(r[4] for r in rows):,} tokens", dict(models))
if "--write" in sys.argv:
    with db:
        db.executemany("INSERT OR REPLACE INTO recovered VALUES (?, ?, ?, ?, ?)", rows)
    print("written")
