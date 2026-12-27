"""Validate every published rate against the driver and summarize strict wins."""
import csv
from pathlib import Path
import re
from statistics import geometric_mean
import sys

def read_run(folder):
    rows = list(csv.reader((folder / "matrix.tsv").open(), delimiter="\t"))
    names = rows[0][2:]
    assert names == ["termatica","kitty","ghostty","alacritty","wezterm","rio"]
    assert len(rows) == 14 and all(len(row) == 8 for row in rows)
    manifest = (folder / "manifest.tsv").read_text().splitlines()
    for name in names:
        assert any(line.startswith(name + "\tOK\tFRESH\t") for line in manifest)
    values = [list(map(float,row[2:])) for row in rows[1:13]]
    for col,name in enumerate(names):
        for j,mode in enumerate(("parser","render")):
            raw = (folder / f"{name}-{mode}.txt").read_text()
            clean = re.sub(r"\033\[[0-9;]*m","",raw)
            measured = list(map(float,re.findall(r"@\s+([.0-9]+)\s+MB/s",clean)))
            assert measured == [row[col] for row in values[j*6:j*6+6]], (folder,name,mode)
        assert round(geometric_mean(row[col] for row in values),1) == float(rows[-1][col+2])
    return values

def table(runs):
    display = ["Termatica","Kitty","Ghostty","Alacritty","WezTerm","Rio"]
    means = []
    for col,name in enumerate(display):
        vals = [row[col] for run in runs for row in run]
        parser = geometric_mean(v for i,v in enumerate(vals) if i%12 < 6)
        render = geometric_mean(v for i,v in enumerate(vals) if i%12 >= 6)
        wins = sum(row[col] > max(row[:col]+row[col+1:]) for run in runs for row in run)
        means.append((geometric_mean(vals), name, parser, render, wins))
    report = "| Terminal | Parser | Render enabled | Overall | Wins |\n|---|---:|---:|---:|---:|\n"
    for overall,name,parser,render,wins in sorted(means,reverse=True):
        report += f"| {name} | {parser:.1f} | {render:.1f} | **{overall:.1f}** | {wins}/{len(vals)} |\n"
    return report

if __name__ == "__main__":
    runs = [read_run(Path(folder)) for folder in sys.argv[1:]]
    if not runs:
        sys.exit("usage: python3 scripts/check-matrix.py <run directory> ...")
    print(table(runs))
