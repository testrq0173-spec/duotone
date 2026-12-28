"""Draws the app's icon: a D in two tones, its stem a note with the head at its foot.
Writes the Android resources and assets/icon.png. Needs Pillow."""
from PIL import Image, ImageDraw
import math, os

RES = 'android/app/src/main/res/'
TOP, END = (0x1B, 0x14, 0x46), (0x0B, 0x0A, 0x1E)
NOTE, BOWL = (0xFF, 0x6B, 0x5E), (0x3D, 0xE0, 0xD0)

# On a 108 unit square, all within the middle 66 that every launcher shows.
WIDTH = 9.6
STEM = [(47.5, 32.5), (47.5, 69.0)]
HEAD = (41.0, 71.5, 11.4, 8.4, -20)  # Its middle, radii and tilt.
CURVES = [  # From the stem's top, round the D, to short of the head.
    ((47.5, 32.5), (62, 32.5), (74, 40), (74, 53.5)),
    ((74, 53.5), (74, 65), (67, 71.5), (60, 73)),
]


def line():
    out = []
    for a, b, c, d in CURVES:
        for i in range(32):
            t = i / 32
            u = 1 - t
            out.append(tuple(u**3 * a[k] + 3 * u * u * t * b[k] + 3 * u * t * t * c[k] + t**3 * d[k] for k in (0, 1)))
    return out + [CURVES[-1][-1]]


def head():
    x, y, rx, ry, tilt = HEAD
    a = math.radians(tilt)
    return [(x + rx * math.cos(t) * math.cos(a) - ry * math.sin(t) * math.sin(a),
             y + rx * math.cos(t) * math.sin(a) + ry * math.sin(t) * math.cos(a))
            for t in [i * math.pi / 40 for i in range(80)]]


def sky(n):
    im = Image.new('RGB', (n, n))
    px = im.load()
    for y in range(n):
        for x in range(n):
            t = (x * 0.35 + y * 0.65) / n
            px[x, y] = tuple(round(TOP[i] + (END[i] - TOP[i]) * t) for i in range(3))
    return im


def picture(n, crop=18, round_=False):
    """[crop] units are cut off each side, as a launcher does."""
    big = n * 4
    im = sky(min(big, 512)).resize((big, big), Image.BICUBIC)
    k = big / (108 - 2 * crop)
    d = ImageDraw.Draw(im)
    r = WIDTH * k / 2
    for path, tone in ((line(), BOWL), (STEM, NOTE)):
        at = [((x - crop) * k, (y - crop) * k) for x, y in path]
        d.line(at, fill=tone, width=round(2 * r))
        for x, y in at:
            d.ellipse((x - r, y - r, x + r, y + r), fill=tone)
    d.polygon([((x - crop) * k, (y - crop) * k) for x, y in head()], fill=NOTE)
    mask = Image.new('L', (big, big), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, big - 1, big - 1), big * (0.5 if round_ else 0.22), fill=255)
    im.putalpha(mask)
    return im.resize((n, n), Image.LANCZOS)


def data(points):
    return 'M' + 'L'.join(f'{x:.2f},{y:.2f}' for x, y in points)


def write(p, text):
    os.makedirs(os.path.dirname(RES + p), exist_ok=True)
    open(RES + p, 'w', encoding='utf-8', newline='\n').write('<?xml version="1.0" encoding="utf-8"?>\n' + text)


def vector(size, view, body):
    return (f'<vector xmlns:android="http://schemas.android.com/apk/res/android" xmlns:aapt="http://schemas.android.com/aapt"\n'
            f'    android:width="{size}dp" android:height="{size}dp"\n'
            f'    android:viewportWidth="{view}" android:viewportHeight="{view}">\n{body}</vector>\n')


def color(c):
    return '#FF%02X%02X%02X' % c


if __name__ == '__main__':
    def stroke(path, tone):
        return (f'    <path android:strokeColor="{tone}" android:strokeWidth="{WIDTH}" android:strokeLineCap="round"\n'
                f'        android:strokeLineJoin="round" android:pathData="{data(path)}"/>\n')

    def drawing(bowl, note):
        return (stroke(line(), bowl) + stroke(STEM, note)
                + f'    <path android:fillColor="{note}" android:pathData="{data(head())}Z"/>\n')

    white = '#FFFFFFFF'
    write('drawable/ic_launcher_foreground.xml', vector(108, 108, drawing(color(BOWL), color(NOTE))))
    write('drawable/ic_launcher_background.xml', vector(108, 108,
        '    <path android:pathData="M0,0h108v108h-108z">\n        <aapt:attr name="android:fillColor">\n'
        '            <gradient android:type="linear" android:startX="8" android:startY="0" android:endX="70" android:endY="115">\n'
        f'                <item android:offset="0" android:color="{color(TOP)}"/>\n'
        f'                <item android:offset="1" android:color="{color(END)}"/>\n'
        '            </gradient>\n        </aapt:attr>\n    </path>\n'))
    # In the status bar, larger, without the room a launcher needs around it.
    write('drawable/ic_note.xml', vector(24, 56,
        '    <group android:translateX="-26" android:translateY="-26">\n' + drawing(white, white) + '    </group>\n'))
    write('mipmap-anydpi-v26/ic_launcher.xml',
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@drawable/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@drawable/ic_launcher_foreground"/>\n'
        '    <monochrome android:drawable="@drawable/ic_launcher_foreground"/>\n</adaptive-icon>\n')
    # Named only in Dart, so it would be taken for unused.
    write('raw/keep.xml', '<resources xmlns:tools="http://schemas.android.com/tools" tools:keep="@drawable/ic_note"/>\n')
    for name, n in {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}.items():
        picture(n).save(f'{RES}mipmap-{name}/ic_launcher.png')
    picture(192, round_=True).save('assets/icon.png')
