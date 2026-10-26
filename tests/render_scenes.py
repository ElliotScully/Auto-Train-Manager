"""Renders scene dumps from tests/scenes.sh as semi-realistic top-down PNGs.

Usage: python3 -I tests/render_scenes.py <scene.json> [...]   (writes <scene>.png next to each)

Rails are drawn with ballast, sleepers and two steel rails. Each engine rail
block gets its own tint, so a block that spans more than it should is easy
to see. Signals sit where the game put them: rail signals have a green lamp,
chain signals a blue one; the arrow shows the travel direction the signal
controls. Outline: white = new, yellow = existing kept, grey = edge signal
left alone. A red cross marks a signal not attached to any rail.
"""
import colorsys
import json
import math
import os
import sys

import cairo

PX = 20  # pixels per tile
LEGEND_H = 70


def unit(d):
    a = d * math.pi / 8
    return math.sin(a), -math.cos(a)


def rail_points(r, n=12):
    a, b = r["a"], r["z"]
    ax, ay, bx, by = a["x"], a["y"], b["x"], b["y"]
    ux, uy = unit(a["d"])
    vx, vy = unit(b["d"])
    det = ux * vy - uy * vx
    if abs(det) < 1e-6:
        return [(ax + (bx - ax) * k / n, ay + (by - ay) * k / n) for k in range(n + 1)]
    s = ((bx - ax) * vy - (by - ay) * vx) / det
    cx, cy = ax + s * ux, ay + s * uy
    pts = []
    for k in range(n + 1):
        t = k / n
        pts.append(((1 - t) ** 2 * ax + 2 * (1 - t) * t * cx + t * t * bx,
                    (1 - t) ** 2 * ay + 2 * (1 - t) * t * cy + t * t * by))
    return pts


def offset_line(pts, off):
    out = []
    for i, (x, y) in enumerate(pts):
        x0, y0 = pts[max(0, i - 1)]
        x1, y1 = pts[min(len(pts) - 1, i + 1)]
        dx, dy = x1 - x0, y1 - y0
        ln = math.hypot(dx, dy) or 1
        out.append((x - dy / ln * off, y + dx / ln * off))
    return out


# Distinct colours, ordered so consecutive ones contrast.
COLOURS = [colorsys.hsv_to_rgb((k * 0.381966) % 1, (0.9, 0.55)[k // 13 % 2], (1.0, 0.85)[k // 26 % 2])
           for k in range(52)]


def block_palette(rails):
    """Every block in the scene gets its own colour and a number (blocks in
    order of first appearance, top-left first)."""
    order = []
    for r in sorted(rails, key=lambda r: (min(r["a"]["y"], r["z"]["y"]), min(r["a"]["x"], r["z"]["x"]))):
        if r["b"] not in order:
            order.append(r["b"])
    return {b: (COLOURS[k % len(COLOURS)], k + 1) for k, b in enumerate(order)}


def junction_blocks(rails, shapes):
    """Blocks holding a fork, merge or crossing: a train must never stop in one."""
    # Fork or merge: two rails of one block leave the same joint the same way.
    ends = {}
    result = set()
    for r in rails:
        for e in (r["a"], r["z"]):
            key = (round(e["x"], 2), round(e["y"], 2), e["l"], e["d"], r["b"])
            if key in ends:
                result.add(r["b"])
            ends[key] = True
    for i, ri in enumerate(rails):
        for j in range(i + 1, len(rails)):
            rj = rails[j]
            if ri["a"]["l"] != rj["a"]["l"]:
                continue
            ki = {(round(e["x"], 2), round(e["y"], 2)) for e in (ri["a"], ri["z"])}
            kj = {(round(e["x"], 2), round(e["y"], 2)) for e in (rj["a"], rj["z"])}
            if ki & kj:
                continue
            if any(math.dist(p, q) < 0.35 for p in shapes[i] for q in shapes[j]):
                result.add(ri["b"])
    return result


def path(c, pts, to_px):
    c.move_to(*to_px(*pts[0]))
    for p in pts[1:]:
        c.line_to(*to_px(*p))


def render(scene_path):
    scene = json.load(open(scene_path))
    # Crop to the track (plus a margin), inside the dumped area.
    xs = [e[k] for r in scene["rails"] for e in (r["a"], r["z"]) for k in ("x",)]
    ys = [e[k] for r in scene["rails"] for e in (r["a"], r["z"]) for k in ("y",)]
    ax0, ay0, ax1, ay1 = scene["area"]
    x0, y0 = max(ax0, min(xs) - 4), max(ay0, min(ys) - 4)
    x1, y1 = min(ax1, max(xs) + 4), min(ay1, max(ys) + 4)
    w, h = int((x1 - x0) * PX), int((y1 - y0) * PX)
    surf = cairo.ImageSurface(cairo.FORMAT_RGB24, w, h + LEGEND_H)
    c = cairo.Context(surf)

    def to_px(x, y):
        return (x - x0) * PX, (y - y0) * PX

    c.set_source_rgb(0.36, 0.30, 0.20)  # dirt
    c.paint()
    c.set_line_cap(cairo.LINE_CAP_ROUND)
    c.set_line_join(cairo.LINE_JOIN_ROUND)

    rails = scene["rails"]
    shapes = [rail_points(r) for r in rails]
    palette = block_palette(rails)
    junctions = junction_blocks(rails, shapes)
    for layer in (0, 1):
        idx = [i for i, r in enumerate(rails) if r["a"]["l"] == layer]
        if layer == 1:  # elevated: shadow first
            for i in idx:
                path(c, [(x + 0.8, y + 0.8) for x, y in shapes[i]], to_px)
                c.set_source_rgba(0, 0, 0, 0.35)
                c.set_line_width(2.2 * PX)
                c.stroke()
        for i in idx:  # ballast
            path(c, shapes[i], to_px)
            c.set_source_rgb(0.42, 0.40, 0.37) if layer == 0 else c.set_source_rgb(0.55, 0.55, 0.58)
            c.set_line_width(2.0 * PX)
            c.stroke()
        for i in idx:  # sleepers
            pts = shapes[i]
            length = sum(math.dist(pts[k], pts[k + 1]) for k in range(len(pts) - 1))
            n = max(1, int(length / 0.55))
            for k in range(n):
                t = (k + 0.5) / n * (len(pts) - 1)
                j = min(int(t), len(pts) - 2)
                f = t - j
                (ax, ay), (bx, by) = pts[j], pts[j + 1]
                px, py = ax + (bx - ax) * f, ay + (by - ay) * f
                dx, dy = bx - ax, by - ay
                ln = math.hypot(dx, dy) or 1
                nx, ny = -dy / ln * 0.75, dx / ln * 0.75
                c.move_to(*to_px(px - nx, py - ny))
                c.line_to(*to_px(px + nx, py + ny))
            c.set_source_rgb(0.33, 0.24, 0.15)
            c.set_line_width(0.22 * PX)
            c.stroke()
        for i in idx:  # block tint between the rails
            path(c, shapes[i], to_px)
            r, g, b = palette[rails[i]["b"]][0]
            c.set_source_rgba(r, g, b, 0.7)
            c.set_line_width(0.55 * PX)
            c.stroke()
        for i in idx:  # steel
            for off in (-0.38, 0.38):
                path(c, offset_line(shapes[i], off), to_px)
                c.set_source_rgb(0.80, 0.80, 0.82)
                c.set_line_width(0.13 * PX)
                c.stroke()
        for i in idx:  # joints
            for e in (rails[i]["a"], rails[i]["z"]):
                c.arc(*to_px(e["x"], e["y"]), 0.12 * PX, 0, 2 * math.pi)
                c.set_source_rgb(0.15, 0.15, 0.15)
                c.fill()

    longest = {}
    for i, r in enumerate(rails):
        length = sum(math.dist(shapes[i][k], shapes[i][k + 1]) for k in range(len(shapes[i]) - 1))
        if length > longest.get(r["b"], (0, None))[0]:
            longest[r["b"]] = (length, i)
    c.set_font_size(13)
    for b, (_, i) in longest.items():
        mx, my = to_px(*shapes[i][len(shapes[i]) // 2])
        label = str(palette[b][1])
        ext = c.text_extents(label)
        c.rectangle(mx - ext.width / 2 - 3, my - ext.height / 2 - 3, ext.width + 6, ext.height + 6)
        c.set_source_rgb(*palette[b][0])
        c.fill_preserve()
        c.set_source_rgb(0, 0, 0)
        c.set_line_width(1)
        c.stroke()
        c.move_to(mx - ext.width / 2 - ext.x_bearing, my - ext.height / 2 - ext.y_bearing)
        c.show_text(label)

    for st in scene["stops"]:
        px, py = to_px(st["x"], st["y"])
        c.rectangle(px - 0.7 * PX, py - 0.7 * PX, 1.4 * PX, 1.4 * PX)
        c.set_source_rgb(0.85, 0.2, 0.2)
        c.fill_preserve()
        c.set_source_rgb(1, 1, 1)
        c.set_line_width(2)
        c.stroke()
        c.set_font_size(11)
        c.move_to(px + 0.9 * PX, py + 4)
        c.show_text(st["n"][-16:])

    counts = {"new": 0, "kept": 0, "edge": 0, "detached": 0}
    for sg in scene["signals"]:
        px, py = to_px(sg["x"], sg["y"])
        tx, ty = unit(sg["d"])
        tx, ty = -tx, -ty  # signals face oncoming trains
        # Arrow for the travel direction it controls.
        ax, ay = px + tx * 1.3 * PX, py + ty * 1.3 * PX
        c.move_to(px, py)
        c.line_to(ax, ay)
        c.set_source_rgb(1, 1, 1)
        c.set_line_width(2.5)
        c.stroke()
        for side in (1, -1):
            c.move_to(ax, ay)
            c.line_to(ax - tx * 0.45 * PX + side * ty * 0.3 * PX, ay - ty * 0.45 * PX - side * tx * 0.3 * PX)
        c.stroke()
        # Body and lamp.
        c.arc(px, py, 0.42 * PX, 0, 2 * math.pi)
        c.set_source_rgb(0.12, 0.12, 0.12)
        c.fill_preserve()
        status = sg["s"]
        counts[status] = counts.get(status, 0) + 1
        c.set_source_rgb(*{"new": (1, 1, 1), "kept": (1, 0.85, 0.1), "edge": (0.6, 0.6, 0.6)}[status])
        c.set_line_width(2.5)
        c.stroke()
        c.arc(px, py, 0.22 * PX, 0, 2 * math.pi)
        c.set_source_rgb(*((0.2, 0.9, 0.2) if sg["k"] == "rail" else (0.25, 0.55, 1.0)))
        c.fill()
        # A rail signal lets a train stop in the block ahead; into a junction
        # block that blocks other paths (stacker lane exits wait for the station).
        if sg["k"] == "rail" and sg.get("ab") in junctions and sg["r"] != "stacker_exit":
            counts["into_junction"] = counts.get("into_junction", 0) + 1
            c.arc(px, py, 0.95 * PX, 0, 2 * math.pi)
            c.set_source_rgb(1, 0.1, 0.1)
            c.set_line_width(4)
            c.stroke()
        if sg.get("u"):  # splits nothing: both sides in one block
            counts["useless"] = counts.get("useless", 0) + 1
            c.arc(px, py, 0.75 * PX, 0, 2 * math.pi)
            c.set_source_rgb(1, 0.3, 1)
            c.set_line_width(3)
            c.stroke()
        if sg["c"] == 0:
            counts["detached"] += 1
            c.set_source_rgb(1, 0, 0)
            c.set_line_width(3)
            for sx in (1, -1):
                c.move_to(px - 0.5 * PX, py - sx * 0.5 * PX)
                c.line_to(px + 0.5 * PX, py + sx * 0.5 * PX)
            c.stroke()

    # Legend.
    c.rectangle(0, h, w, LEGEND_H)
    c.set_source_rgb(0.1, 0.1, 0.1)
    c.fill()
    c.set_source_rgb(1, 1, 1)
    c.set_font_size(15)
    c.move_to(10, h + 22)
    c.show_text("%s   train %g tiles   blocks %d   signals: %d new, %d kept, %d edge, %d detached, %d split nothing, %d rail into junction" % (
        scene["name"], scene["train_length"], len(palette), counts["new"], counts["kept"], counts["edge"],
        counts["detached"], counts.get("useless", 0), counts.get("into_junction", 0)))
    c.set_font_size(12)
    c.move_to(10, h + 48)
    c.show_text("tint + number = engine rail block | green lamp = rail signal, blue = chain | arrow = travel it controls "
                "| ring: white new, yellow kept, grey edge | pink halo = splits nothing | red halo = rail signal into a junction block | red square = stop")
    out = os.path.splitext(scene_path)[0] + ".png"
    surf.write_to_png(out)
    return out


if __name__ == "__main__":
    for p in sys.argv[1:]:
        print(render(p))
