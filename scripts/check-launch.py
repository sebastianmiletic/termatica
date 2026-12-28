"""Launch an isolated app and validate early PTY dimensions and frame submission."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

app = Path(__file__).resolve().parents[1] / "build/Termatica.app/Contents/MacOS"
with tempfile.TemporaryDirectory(prefix="termatica-launch-") as root:
    env = dict(os.environ, TERMATICA_CONFIG_DIR=root, TERMATICA_VERBOSE="1")
    for key, value in [
        ("shell", '"/bin/echo"'),
        ("shellArguments", '["READY"]'),
        ("updates.checkOnLaunch", "off"),
        ("plugins.hyprland-layout", "on"),
    ]:
        subprocess.run([app / "t", "c", "set", key, value], env=env, check=True)
    # Model the installed declarative layout plugin on subsequent launches.
    (Path(root) / "extensions/hyprland-layout").mkdir(parents=True, exist_ok=True)
    log = Path(root) / "launch.log"
    with log.open("wb") as sink:
        child = subprocess.Popen([app / "Termatica"], env=env, stdout=sink, stderr=sink)
        try:
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline and child.poll() is None:
                text = log.read_text(errors="replace")
                if all(event in text for event in ("first terminal frame submitted", "first shell output", "Hyprland mode")):
                    break
                time.sleep(0.05)
            else:
                raise SystemExit("Missing launch events\n" + log.read_text(errors="replace"))
            match = re.search(r"started /bin/echo .*?\((\d+)x(\d+)\)", text)
            if not 0 <= text.find("initial PTY launched") < text.find("application delegate started"):
                raise SystemExit("First PTY did not start before AppKit launch")
            if "Hyprland mode" not in text or not match or min(map(int, match.groups())) <= 2:
                raise SystemExit("Invalid initial grid\n" + text)
            for line in text.splitlines():
                if any(mark in line for mark in ("started /bin/echo", "first shell", "first terminal")):
                    print(line)
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
