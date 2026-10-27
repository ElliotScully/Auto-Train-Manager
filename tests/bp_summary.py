"""Summarises tests/bp_check.sh output: one line per blueprint with the
author's signal count, the plan's changes and every violation or warning.
Usage: python3 -I tests/bp_summary.py <bp_check output>"""
import re
import sys

names, rows, order = {}, {}, []
current = None
for line in open(sys.argv[1]):
    line = line.rstrip("\n")
    m = re.match(r'BP (bp\d+) "(.*)" rails (\d+) signals (\d+)', line)
    if m:
        names[m.group(1)] = (m.group(2), int(m.group(3)), int(m.group(4)))
        continue
    m = re.match(r"built_check (\S+)", line)
    if m:
        current = m.group(1)
        continue
    m = re.match(r"surface (\S+) force", line)
    if m:
        current = m.group(1)
        order.append(current)
        rows[current] = {"issues": [], "warnings": []}
        continue
    if current is None:
        continue
    row = rows[current]
    m = re.match(r"placements (\d+) rail (\d+) chain (\d+) removals (\d+) kept (\d+)", line)
    if m:
        row["placed"], row["removed"], row["kept"] = int(m.group(1)), int(m.group(4)), int(m.group(5))
    elif line.startswith("warning "):
        row["warnings"].append(line[8:])
    elif line.startswith("violation"):
        row["issues"].append(line[10:])
    elif line.startswith("built "):
        row["built"] = line

for s in order:
    name, rails, signals = names.get(s, ("?", 0, 0))
    r = rows[s]
    print(f"{s} {name[:58]:58} rails {rails:5} author {signals:4} | placed {r.get('placed', 0):4} "
          f"removed {r.get('removed', 0):4} kept {r.get('kept', 0):4} | {'; '.join(r['warnings'])}")
    for i in r["issues"]:
        print("     ", i)
