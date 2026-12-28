"""Alternate two macOS bundles with an identical isolated warm launch profile."""
import argparse
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("baseline", type=Path)
parser.add_argument("candidate", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
results = []
with tempfile.TemporaryDirectory() as config:
    env = dict(os.environ, TERMATICA_CONFIG_DIR=config, TERMATICA_VERBOSE="1")
    env.pop("TERMATICA_RENDERER", None)
    for bundle in (args.baseline, args.candidate):
        assert (bundle/"Contents/MacOS/t").is_file()
    cli = args.baseline/"Contents/MacOS/t"
    for key, value in [("shell", '"/bin/echo"'), ("shellArguments", '["READY"]'),
                       ("updates.checkOnLaunch", "off"), ("plugins.hyprland-layout", "on")]:
        subprocess.run([cli, "c", "set", key, value], env=env, stdout=subprocess.DEVNULL, check=True)
    (Path(config)/"extensions/hyprland-layout").mkdir(parents=True, exist_ok=True)
    log = Path(config)/"launch.log"
    for i in range(42):
        candidate = (i+i//2)%2
        bundle = args.candidate if candidate else args.baseline
        with log.open("wb") as sink:
            child = subprocess.Popen([bundle/"Contents/MacOS/Termatica"], env=env, stdout=sink, stderr=sink)
            try:
                deadline = time.monotonic()+5
                while time.monotonic()<deadline:
                    data = log.read_text(errors="replace")
                    match = re.search(r"\+([0-9.]+)ms\] first terminal frame submitted", data)
                    if match and "first shell output" in data:
                        break
                    time.sleep(.01)
                else:
                    raise RuntimeError("Missing launch events")
                if i>=2:
                    results.append(dict(version="candidate" if candidate else "baseline",
                                        frame_ms=float(match[1])))
            finally:
                if child.poll() is None:
                    child.terminate()
                    try:
                        child.wait(timeout=4)
                    except subprocess.TimeoutExpired:
                        child.kill()
                        child.wait()
args.output.write_text(json.dumps(results, indent=2)+"\n")
for version in ("baseline", "candidate"):
    samples = [r["frame_ms"] for r in results if r["version"]==version]
    print(version, "median frame ms", statistics.median(samples), "n", len(samples))
