"""Check the bundled CLI without Kitty or a running app."""
import fcntl
import os
from pathlib import Path
import pty
import re
import struct
import subprocess
import tempfile
import termios
from threading import Thread

bin_dir = Path(__file__).resolve().parents[1] / "build/Termatica.app/Contents/MacOS"
with tempfile.TemporaryDirectory() as config:
    env = dict(os.environ, TERMATICA_CONFIG_DIR=config, TERM="xterm-256color")
    env.pop("NO_COLOR", None)
    def run(*args, **options):
        return subprocess.run([bin_dir / args[0], *args[1:]], env=env,
                              timeout=45, stderr=subprocess.PIPE, **options)

    plain = run("termatica", "bench", check=True, stdout=subprocess.PIPE).stdout
    assert b"\x1b" not in plain and b"\r" not in plain
    for name in ("ASCII", "Unicode", "Dense styles", "ANSI controls", "Scroll region", "Text", "Image"):
        value = re.search(r"^" + name + r" +([0-9.]+)", plain.decode(), re.M)
        assert value and float(value[1]) > 0, plain
    assert run("t", "b", "invalid", stdout=subprocess.PIPE).returncode == 2
    for width, alias in [(32, "b"), (80, "benchmark")]:
        master, slave = pty.openpty()
        try:
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 25, width, 0, 0))
            if width == 32:
                env["NO_COLOR"] = "1"
            else:
                env.pop("NO_COLOR", None)
            output = bytearray()
            def collect():
                while True:
                    try:
                        block = os.read(master, 4096)
                    except OSError:
                        return
                    if not block:
                        return
                    output.extend(block)
            reader = Thread(target=collect, daemon=True)
            reader.start()
            run("t", alias, stdout=slave, check=True)
            os.close(slave)
            slave = None
            reader.join(timeout=3)
            data = output.decode()
            assert ("\x1b[1;36m" in data) == (width == 80)
            assert "100%" in data and "Median" in data and "P95" in data, data
            lines = re.sub(r"\x1b\[[0-9;]*[mK]", "", data).splitlines()
            assert all(len(line) < width for line in lines), lines
        finally:
            if slave is not None:
                os.close(slave)
            os.close(master)
print("Inline benchmark checks passed")
