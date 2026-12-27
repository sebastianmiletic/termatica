"""Validate synthetic workload results, optionally against a same-host baseline."""
import argparse
import json
import math
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("result", type=Path)
parser.add_argument("--baseline", type=Path)
args = parser.parse_args()
result = json.loads(args.result.read_text())
baseline = json.loads(args.baseline.read_text()) if args.baseline else None
if result["frames"] != 256 or result["panes"] != 4 or result["shared_first_rows"] < 224:
    raise SystemExit("Stream frame count or unchanged-row reuse regressed")
for key in ("stream_p95_ms", "synthetic_echo_p95_ms"):
    value = result[key]
    # Allow slow CI hosts. Use the tighter relative limit on dedicated hardware.
    ceiling = baseline[key] * 1.05 if baseline else 8.33
    if not math.isfinite(value) or not 0 < value <= ceiling:
        raise SystemExit(f"{key} = {value} ms, limit {ceiling} ms")
print("Stream checks passed", result)
