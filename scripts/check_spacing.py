#!/usr/bin/env python3
"""PL17: every spacing, radius and text size in the window comes from the theme's
scale (AtlasTheme.Space, .Radius, .TextSize, .Glyph in Atlas/Views/AtlasTheme.swift).

Refuses a bare number in `.padding(`, `spacing:`, `cornerRadius:` and
`.system(size:` under Atlas/Views, outside the theme itself and the map's drawing
files, whose sizes ARCHITECTURE.md's map-at-any-zoom rules set (WholeMap*.swift, MapAgentTokens.swift,
MapGroupLabels.swift, ArchitectureMapViews.swift's cards, AgentPresenceViews.swift's
tokens and dots, PulseClock.swift's pulses). Also left alone: a value that depends on the map's zoom
(`scale`), a computed choice (a comparison or `?:`, whose numbers aren't all
sizes), and a canvas path (`Path(roundedRect:…)`).

    check_spacing.py            check (verify.sh fast)
    check_spacing.py --rewrite  replace each bare number by its nearest step
                                (ties to the smaller one), printing what changed
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
VIEWS = ROOT / 'Atlas/Views'
EXEMPT = re.compile(r'^(AtlasTheme|WholeMap.*|MapAgentTokens|MapGroupLabels|ArchitectureMapViews|AgentPresenceViews|PulseClock)\.swift$')
# A computed choice or the map's zoom: its numbers aren't all sizes on the scale.
COMPUTED = re.compile(r'\?|<|>|==|!=|\bscale\b')

# The scale (AtlasTheme.swift); each kind maps a number to the theme's name for it.
SPACE = {0: 'zero', 1: 'hairline', 2: 'xxs', 4: 'xs', 6: 's', 8: 'm', 12: 'l', 16: 'xl', 24: 'xxl', 32: 'xxxl'}
RADIUS = {0: 'pane', 4: 'control', 8: 'card'}
TEXT = {10: 'footnote', 11: 'caption', 12: 'small', 13: 'body', 15: 'title', 20: 'largeTitle'}
GLYPH = {8: 'xs'}

NUMBER = r'-?\d+(?:\.\d+)?'
# A number not part of a name, and not the map's zoom (`N * scale`).
BARE = re.compile(r'(?<![\w.])(' + NUMBER + r')(?![\w.])(?!\s*\*\s*scale)')


def nearest(value, steps):
    """The nearest step by magnitude, ties to the smaller one; the sign is kept."""
    magnitude = abs(value)
    best = min(steps, key=lambda step: (abs(step - magnitude), step))
    return best, value < 0


def spans(source):
    """(kind, start, end) of each checked argument list or value."""
    # A view's padding; String's `padding(toLength:…)` isn't one.
    for match in re.finditer(r'\.padding\((?!toLength:)', source):
        depth, i = 1, match.end()
        while i < len(source) and depth:
            depth += {'(': 1, ')': -1}.get(source[i], 0)
            i += 1
        yield 'space', match.end(), i - 1
    for match in re.finditer(r'\bspacing:\s*', source):
        end = re.match(r'[^,)\n]*', source[match.end():]).end() + match.end()
        yield 'space', match.end(), end
    for match in re.finditer(r'\bcornerRadius:\s*', source):
        end = re.match(r'[^,)\n]*', source[match.end():]).end() + match.end()
        yield 'radius', match.end(), end
    for match in re.finditer(r'\.system\(size:\s*', source):
        end = re.match(r'[^,)\n]*', source[match.end():]).end() + match.end()
        # A symbol's glyph (an Image whose modifier chain this is) uses the glyph sizes.
        before = source[max(0, match.start() - 400):match.start()]
        image, text = before.rfind('Image(systemName'), max(before.rfind('Text('), before.rfind('Label('))
        yield ('glyph' if image > text else 'text'), match.end(), end


def name(kind, value):
    if kind == 'space':
        step, negative = nearest(value, SPACE)
        return ('-' if negative and step else '') + 'AtlasTheme.Space.' + SPACE[step]
    if kind == 'radius':
        step, _ = nearest(value, RADIUS)
        return 'AtlasTheme.Radius.' + RADIUS[step]
    if kind == 'glyph' and abs(value) < 10:
        step, _ = nearest(value, GLYPH)
        return 'AtlasTheme.Glyph.' + GLYPH[step]
    step, _ = nearest(value, TEXT)
    return 'AtlasTheme.TextSize.' + TEXT[step]


def process(path, rewrite):
    source = path.read_text()
    found = []
    edits = []
    for kind, start, end in spans(source):
        line_start = source.rfind('\n', 0, start) + 1
        if COMPUTED.search(source, start, end) or 'Path(roundedRect' in source[line_start:start]:
            continue
        for match in BARE.finditer(source, start, end):
            value = float(match.group(1))
            line = source.count('\n', 0, match.start()) + 1
            found.append((line, kind, match.group(1)))
            edits.append((match.start(1), match.end(1), name(kind, value)))
    if rewrite and edits:
        for start, end, text in sorted(set(edits), reverse=True):
            source = source[:start] + text + source[end:]
        path.write_text(source)
    return found


def main():
    rewrite = '--rewrite' in sys.argv[1:]
    problems = []
    for path in sorted(VIEWS.rglob('*.swift')):
        if EXEMPT.match(path.name):
            continue
        for line, kind, value in process(path, rewrite):
            problems.append(f'{path.relative_to(ROOT)}:{line}: {kind} {value}')
    if rewrite:
        print(f'check_spacing: replaced {len(problems)} numbers with the scale')
        return
    if problems:
        print('A bare number where the theme has a scale (AtlasTheme.Space, .Radius, .TextSize, .Glyph):')
        print('\n'.join(problems))
        sys.exit(1)
    print('check_spacing: every spacing, radius and text size under Atlas/Views uses the scale')


if __name__ == '__main__':
    main()
