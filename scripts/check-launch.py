"""Launch an isolated app and validate early PTY dimensions and frame submission."""
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

app = Path(__file__).resolve().parents[1] / "build/Termatica.app/Contents/MacOS"
with tempfile.TemporaryDirectory(prefix="termatica-launch-") as root:
    env = dict(os.environ, TERMATICA_CONFIG_DIR=root, TERMATICA_VERBOSE="1")
    root_path = Path(root)
    subprocess.run([app / "t", "c", "list"], env=env, check=True)
    profile = json.loads((root_path / "config.json").read_text())
    assert profile["theme"] == "ghost-glass"
    assert (profile["fontName"], profile["fontSize"]) == ("SF Mono", 11)
    assert profile["appearance"]["renderer"] == "appkit"
    assert profile["motion"]["launchDuration"] == 0.30
    assert profile["keybindings"]["newVerticalTab"] == "cmd+shift+t"
    builtins = {"hyprland-layout", "borderless-window", "unicode-rendering",
                "osc-integration", "hidden-path"}
    assert {k for k, v in profile["plugins"].items() if v == "on"} == builtins
    ready = root_path / "ready"
    probe = 'test "$TERMATICA_HIDDEN_PATH" = 1 && test -r "$TERM_HP" && echo READY > "$1" && echo READY'
    for key, value in [
        ("shell", '"/bin/sh"'),
        ("shellArguments", json.dumps(["-c", probe, "probe", str(ready)])),
        ("updates.checkOnLaunch", "off"),
    ]:
        subprocess.run([app / "t", "c", "set", key, value], env=env, check=True)
    assert not any((root_path / "extensions" / name).exists() for name in builtins)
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
            assert ready.read_text().strip() == "READY"
            for name in builtins:
                assert (root_path / "extensions" / name / "extension.json").is_file()
            match = re.search(r"started /bin/sh .*?\((\d+)x(\d+)\)", text)
            if not 0 <= text.find("initial PTY launched") < text.find("application delegate started"):
                raise SystemExit("First PTY did not start before AppKit launch")
            if "Hyprland mode" not in text or not match or min(map(int, match.groups())) <= 2:
                raise SystemExit("Invalid initial grid\n" + text)
            for line in text.splitlines():
                if any(mark in line for mark in ("started /bin/sh", "first shell", "first terminal")):
                    print(line)
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
