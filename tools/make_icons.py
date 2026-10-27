"""Draws the mod's icons with pycairo.

  graphics/icons/signal-planner.png     64x64  selection tool item
  graphics/icons/shortcut-x56.png       56x56  shortcut bar (white glyph)
  graphics/icons/shortcut-x24.png       24x24  shortcut bar, small
  thumbnail.png                         144x144 mod portal / in-game mod list

Usage: python3 -I tools/make_icons.py   (from the mod folder)
"""
import math
import os

import cairo

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Block colours, as the rail block visualisation draws them.
BLOCKS = [(0.95, 0.35, 0.30), (0.30, 0.80, 0.40), (0.95, 0.80, 0.25), (0.35, 0.60, 1.00)]
STEEL = (0.82, 0.84, 0.86)
SLEEPER = (0.38, 0.28, 0.20)
GREEN = (0.30, 1.00, 0.35)
BLUE = (0.30, 0.65, 1.00)


def track_paths():
    """The track on a 0..1 square, as (path builder, block colour): a
    straight line going up and a branch curving off to the right."""
    def trunk_low(c):
        c.move_to(0.40, 1.05); c.line_to(0.40, 0.66)

    def trunk_high(c):
        c.move_to(0.40, 0.66); c.line_to(0.40, -0.05)

    def branch(c):
        c.move_to(0.40, 0.66)
        c.curve_to(0.40, 0.40, 0.55, 0.27, 1.05, 0.25)
    return [(trunk_low, BLOCKS[0]), (trunk_high, BLOCKS[1]), (branch, BLOCKS[3])]


def draw_track(c, px):
    gauge, rail = 0.115, max(0.022, 1.3 / px)
    paths = track_paths()
    for build, _ in paths:  # sleepers under everything
        c.save()
        c.set_source_rgb(*SLEEPER)
        c.set_line_width(0.22)
        c.set_dash([0.04, 0.035])
        build(c); c.stroke()
        c.restore()
    for build, colour in paths:  # block colour between the rails
        c.set_source_rgba(*colour, 0.9)
        c.set_line_width(gauge - rail)
        build(c); c.stroke()
    for build, _ in paths:  # two steel rails: a wide stroke with its middle cut out
        c.push_group()
        c.set_source_rgb(*STEEL)
        c.set_line_width(gauge + rail)
        build(c); c.stroke()
        c.set_operator(cairo.OPERATOR_CLEAR)
        c.set_line_width(gauge - rail)
        build(c); c.stroke()
        c.pop_group_to_source()
        c.paint()


def draw_signal(c, x, y, lamp, size):
    """A signal head: dark rounded housing with one lit lamp and a short post."""
    w, h = size, size * 1.55
    c.set_source_rgb(0.10, 0.10, 0.11)
    c.rectangle(x - size * 0.09, y + h * 0.45, size * 0.18, size * 0.75)
    c.fill()
    r = w * 0.32
    c.new_sub_path()
    c.arc(x + w / 2 - r, y - h / 2 + r, r, -math.pi / 2, 0)
    c.arc(x + w / 2 - r, y + h / 2 - r, r, 0, math.pi / 2)
    c.arc(x - w / 2 + r, y + h / 2 - r, r, math.pi / 2, math.pi)
    c.arc(x - w / 2 + r, y - h / 2 + r, r, math.pi, 1.5 * math.pi)
    c.close_path()
    c.set_source_rgb(0.12, 0.12, 0.13)
    c.fill_preserve()
    c.set_source_rgb(0.85, 0.85, 0.85)
    c.set_line_width(size * 0.09)
    c.stroke()
    # Glow, then the lamp.
    g = cairo.RadialGradient(x, y - h * 0.15, 0, x, y - h * 0.15, size * 0.75)
    g.add_color_stop_rgba(0, *lamp, 0.9)
    g.add_color_stop_rgba(1, *lamp, 0)
    c.set_source(g)
    c.arc(x, y - h * 0.15, size * 0.75, 0, 2 * math.pi)
    c.fill()
    c.set_source_rgb(*lamp)
    c.arc(x, y - h * 0.15, size * 0.27, 0, 2 * math.pi)
    c.fill()
    c.set_source_rgb(0.25, 0.25, 0.27)
    c.arc(x, y + h * 0.2, size * 0.2, 0, 2 * math.pi)
    c.fill()


def item_icon(path, px, background=False):
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, px, px)
    c = cairo.Context(surf)
    c.scale(px, px)
    if background:
        r = 0.12
        c.new_sub_path()
        for cx, cy, a in ((1 - r, r, -0.5), (1 - r, 1 - r, 0), (r, 1 - r, 0.5), (r, r, 1)):
            c.arc(cx, cy, r, a * math.pi, (a + 0.5) * math.pi)
        c.close_path()
        bg = cairo.LinearGradient(0, 0, 0, 1)
        bg.add_color_stop_rgb(0, 0.27, 0.22, 0.17)
        bg.add_color_stop_rgb(1, 0.17, 0.13, 0.10)
        c.set_source(bg)
        c.fill()
    draw_track(c, px)
    # Chain signal before the fork, rail signal on the branch.
    draw_signal(c, 0.18, 0.74, BLUE, 0.18)
    draw_signal(c, 0.80, 0.50, GREEN, 0.18)
    surf.write_to_png(path)


def shortcut_icon(path, px):
    """White glyph: a signal head beside a forking track line."""
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, px, px)
    c = cairo.Context(surf)
    c.scale(px, px)
    c.set_source_rgb(1, 1, 1)
    lw = max(0.10, 2.2 / px)
    c.set_line_width(lw)
    c.set_line_cap(cairo.LINE_CAP_ROUND)
    c.move_to(0.62, 0.95); c.line_to(0.62, 0.55)
    c.curve_to(0.62, 0.30, 0.75, 0.15, 0.95, 0.12)
    c.stroke()
    c.move_to(0.62, 0.55); c.line_to(0.62, 0.05)
    c.stroke()
    # Signal head with two lamps.
    x, y, w, h = 0.06, 0.18, 0.32, 0.56
    r = 0.1
    c.new_sub_path()
    c.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    c.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    c.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    c.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    c.close_path()
    c.set_line_width(max(0.08, 1.8 / px))
    c.stroke()
    c.arc(x + w / 2, y + h * 0.3, w * 0.24, 0, 2 * math.pi)
    c.fill()
    c.arc(x + w / 2, y + h * 0.72, w * 0.16, 0, 2 * math.pi)
    c.set_line_width(max(0.05, 1.2 / px))
    c.stroke()
    c.move_to(x + w / 2, y + h); c.line_to(x + w / 2, 0.95)
    c.set_line_width(max(0.08, 1.8 / px))
    c.stroke()
    surf.write_to_png(path)


if __name__ == "__main__":
    icons = os.path.join(ROOT, "graphics", "icons")
    os.makedirs(icons, exist_ok=True)
    item_icon(os.path.join(icons, "signal-planner.png"), 64)
    shortcut_icon(os.path.join(icons, "shortcut-x56.png"), 56)
    shortcut_icon(os.path.join(icons, "shortcut-x24.png"), 24)
    item_icon(os.path.join(ROOT, "thumbnail.png"), 144, background=True)
