#!/usr/bin/env python3
# Generates the logo files in this directory.  Needs fontTools, the
# Lato fonts, and rsvg-convert.  Text is drawn as outlines, so the
# result looks the same without the fonts.
import os, subprocess
from fontTools.ttLib import TTFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen

OUT = os.path.dirname(os.path.abspath(__file__))
D = '/usr/share/fonts/truetype/lato/'
BOLD, LIGHT, REG = (TTFont(D + f'Lato-{w}.ttf') for w in ('Bold', 'Light', 'Regular'))
NAVY, AMBER, GREY = '#14213d', '#f59e0b', '#566176'
DARK = {NAVY: '#e5e7eb', AMBER: '#fbbf24', GREY: '#94a3b8'}
TILE = '#0f172a'
NAME, TAG = 'uftpd', 'No nonsense FTP/TFTP server'

def text(font, s, x, y, size, fill):
    """Outline s with its baseline at (x, y); returns (svg, advance)."""
    gs, cmap, k = font.getGlyphSet(), font.getBestCmap(), size / font['head'].unitsPerEm
    d, adv = '', 0
    for ch in s:
        g = gs[cmap[ord(ch)]]
        pen = SVGPathPen(gs, ntos=lambda v: f'{v:.2f}'.rstrip('0').rstrip('.'))
        g.draw(TransformPen(pen, (k, 0, 0, -k, x + adv, y)))
        d += pen.getCommands()
        adv += g.width * k
    return f'<path fill="{fill}" d="{d}"/>', adv

def mark():
    """A file, 128x128, and the micro sign on its way out of it."""
    s = (f'<path d="M26 92a8 8 0 0 1-8-8V20a8 8 0 0 1 8-8H72L98 38V84a8 8 0 0 1-8 8H74" '
         f'fill="none" stroke="{NAVY}" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>')
    s += f'<path d="M72 12V30a8 8 0 0 0 8 8H98" fill="none" stroke="{NAVY}" stroke-width="8" stroke-linejoin="round"/>'
    s += (f'<path d="M40 52V68a13 13 0 0 0 26 0V52M40 68V104" fill="none" stroke="{AMBER}" '
          f'stroke-width="10" stroke-linecap="round" stroke-linejoin="round"/>')
    s += f'<path d="M28 103L40 119L52 103Z" fill="{AMBER}" stroke="{AMBER}" stroke-width="4" stroke-linejoin="round"/>'
    return s

def wordmark(x, y, size, tsize=0):
    a, w1 = text(BOLD, 'u', x, y, size, AMBER)
    b, w2 = text(BOLD, 'ftp', x + w1, y, size, NAVY)
    c, w3 = text(LIGHT, 'd', x + w1 + w2, y, size, NAVY)
    t = text(REG, TAG, x + size * 0.03, y + tsize * 2.1, tsize, GREY)[0] if tsize else ''
    return a + b + c + t

def dark(s):
    for k, v in DARK.items():
        s = s.replace(k, v)
    return s

# Follow the light or dark setting of whoever is looking
AUTO = '<style>@media (prefers-color-scheme:dark){' + ''.join(
    f'[fill="{k}"]{{fill:{v}}}[stroke="{k}"]{{stroke:{v}}}' for k, v in DARK.items()) + '}</style>'

def svg(w, h, body, title=NAME, auto=True):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" role="img" aria-label="{title}">\n'
            f'<title>{title}</title>\n{AUTO if auto else ""}{body}\n</svg>\n')

LONG = f'{NAME} | {TAG}'
tile = f'<rect width="128" height="128" rx="28" fill="{TILE}"/><g transform="translate(14 9) scale(.86)">{dark(mark())}</g>'
# Social card: half of the mark, large and faint, behind the right edge
WATER, SOFT = '#1b2740', '#cbd5e1'
faint = mark().replace(NAVY, WATER).replace(AMBER, WATER)
card = f'<rect width="1280" height="640" fill="{TILE}"/>'
card += f'<g transform="translate(800 -70) scale(6.2)" opacity=".5">{faint}</g>'
card += f'<g transform="translate(84 96) scale(2.4)">{dark(mark())}</g>'
card += dark(wordmark(380, 292, 180))
card += text(REG, TAG, 124, 478, 50, SOFT)[0]
card += dark(text(REG, 'Basically, it just works.', 125, 548, 30, GREY)[0])
files = {
    'mark.svg': svg(128, 128, f'<g transform="translate(6 -2)">{mark()}</g>'),
    'icon.svg': svg(128, 128, tile, auto=False),
    'logo.svg': svg(330, 128, f'<g transform="translate(6 -2)">{mark()}</g>' + wordmark(122, 86, 78)),
    'logo-tagline.svg': svg(330, 128, f'<g transform="translate(6 -2)">{mark()}</g>' + wordmark(122, 72, 78, 14.2), LONG),
    'social-preview.svg': svg(1280, 640, card, LONG, auto=False),
}
for n, s in files.items():
    open(f'{OUT}/{n}', 'w').write(s)

subprocess.run(['rsvg-convert', '-w', '1280', '-h', '640', f'{OUT}/social-preview.svg',
                '-o', f'{OUT}/social-preview.png'], check=True)
