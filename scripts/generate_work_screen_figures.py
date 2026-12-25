"""Generate the figures of docs_dev/work_screen_layers.md
(docs_dev/assets/images/work-screen/).

A figure's layout is written here. The places' names, their limits and the
names of the tools are read from the code: one that is renamed or removed
stops this script or changes its figure.

Run from the repository root:

    python3 scripts/generate_work_screen_figures.py

Needs what generate_ui_figures.py needs. Edit this file, not the SVGs.
"""
import os
import re

from generate_ui_figures import ROOT, Figure, label, read, tokens, translations

OUT = os.path.join(ROOT, 'docs_dev', 'assets', 'images', 'work-screen')
BOARD = read('lib', 'monadic', 'workbench', 'board.rb')


def constant(pattern):
    found = re.search(pattern, BOARD)
    if not found:
        raise SystemExit('board.rb no longer has %s' % pattern)
    return found.group(1)


PLACES = constant(r'PLACES = %w\[([a-z ]+)\]').split()
NOW_LIMIT = constant(r'NOW_LIMIT = (\d+)')
DRAWER_LIMIT = constant(r'DRAWER_LIMIT = (\d+)')


def tool(name):
    if 'name: "%s"' % name not in read('lib', 'monadic', 'shared_tools', 'registry.rb'):
        raise SystemExit('registry.rb no longer has the tool %s' % name)
    return name


def method(name):
    if 'def %s' % name not in BOARD:
        raise SystemExit('board.rb no longer has %s' % name)
    return name


class Sketch(Figure):
    def __init__(self, color, title):
        super().__init__(color, title)
        self.line = color('pal-grey-strong')
        self.extra_defs = ('<marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto">'
                           '<path d="M0 0 L10 5 L0 10 z" fill="%s"/></marker>' % self.line)

    def box(self, x, y, width, height, name, lines=(), tint='pal-accent-strong'):
        self.add('<rect x="%d" y="%d" width="%d" height="%d" rx="6" fill="#ffffff" stroke="%s" stroke-width="1.5"/>'
                 % (x, y, width, height, self.color(tint)))
        self.text(x + 14, y + 25, name, 15, None, '700')
        for i, text in enumerate(lines):
            self.text(x + 14, y + 48 + i * 20, text, 13, self.color('pal-grey-text'))
        self.grow(x + width, y + height)

    def arrow(self, points, dashed=False):
        self.add('<path d="M%s" fill="none" stroke="%s" stroke-width="1.5"%s marker-end="url(#arrow)"/>'
                 % (' L'.join('%d %d' % point for point in points), self.line, ' stroke-dasharray="5 4"' if dashed else ''))

    def note(self, x, y, text, anchor='middle'):
        self.text(x, y, text, 13, None, None, anchor)


def layers(table, color, title):
    """The three places, how files move down them, and the two ways back."""
    now, latest, away = PLACES
    word = lambda key: label(table, key)  # noqa: E731
    figure = Sketch(color, title)
    for x, name, lines in (
            (20, '%s: Now' % now, ['What this turn placed', 'At most %s items' % NOW_LIMIT, 'The AI is told each item', 'The user sees it in Files']),
            (350, '%s: Latest' % latest, ['What the last turn that', 'placed files put there', 'The AI is told each item', 'The user sees it in Files']),
            (680, '%s: put away' % away, ['Everything older', 'The AI is told id, name, kind', 'The user sees it in the', 'view of a turn that had it'])):
        figure.box(x, 20, 220, 136, name, lines, 'pal-grey-mid' if name.startswith(away) else 'pal-accent-strong')
    for x in (240, 570):
        figure.arrow([(x + 2, 70), (x + 108, 70)])
        figure.note(x + 55, 60, 'a turn ends')
    figure.arrow([(790, 158), (790, 210), (130, 210), (130, 160)], dashed=True)
    figure.note(460, 202, 'The user: "%s"' % word('ui.workbench.turnBring'))
    figure.note(460, 230, 'The AI: %s(item: id)' % tool('show_on_workbench'))
    figure.grow(900, 236)
    return figure


def turn(_table, color, title):
    """When a turn's record is kept, the files move and the AI is told."""
    figure = Sketch(color, title)
    figure.box(20, 30, 250, 156, 'The user prepares', ['Places files, draws, marks', 'Now is the user\'s'], 'pal-green-strong')
    figure.box(400, 30, 250, 156, 'The AI replies', ['Places files, draws, looks', 'Now is the AI\'s', 'The user can look, but not', 'change the desk'])
    figure.box(780, 30, 250, 156, 'The user prepares', ['The next turn'], 'pal-green-strong')
    for x, head, name, lines in (
            (335, 'message accepted', method('begin_reply'), ['1. The user\'s turn is recorded', '2. The files move down', '3. The AI is told the desk']),
            (715, 'reply ends', method('end_reply'), ['1. The reply\'s turn is recorded', '2. The files move down'])):
        figure.arrow([(x - 63, 100), (x + 63, 100)])
        figure.note(x, 90, head)
        figure.arrow([(x, 104), (x, 226)], dashed=True)
        figure.box(x - 125, 230, 250, 116 if len(lines) == 3 else 96, name, lines, 'pal-amber-mid')
    return figure


def kept(table, color, title):
    """What a turn leaves of the open whiteboard and the open browser."""
    word = lambda key: label(table, key)  # noqa: E731
    figure = Sketch(color, title)
    for y, name, lines, left, back in (
            (20, 'The open whiteboard', ['Stays in Now'], ['A state: a copy of the board', 'and an image of it'], 'turnRestore'),
            (180, 'The open browser', ['Stays in Now'], ['A page: its title, address', 'and a picture'], 'turnPage')):
        figure.box(20, y, 210, 80, name, lines)
        figure.arrow([(232, y + 30), (418, y + 30)])
        figure.note(325, y + 20, 'a turn that changed it' if back == 'turnRestore' else 'a turn that used it')
        figure.box(420, y, 230, 100, 'Put away', left, 'pal-grey-mid')
        figure.arrow([(535, y + 102), (535, y + 130), (125, y + 130), (125, y + 84)], dashed=True)
        figure.note(330, y + 122, 'The user: "%s"' % word('ui.workbench.%s' % back))
        figure.arrow([(652, y + 50), (788, y + 50)])
        figure.note(720, y + 40, 'over %s' % DRAWER_LIMIT)
        figure.box(790, y, 250, 100, 'Retired', ['Only shown in the views of', 'the turns that name it'], 'pal-grey-mid')
    figure.arrow([(915, 282), (915, 338)])
    figure.note(927, 316, 'no turn names it', 'start')
    figure.box(790, 340, 250, 80, 'The chat\'s trash folder', ['Its files are moved there'], 'pal-grey-mid')
    return figure


FIGURES = {
    'layers': (layers, 'The places of files on the work screen'),
    'turn': (turn, 'What happens to the work screen as a turn ends'),
    'kept': (kept, 'What turns leave of the whiteboard and the browser'),
}


def main():
    table, color = translations(['en'])['en'], tokens()
    os.makedirs(OUT, exist_ok=True)
    for name, (draw, title) in FIGURES.items():
        path = os.path.join(OUT, '%s.svg' % name)
        with open(path, 'w', encoding='utf-8') as f:
            f.write(draw(table, color, title).svg())
        print(os.path.relpath(path, ROOT))


if __name__ == '__main__':
    main()
