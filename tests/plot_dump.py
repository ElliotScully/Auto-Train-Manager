"""Plots an atm-render JSON dump (rails + planned signals) to PNG with pycairo.

Input comes from tests/plan_dump.sh.
Usage: python3 -I tests/plot_dump.py <dump.json> <out.png> <cx> <cy> [half_size=40]
       python3 -I tests/plot_dump.py <dump.json> <out.png> overview
Rails are grey (elevated: brown), rail signals green, chain signals blue
(filled = new, ring = existing signal that stays; letter = role Entry/eXit/Internal/Stacker exit/Mainline/Loop),
short_exit warnings orange crosses. Each signal has a tick toward its travel direction.
"""
import json
import math
import sys

import cairo


def vec(d):
    a = d * math.pi / 8
    return math.sin(a), -math.cos(a)


def rail_points(r, n=8):
    a, b = r["a"], r["b"]
    ax, ay, bx, by = a["x"], a["y"], b["x"], b["y"]
    # End directions point out of the rail; the curve leaves each end against them.
    ux, uy = vec(a["d"])
    vx, vy = vec(b["d"])
    det = ux * vy - uy * vx
    if abs(det) < 1e-6:
        return [(ax, ay), (bx, by)]
    # Solve a + s*u = b + t*v for the control point.
    s = ((bx - ax) * vy - (by - ay) * vx) / det
    cx, cy = ax + s * ux, ay + s * uy
    pts = []
    for k in range(n + 1):
        t = k / n
        x = (1 - t) ** 2 * ax + 2 * (1 - t) * t * cx + t * t * bx
        y = (1 - t) ** 2 * ay + 2 * (1 - t) * t * cy + t * t * by
        pts.append((x, y))
    return pts


def main():
    dump = json.load(open(sys.argv[1]))
    out = sys.argv[2]
    rails = dump["rails"]
    if sys.argv[3] == "overview":
        xs = [r["x"] for r in rails]
        ys = [r["y"] for r in rails]
        x0, x1, y0, y1 = min(xs) - 5, max(xs) + 5, min(ys) - 5, max(ys) + 5
        scale = 2400 / max(x1 - x0, y1 - y0)
    else:
        cx, cy = float(sys.argv[3]), float(sys.argv[4])
        h = float(sys.argv[5]) if len(sys.argv) > 5 else 40
        x0, x1, y0, y1 = cx - h, cx + h, cy - h, cy + h
        scale = 1000 / (2 * h)
    w, hgt = int((x1 - x0) * scale), int((y1 - y0) * scale)
    surf = cairo.ImageSurface(cairo.FORMAT_RGB24, w, hgt)
    c = cairo.Context(surf)
    c.set_source_rgb(1, 1, 1)
    c.paint()
    c.scale(scale, scale)
    c.translate(-x0, -y0)

    c.set_line_width(max(0.3, 1.2 / scale))
    for r in rails:
        if not (x0 - 10 < r["x"] < x1 + 10 and y0 - 10 < r["y"] < y1 + 10):
            continue
        c.set_source_rgb(0.55, 0.35, 0.2) if r["a"]["l"] == 1 else c.set_source_rgb(0.45, 0.45, 0.45)
        pts = rail_points(r)
        c.move_to(*pts[0])
        for p in pts[1:]:
            c.line_to(*p)
        c.stroke()
        if scale > 5:
            c.set_source_rgb(0.75, 0.75, 0.75)
            for e in (r["a"], r["b"]):
                c.arc(e["x"], e["y"], 0.15, 0, 2 * math.pi)
                c.fill()

    rad = max(0.45, 3 / scale)
    for p in dump["placements"]:
        if not (x0 < p["x"] < x1 and y0 < p["y"] < y1):
            continue
        c.set_source_rgb(0.1, 0.7, 0.1) if p["k"] == "rail" else c.set_source_rgb(0.1, 0.3, 0.95)
        c.arc(p["x"], p["y"], rad, 0, 2 * math.pi)
        if p.get("r") == "kept":
            c.set_line_width(rad / 3)
            c.stroke()
        else:
            c.fill()
        if scale > 5 and p.get("r") not in (None, "", "kept"):
            c.set_font_size(rad * 1.1)
            c.move_to(p["x"] + rad * 1.2, p["y"] - rad * 0.6)
            c.show_text({"entry": "E", "exit": "X", "stacker_exit": "S", "mainline": "M", "loop": "L", "internal": "I"}[p["r"]])
        dx, dy = vec(p["d"])
        c.set_line_width(rad / 2)
        c.move_to(p["x"], p["y"])
        c.line_to(p["x"] + dx * rad * 2.2, p["y"] + dy * rad * 2.2)
        c.stroke()
    c.set_source_rgb(1, 0.5, 0)
    c.set_line_width(rad / 2)
    for x in dump["warnings"]:
        if x["k"] == "short_exit" and x0 < x["x"] < x1 and y0 < x["y"] < y1:
            c.move_to(x["x"] - rad, x["y"] - rad)
            c.line_to(x["x"] + rad, x["y"] + rad)
            c.move_to(x["x"] - rad, x["y"] + rad)
            c.line_to(x["x"] + rad, x["y"] - rad)
            c.stroke()
    surf.write_to_png(out)


if __name__ == "__main__":
    main()
