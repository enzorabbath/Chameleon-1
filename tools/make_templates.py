#!/usr/bin/env python3
"""Turn the ArcSoft PhotoImpression "Creative Contents" (.PSF files from the ArcSoft Camera Suite CD)
into simple pictures the LARGAN Chameleon app can use: Frames, Fantasy (face-in-the-hole) and
Greeting Cards.

    python3 make_templates.py "/path/to/ArcSoft Camera Suite/CONTENTS" OUTPUT_FOLDER

For each template it writes
    <id>_over.jpg + <id>_mask.png   the picture that goes on top of your photo, and its transparency
    <id>_under.jpg                  (cards only) the background that goes under your photo
    <id>_thumb.jpg                  a small preview for the gallery
and a manifest.json describing the canvas size and the photo slot.

PSF ("FSPA") layout, as found on the CD: a 48-byte header (magic, version 3, width, height, bpp,
x/y resolution, layer count, ...), then one 48-byte record per layer (top layer first:
x, y from the bottom, opacity %, offset of the layer's JPEG, offset of its 8-bit RLE BMP mask),
then the layer data, and finally a flattened JPEG preview.
"""
import io, json, os, struct, sys
from PIL import Image, ImageChops, ImageDraw

# ---------------------------------------------------------------- PSF reading

def _jpeg_at(d, s):
    j = s
    while True:
        e = d.find(b'\xff\xd9', j + 2)
        if e < 0:
            return None
        try:
            im = Image.open(io.BytesIO(d[s:e + 2]))
            im.load()
            return im.convert('RGB')
        except Exception:
            j = e


def _bmp8_at(d, off):
    """8-bit BMP (raw or RLE8) -> L image. The CD's BMP headers have a wrong file size, so decode by hand."""
    w, h = struct.unpack('<ii', d[off + 18:off + 26])
    comp = struct.unpack('<I', d[off + 30:off + 34])[0]
    data = off + struct.unpack('<I', d[off + 10:off + 14])[0]
    flip = h > 0
    h = abs(h)
    buf = bytearray(w * h)
    if comp == 0:
        stride = (w + 3) & ~3
        for y in range(h):
            buf[y * w:(y + 1) * w] = d[data + y * stride:data + y * stride + w]
    else:
        x = y = 0
        p = data
        while p < len(d) - 1:
            n, c = d[p], d[p + 1]
            p += 2
            if n:
                if y < h and x < w:
                    e = min(x + n, w)
                    buf[y * w + x:y * w + e] = bytes([c]) * (e - x)
                x += n
            elif c == 0:
                x = 0
                y += 1
            elif c == 1:
                break
            elif c == 2:
                x += d[p]
                y += d[p + 1]
                p += 2
            else:
                if y < h and x < w:
                    e = min(x + c, w)
                    buf[y * w + x:y * w + e] = d[p:p + (e - x)]
                x += c
                p += c + (c & 1)
    im = Image.frombytes('L', (w, h), bytes(buf))
    return im.transpose(Image.FLIP_TOP_BOTTOM) if flip else im


def read_psf(path):
    d = open(path, 'rb').read()
    if d[:4] != b'FSPA':
        raise ValueError('not a PSF file')
    W, H = struct.unpack('<II', d[8:16])
    n = struct.unpack('<I', d[28:32])[0]
    layers = []
    p = 48
    for _ in range(n):
        r = struct.unpack('<12i', d[p:p + 48])
        p += 48
        x, y, op, jo, mo = r[4], r[5], r[6], r[7], r[8]
        s = d.find(b'\xff\xd8\xff', jo)
        img = _jpeg_at(d, s) if s >= 0 else None
        if img is None:
            continue
        mask = None
        if mo:
            b = d.find(b'BM', mo)
            if 0 <= b <= mo + 64:
                mask = _bmp8_at(d, b)
        if mask is None:
            mask = Image.new('L', img.size, 255)
        if mask.size != img.size:
            mask = mask.resize(img.size)
        if op < 100:
            mask = mask.point(lambda v, k=op: v * k // 100)
        layers.append(dict(x=x, y=H - y - img.height, img=img, mask=mask))
    return (W, H), layers

# ---------------------------------------------------------------- conversion

def flatten(size, layers, base=None):
    """Composite layers (bottom first) -> (RGB, alpha)."""
    W, H = size
    rgb = base.copy() if base is not None else Image.new('RGB', (W, H), 'white')
    alpha = Image.new('L', (W, H), 0)
    for l in layers:
        rgb.paste(l['img'], (l['x'], l['y']), l['mask'])
        a = Image.new('L', (W, H), 0)
        a.paste(l['mask'], (l['x'], l['y']))
        alpha = ImageChops.lighter(alpha, a)
    return rgb, alpha


def save(img, path, quality=90):
    if path.endswith('.png'):
        img.save(path, optimize=True)
    else:
        img.save(path, quality=quality, optimize=True)


def thumb(img, path, size=200):
    t = img.copy()
    t.thumbnail((size, size), Image.LANCZOS)
    save(t, path, 85)


def convert(path, kind, out, tid):
    (W, H), layers = read_psf(path)
    entry = dict(id=tid, w=W, h=H)
    if kind == 'card':
        ph = [i for i, l in enumerate(layers) if l['mask'].getextrema() == (0, 0)]
        if not ph:
            return None
        k = ph[0]
        slot = layers[k]
        under, _ = flatten((W, H), list(reversed(layers[k + 1:])))
        # colours under the transparent parts come from the card itself, so JPEG edges don't go dark
        over, alpha = flatten((W, H), list(reversed(layers[:k])), base=under)
        sx, sy, sw, sh = slot['x'], slot['y'], slot['img'].width, slot['img'].height
        save(under, os.path.join(out, tid + '_under.jpg'))
        save(over, os.path.join(out, tid + '_over.jpg'))
        save(alpha, os.path.join(out, tid + '_mask.png'))
        prev = under.copy()
        ImageDraw.Draw(prev).rectangle([sx, sy, sx + sw - 1, sy + sh - 1], fill=(200, 200, 200))
        prev.paste(over, (0, 0), alpha)
        entry.update(under=True, slot=[sx, sy, sw, sh])
    else:
        l = layers[0]
        canvas_rgb, alpha = flatten((W, H), [l])
        canvas_rgb.paste(l['img'], (l['x'], l['y']))   # keep the layer's own colours in the hole
        hole = alpha.point(lambda v: 255 if v < 128 else 0)
        box = hole.getbbox()
        if not box:
            return None
        save(canvas_rgb, os.path.join(out, tid + '_over.jpg'), 92)
        save(alpha, os.path.join(out, tid + '_mask.png'))
        prev = Image.new('RGB', (W, H), (200, 200, 200))
        prev.paste(canvas_rgb, (0, 0), alpha)
        entry.update(under=False, slot=[box[0], box[1], box[2] - box[0], box[3] - box[1]])
    thumb(prev, os.path.join(out, tid + '_thumb.jpg'))
    return entry


NAMES = {
    # greeting cards
    'AWSOME': 'You Are Awesome', 'BABY': 'New Baby', 'CHRIST1': 'Happy Holiday', 'CHRIST2': 'Merry Christmas (Stockings)',
    'CHRIST3': 'Merry Christmas', 'COOLGUY': "You're Cool", 'EASTER2': 'Good Hunting (Easter)', 'EASTER3': 'Happy Easter',
    'FATHERS': "Happy Father's Day", 'FRIENDS1': 'Hanging Out With You', 'FRIENDS2': 'Glad You Are My Friend',
    'GETWELL1': 'Get Well Soup', 'GETWELL2': 'Get Well Soon', 'GETWELL3': 'Get Well Prescription', 'GRAD2': 'Yippee! (Graduation)',
    'HALLOW': 'Halloween Night', 'HANUKKAH': 'Happy Hanukkah', 'HAPPYB1': 'Happy Birthday Cupcakes', 'HAPPYB2': 'Over the Hill',
    'HAPPYB3': "It's Your Birthday!", 'IDEAS': 'Million Dollar Idea', 'KWANZAA': 'Celebrate Kwanzaa', 'LOVESICK': 'Love Sick',
    'MOTHERS': "Happy Mother's Day", 'ROMANCE': 'Love Is in the Air', 'ROMANCE2': 'Happy Valentines', 'ROMANCE3': 'I Love You',
    'ROMANCE4': 'Love Bugs', 'ROMANCE5': 'I Love You This Much', 'WORK': 'Show Me the Money',
    # frames
    'BIRTH02': 'New Baby', 'BIRTHDAY': 'Birthday', 'CKTAIL02': 'Cocktails', 'CLUB02': 'Night Club', 'EASTR01': 'Easter',
    'FIREWRKS': 'Fireworks', 'GRAD02': 'Graduation', 'HALLOWN': 'Halloween', 'MUSIC02': 'Music', 'PARTY02': 'Party',
    'PRES01': 'Presentation 1', 'PRES02': 'Northern Lights', 'PRES03': 'Gold', 'ROCK01': 'Marble', 'ROCK02': 'Pebbles',
    'ROCK03': 'Bark', 'STPATS02': "St. Patrick's Day", 'VACATN02': 'Vacation', 'VAL02': "Valentine's Day",
    'WED02': 'Wedding', 'XMAS01': 'Happy Holidays', 'XMAS02': 'Snowmen',
    # fantasy
    '100': 'Hundred Dollar Bill', 'AKING': 'African King', 'ASTRO1': 'Astronaut', 'BAGPIPER': 'Bagpiper', 'BALLET': 'Ballerina',
    'BEAUTY': 'Magazine Cover', 'BOBBY': 'London Bobby', 'BULLF2': 'Bullfighter', 'CAMEL': 'Camel Rider', 'CLAUS': 'Santa Claus',
    'FAIRLADY': 'Fair Lady', 'HOLLAND': 'Dutch Girl', 'KNIGHT': 'Knight', 'MAIDEN': 'Castle Maiden', 'PARIS': 'Paris',
    'PILOT2': 'Fighter Pilot', 'PRES': 'President', 'PRES2': 'President 2', 'PRES3': 'President 3', 'PRES4': 'President 4',
    'RADIATN': 'Radiation Suit', 'ROCKSTAR': 'Rock Star', 'WACKYOS': "Wacky-O's Box", 'WHISTLE': 'Whistle Stop',
    'WIZARD': 'Wizard', 'BBALL': 'Basketball', 'BOXER': 'Boxer', 'CHIP': 'Golfer', 'FOOTBAL3': 'Football',
    'GLIDING': 'Hang Gliding', 'GOALIE': 'Hockey Goalie', 'GYMNAST': 'Gymnast', 'JAVELIN': 'Javelin', 'MNTNGIRL': 'Mountain Girl',
    'PHYSICAL': "Let's Get Physical", 'PITCH': 'Baseball Pitcher', 'POWDER2': 'Powder Magazine', 'POWDER3': 'Powder Magazine 2',
    'SAFE': 'Safe!', 'SERVE': 'Tennis', 'SKIER': 'Skier', 'SLALOM2': 'Water Ski', 'SOCCER2': 'Soccer', 'SURFER': 'Surfer',
    'SURFGIRL': 'Surfer Girl', 'ELECT': 'Election Day', 'GOODFISH': 'Holy Hammerhead', 'HNDNBRG': 'Front Page',
    'IKE': 'The Generals', 'JOCKS': 'Old Team Photo', 'ROYAL01': 'Royal Couple (King)', 'ROYAL02': 'Royal Couple (Queen)',
    'SHARING': 'Jawbreaker', 'TITANIC': 'Life Ring', 'TITANIC2': 'Life Ring 2',
}

GROUPS = [
    ('frames', 'FRAMES'),
    ('cards', 'GREETING'),
    ('roleplay', 'FANTASY/ROLEPLAY'),
    ('sports', 'FANTASY/SPORTS'),
    ('timewarp', 'FANTASY/TIMEWARP'),
]


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(1)
    src, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)
    manifest = []
    for group, sub in GROUPS:
        folder = os.path.join(src, sub)
        if not os.path.isdir(folder):
            # case differences between CD copies (CONTENTS vs Creative_Contents)
            alt = [d for d in os.listdir(src) if d.upper() == sub.split('/')[0]]
            folder = os.path.join(src, *(alt[:1] + sub.split('/')[1:])) if alt else folder
        if not os.path.isdir(folder):
            print('missing', sub)
            continue
        for fn in sorted(os.listdir(folder)):
            if not fn.upper().endswith('.PSF'):
                continue
            base = os.path.splitext(fn)[0].upper()
            tid = group + '_' + base.lower()
            try:
                e = convert(os.path.join(folder, fn), 'card' if group == 'cards' else 'frame', out, tid)
            except Exception as ex:
                print('skip', fn, ex)
                continue
            if e:
                e['group'] = group
                e['name'] = NAMES.get(base, base.title())
                manifest.append(e)
                print('ok', group, fn)
    with open(os.path.join(out, 'manifest.json'), 'w') as f:
        json.dump(manifest, f, indent=1)
    print(len(manifest), 'templates')


if __name__ == '__main__':
    main()
