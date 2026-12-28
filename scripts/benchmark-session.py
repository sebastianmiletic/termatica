"""Measure isolated macOS terminal launches, footprint, PTY replies and process cost."""
import argparse
import ctypes
import json
import os
from pathlib import Path
import re
import subprocess as sp
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("output", type=Path)
parser.add_argument("--app", type=Path, default=Path("build/Termatica.app"))
parser.add_argument("--baseline", type=Path)
parser.add_argument("--rounds", type=int, default=3)
parser.add_argument("--full-history",action="store_true",help="send 60,600 lines to fill the default history ring")
parser.add_argument("--changing",action="store_true",help="number every line to force visible scrolling")
parser.add_argument("--renderer", choices=["appkit","metal"], default="appkit")
parser.add_argument("--only", nargs="+")
parser.add_argument("--battery", action="store_true", help="sample whole-Mac discharge once per second while unplugged")
parser.add_argument("--idle", type=float, default=5)
args = parser.parse_args()
clock = ctypes.CDLL(None).clock_gettime_nsec_np
clock.restype = ctypes.c_uint64
# Darwin CLOCK_MONOTONIC_RAW, matching session-probe.c even after system sleep.
def now():
    return clock(4)

def battery_sample():
    # Keep only the electrical readings. Never log device identifiers.
    data=sp.check_output(["ioreg","-r","-c","AppleSmartBattery"],text=True)
    if not re.search(r'"ExternalConnected" = No',data):
        raise RuntimeError("battery readings require an unplugged portable Mac")
    voltage=int(re.search(r'"Voltage" = (\d+)',data)[1])
    current=int(re.search(r'"InstantAmperage" = (-?\d+)',data)[1])
    if current>=2**63:
        current-=2**64
    return -current*voltage/1e6  # mA times mV to watts

def stats(pid):
    return list(map(int, sp.check_output([probe,"stats",str(pid)]).split()))

def cost(a,b):
    seconds=(b[0]-a[0])/1e9
    return dict(cpu_percent=100*(b[1]-a[1])/(b[0]-a[0]),
                wakeups_s=(b[4]-a[4])/seconds,
                process_mw=(b[3]-a[3])/1e6/seconds if b[3]>a[3] else None)

def p95(values):
    return sorted(values)[(len(values)*95+99)//100-1]/1e6

def measure(name,folder):
    result=folder/"result"
    runner=folder/"run"
    runner.write_text(f'#!/bin/zsh -f\nexec "{probe}" "{result}"\n')
    runner.chmod(0o700)
    env=dict(os.environ)
    for key in list(env):
        if key.startswith("TERMATICA_"):del env[key]
    shell=["/bin/zsh","-f",str(runner)]
    apps=Path("/Applications")
    if name in ("baseline","termatica"):
        binary=(args.baseline if name=="baseline" else args.app).resolve()/"Contents/MacOS"
        env.update(TERMATICA_CONFIG_DIR=str(folder),TERMATICA_VERBOSE="1")
        for k,v in (("shell",shell[0]),("shellArguments",shell[1:]),("updates.checkOnLaunch","off"),
                    ("appearance.renderer",args.renderer),("fontName","Monaco"),("fontSize",11)):
            sp.run([binary/"t","c","set",k,json.dumps(v) if v!="off" else v],check=True,
                   env=env,stdout=sp.DEVNULL)
        cmd=[binary/"Termatica"]
    elif name=="kitty":
        cmd=[apps/"kitty.app/Contents/MacOS/kitty","--config","NONE","-o","font_family=Monaco","-o","font_size=11",*shell]
    elif name=="ghostty":
        cmd=["open","-na",apps/"Ghostty.app","--args","--config-default-files=false","--font-family=Monaco","--font-size=11","--initial-command="+" ".join(shell)]
    elif name=="alacritty":
        cmd=[apps/"Alacritty.app/Contents/MacOS/alacritty","--config-file","/dev/null","-o",'font.normal.family="Monaco"',"-o","font.size=11","-e",*shell]
    elif name=="wezterm":
        lua=folder/"wezterm.lua"
        lua.write_text('local w=require "wezterm"\nreturn {font=w.font("Monaco"),font_size=11,enable_tab_bar=false,window_close_confirmation="NeverPrompt"}')
        cmd=[apps/"WezTerm.app/Contents/MacOS/wezterm","--config-file",lua,"start","--always-new-process","--",*shell]
    elif name=="rio":
        env["XDG_CONFIG_HOME"]=str(folder)
        (folder/"rio").mkdir()
        (folder/"rio/config.toml").write_text('[fonts]\nfamily="Monaco"\nsize=11\n')
        cmd=[apps/"Rio.app/Contents/MacOS/rio","-e",*shell]
    else:
        raise ValueError(name)
    with (folder/"app.log").open("w") as log:
        start=now()
        proc=sp.Popen(cmd,env=env,cwd=folder,stdout=log,stderr=log)
        pid=proc.pid
        try:
            for _ in range(1000):
                if result.exists() and result.stat().st_size:break
                time.sleep(.01)
            else:raise RuntimeError(f"{name} did not launch the probe")
            if name=="ghostty":
                processes=sp.check_output(["ps","-axo","pid=,command="],text=True)
                pid,=[int(line.split()[0]) for line in processes.splitlines() if "Ghostty.app/Contents/MacOS/ghostty" in line and str(runner) in line]
            out=dict(start_ms=(int(result.read_text().splitlines()[0])-start)/1e6)
            time.sleep(1.2)
            a=stats(pid)
            if args.battery:
                out["idle_system_w"]=[]
                end=time.monotonic()+args.idle
                while time.monotonic()<end:
                    out["idle_system_w"].append(battery_sample())
                    time.sleep(max(0,min(1,end-time.monotonic())))
                out["active_system_w"]=[]
                next_sample=time.monotonic()+0.5
            else:
                time.sleep(args.idle)
            b=stats(pid)
            out.update(idle=cost(a,b),idle_mib=b[2]/1048576)
            (folder/"result.go").touch()
            for _ in range(3000):
                data=result.read_text().splitlines()
                if data[-1]=="timeout":raise RuntimeError(f"{name} timed out after {len(data)-2} replies")
                if data[-1]=="done":break
                if args.battery and time.monotonic()>=next_sample:
                    out["active_system_w"].append(battery_sample())
                    next_sample+=1
                time.sleep(.01)
            else:raise RuntimeError(f"{name} failed to acknowledge all cursor reports")
            c=stats(pid)
            # Preserve the immediate measurement and report the footprint
            # after presentation and transient graphics resources settle.
            time.sleep(1)
            out["settled_mib"]=stats(pid)[2]/1048576
            out["lines"]=60600 if args.full_history else 9600
            samples=list(map(int,data[1:-1]))
            assert len(samples)==700
            out.update(active=cost(b,c),loaded_mib=c[2]/1048576,
                       reply_p95_ms=p95(samples[:100]),scroll_reply_p95_ms=p95(samples[100:]))
            if name in ("baseline","termatica"):
                text=(folder/"app.log").read_text()
                if f"renderer selected: {args.renderer}" not in text or "falling back to AppKit" in text:
                    raise RuntimeError(f"Could not verify {args.renderer} renderer")
                out["renderer"]=args.renderer
                out["changing"]=args.changing
                match=re.search(r'\+([0-9.]+)ms\] first terminal frame submitted',text)
                if match:out["frame_ms"]=float(match[1])
            return out
        finally:
            if pid!=proc.pid:
                # Only stop the unique instance carrying our temporary runner path.
                command=sp.run(["ps","-p",str(pid),"-o","command="],capture_output=True,text=True).stdout
                if str(runner) in command:os.kill(pid,15)
            if proc.poll() is None:proc.terminate()
            try:proc.wait(timeout=4)
            except sp.TimeoutExpired:proc.kill();proc.wait()

names=args.only or (["baseline"] if args.baseline else [])+["termatica","kitty","ghostty","alacritty","wezterm","rio"]
if args.rounds<1 or args.idle<=0:
    parser.error("rounds and idle duration must be positive")
if not args.baseline and "baseline" in names:
    parser.error("provide --baseline to test the previous app")
records=[]
failed=False
with tempfile.TemporaryDirectory(dir="/tmp") as root:
    probe=Path(root)/"probe"
    sp.run(["clang","-O2","-Wall",f"-DCHANGING={int(args.changing)}",f"-DBURST_LINES={101 if args.full_history else 16}",Path(__file__).with_name("session-probe.c"),"-o",probe],check=True)
    sp.check_output([probe])  # Exclude first execution of the freshly compiled probe.
    for i in range(args.rounds):
        for name in names[i%len(names):]+names[:i%len(names)]:
            folder=Path(root)/f"{name}-{i}"
            folder.mkdir()
            try:
                row=dict(name=name,round=i+1,**measure(name,folder))
            except (RuntimeError, OSError, sp.SubprocessError, ValueError) as error:
                failed=True
                row=dict(name=name,round=i+1,error=str(error))
            print(json.dumps(row),flush=True)
            records.append(row)
            args.output.write_text(json.dumps(records,indent=2)+"\n")
if failed:
    raise SystemExit("One or more measurements failed. Inspect the error entries in the report.")
