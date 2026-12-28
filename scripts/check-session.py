"""Recompute launch, CPU, power and response medians from session JSON."""
import json
import math
import statistics
import sys
from pathlib import Path

def read_field(record, field):
    value = record
    for key in field.split("."):
        value = value[key]
    return value

def summarize(records):
    if not records:
        raise ValueError("empty session report")
    columns = ["start_ms", "idle_mib", "loaded_mib", "idle.cpu_percent",
               "active.cpu_percent", "idle.process_mw", "active.process_mw",
               "reply_p95_ms", "scroll_reply_p95_ms"]
    if any("settled_mib" in r for r in records):
        if any("settled_mib" not in r or "lines" not in r for r in records):
            raise ValueError("incomplete footprint measurements")
        if len({r["lines"] for r in records})!=1:
            raise ValueError("cannot combine different output volumes")
        columns.insert(3,"settled_mib")
    terms=[r for r in records if r["name"] in ("termatica","baseline")]
    if len({(r.get("renderer"),r.get("changing")) for r in terms})>1:
        raise ValueError("cannot combine different renderers or workloads")
    print("\t".join(["name", "rounds", *columns, "frame_ms"]))
    rounds = set(range(1, max(d["round"] for d in records) + 1))
    for name in sorted({d["name"] for d in records}):
        rows = [d for d in records if d["name"] == name]
        if len(rows) != len(rounds) or {d["round"] for d in rows} != rounds:
            raise ValueError(f"{name} has missing or duplicate rounds")
        if any("error" in d for d in rows):
            raise ValueError(f"{name} has failed samples")
        result = [name, str(len(rows))]
        for column in columns + ["frame_ms"]:
            if column == "frame_ms" and name not in ("termatica", "baseline"):
                result.append("n/a")
                continue
            values = [read_field(d, column) for d in rows]
            if column.endswith("process_mw"):
                values = [v for v in values if v is not None]
            if any(v < 0 or not math.isfinite(v) for v in values):
                raise ValueError(f"{name} has invalid {column}")
            result.append(f"{statistics.median(values):.3f}" if values else "n/a")
        print("\t".join(result))

if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 scripts/check-session.py <session.json>")
    summarize(json.loads(Path(sys.argv[1]).read_text()))
