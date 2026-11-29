"""Generate the menu bar (tray) icons of the desktop app (icons/<State>*.png).

Every state is the app's speech bubble: filled while the app is running
(with three lines when it is ready, three dots while it works), outlined while
it is not (empty when stopped, with a mark of what it is doing otherwise).
macOS uses the template images (<State>Template.png, @2x: black on transparent;
the system colors them for the menu bar); Windows and Linux use <State>.png
(@2x: the glyph in white on a dark rounded square).

Run from the repository root:

    python3 scripts/generate_tray_icons.py

Needs python3 with Pillow. Edit this file, not the PNGs.
"""
import math
import os

from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICONS = os.path.join(ROOT, 'icons')

GRID = 22          # the drawing is laid out on a 22-unit square
SCALE = 32         # supersampling before the final size
INK = 255
CLEAR = 0

# What each state shows: whether the bubble is filled, and the mark in it.
STATES = {
    'Running': (True, 'lines'),
    'Communicating': (True, 'dots'),
    'Stopped': (False, None),
    'Starting': (False, 'dots'),
    'Restarting': (False, 'dots'),
    'Stopping': (False, 'dots'),
    'Quitting': (False, 'dots'),
    'Building': (False, 'gear'),
    'Build': (False, 'gear'),
    'Importing': (False, 'down'),
    'Exporting': (False, 'up'),
    'Uninstalling': (False, 'cross'),
    'Uninstalled': (False, 'dashed'),
    'Port in use': (False, 'bang'),
}


def u(value):
    return value * SCALE


def bubble(draw, filled):
    draw.rounded_rectangle([u(1), u(1.8), u(21), u(16.4)], radius=u(3.6), fill=INK)
    draw.polygon([(u(4), u(14.8)), (u(4), u(20.8)), (u(9.6), u(15.8))], fill=INK)
    if not filled:
        draw.rounded_rectangle([u(2.9), u(3.7), u(19.1), u(14.5)], radius=u(1.9), fill=CLEAR)


def mark(draw, kind, color):
    if kind == 'lines':
        for y, right in [(6.4, 16.8), (9.1, 16.8), (11.8, 12.8)]:
            draw.rounded_rectangle([u(5.2), u(y - 0.8), u(right), u(y + 0.8)], radius=u(0.8), fill=color)
    elif kind == 'dots':
        for x in (6.8, 11, 15.2):
            draw.ellipse([u(x - 1.45), u(9.1 - 1.45), u(x + 1.45), u(9.1 + 1.45)], fill=color)
    elif kind == 'bang':
        draw.rounded_rectangle([u(10.15), u(5.2), u(11.85), u(10.6)], radius=u(0.8), fill=color)
        draw.ellipse([u(10), u(11.5), u(12), u(13.5)], fill=color)
    elif kind in ('down', 'up'):
        draw.rounded_rectangle([u(10.2), u(5.2), u(11.8), u(13.1)], radius=u(0.6), fill=color)
        if kind == 'up':
            draw.polygon([(u(7.2), u(8.6)), (u(14.8), u(8.6)), (u(11), u(4.8))], fill=color)
        else:
            draw.polygon([(u(7.2), u(9.6)), (u(14.8), u(9.6)), (u(11), u(13.6))], fill=color)
    elif kind == 'cross':
        for a, b in [((7.6, 5.7), (14.4, 12.5)), ((14.4, 5.7), (7.6, 12.5))]:
            draw.line([(u(a[0]), u(a[1])), (u(b[0]), u(b[1]))], fill=color, width=int(u(1.8)))
    elif kind == 'gear':
        cx, cy = 11, 9.1
        for k in range(6):
            angle = k * math.pi / 3 + math.pi / 6
            x, y = cx + 3.6 * math.cos(angle), cy + 3.6 * math.sin(angle)
            draw.ellipse([u(x - 1.25), u(y - 1.25), u(x + 1.25), u(y + 1.25)], fill=color)
        draw.ellipse([u(cx - 3.3), u(cy - 3.3), u(cx + 3.3), u(cy + 3.3)], fill=color)
        draw.ellipse([u(cx - 1.3), u(cy - 1.3), u(cx + 1.3), u(cy + 1.3)], fill=CLEAR if color == INK else INK)
    elif kind == 'dashed':
        for x in (6, 10.3, 14.6):
            draw.rectangle([u(x), u(1.2), u(x + 1.5), u(4.2)], fill=CLEAR)
            draw.rectangle([u(x), u(14), u(x + 1.5), u(17)], fill=CLEAR)


def glyph(state):
    """The state's shape as an alpha mask, on the 22-unit grid at SCALE."""
    filled, kind = STATES[state]
    image = Image.new('L', (u(GRID), u(GRID)), CLEAR)
    draw = ImageDraw.Draw(image)
    bubble(draw, filled)
    if kind:
        mark(draw, kind, CLEAR if filled else INK)
    return image


def template(mask, size):
    """Black on transparent, for macOS."""
    alpha = mask.resize((size, size), Image.LANCZOS)
    image = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    image.putalpha(alpha)
    return image


def colored(mask, size):
    """The glyph in white on a dark rounded square, for Windows and Linux."""
    big = u(GRID)
    base = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    ImageDraw.Draw(base).rounded_rectangle([0, 0, big - 1, big - 1], radius=u(5), fill=(0, 0, 0, 238))
    inset = int(big * 0.14)
    inner = mask.resize((big - 2 * inset, big - 2 * inset), Image.LANCZOS)
    white = Image.new('RGBA', inner.size, (255, 255, 255, 255))
    base.paste(white, (inset, inset), inner)
    return base.resize((size, size), Image.LANCZOS)


def main():
    for state in STATES:
        mask = glyph(state)
        template(mask, 16).save(os.path.join(ICONS, f'{state}Template.png'))
        template(mask, 32).save(os.path.join(ICONS, f'{state}Template@2x.png'))
        colored(mask, 24).save(os.path.join(ICONS, f'{state}.png'))
        colored(mask, 48).save(os.path.join(ICONS, f'{state}@2x.png'))
        print(state)


if __name__ == '__main__':
    main()
