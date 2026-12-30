"""Keyboard / mouse button icons for Dark Souls' PS3 button atlases, and the Xbox pad's (--xbox, or with the
default folders both; textures\\xbox). Ported from the Demon's Souls port's tool of the same name (its NOTES
fixes 91, 103, 163): the drawing is the same, the atlases and their cells are Dark Souls' own.

The runtime draws a file from textures\\kbm instead of a texture while the keyboard / mouse is what was used
last, textures\\xbox while an Xbox pad (any XInput pad) is, and the PS3 art again once a PS3-style pad is
(deps/ps3recomp libs/video/rsx_tex_pack.c, rsx_live_draw.c). This makes those files from YOUR copy of the game,
read out of USRDIR\\dvdbnd.bdt / .bhd5: the two atlases that hold the button glyphs (DSFont24_1000, the font page
with the in-text icons, and Menu11, the menu tab hints L1< >R1 L2< >R2), each PS3 button cell redrawn as the key
/ mouse button it is on (PAD_KEYMAP=souls, your bindings) or as the Xbox button it is. Letters are the game's own
serif font (dsfont24); key plates, mice and arrows are drawn here in the colours of the game's own button art.
Nothing from the game is in this script.

The keys are your bindings: the launcher's Controls window keeps them in launcher.ini [controls] (the defaults
are the souls layout), and each cell shows the key its button is bound to. keys.txt in the output folder records
the bindings drawn; --if-stale only draws again when they or the art (VERSION) changed -- the launcher runs that
before Play. By hand:
    .venv\\Scripts\\python.exe tools\\kbm_icons.py [<game>\\PS3_GAME\\USRDIR] [<out folder>] [--preview] [--if-stale]
defaults game\\PS3_GAME\\USRDIR and textures\\kbm next to this repo. Needs Pillow (pip install Pillow).
--preview also writes <out>\\preview.png: each atlas's original cells above the new ones, 4x.
"""
import hashlib, os, struct, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import souls_formats as sf
from PIL import Image, ImageDraw, ImageFilter

VERSION = 2                                # bump when the art changes: the launcher then makes the files again
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
U = os.path.join(ROOT, 'game', 'PS3_GAME', 'USRDIR')
SS = 8                                     # supersampling for drawn shapes
CREAM = (232, 222, 196)                    # the game's button lettering (Menu00 L1 / Menu08 L)
GOLD = (236, 176, 64)                      # the game's d-pad arrows
PLATE_TOP, PLATE_BOT = (58, 58, 62), (14, 14, 16)

# ---- the key bindings (cellPad.c s_kb: the same action names and defaults; key names as pad_vk_from_name)
DEFAULT_KEYS = {'attack': ['LMB'], 'strong_attack': ['SHIFT'], 'block': ['RMB'], 'parry': ['CTRL'],
                'roll': ['SPACE'], 'interact': ['E'], 'two_hand': ['F'], 'use_item': ['R'],
                'lock_on': ['TAB', 'MMB'], 'l3': ['C'], 'dpad_up': ['UP'], 'dpad_down': ['DOWN'],
                'dpad_left': ['LEFT'], 'dpad_right': ['RIGHT'], 'start': ['ENTER'], 'select': ['BACK']}
KEY_TEXT = {'CTRL': 'Ctrl', 'RCTRL': 'Ctrl', 'ALT': 'Alt', 'RALT': 'Alt', 'TAB': 'Tab', 'CAPS': 'Caps',
            'INS': 'Ins', 'DEL': 'Del', 'HOME': 'Home', 'END': 'End', 'PGUP': 'PgUp', 'PGDN': 'PgDn',
            'MB4': 'M4', 'MB5': 'M5', 'MINUS': '-', 'EQUALS': '=', 'LBRACKET': '[', 'RBRACKET': ']',
            'BACKSLASH': '\\', 'SEMICOLON': ';', 'QUOTE': "'", 'COMMA': ',', 'PERIOD': '.', 'SLASH': '/',
            'GRAVE': '`', 'ENTER': 'Enter', 'BACK': 'Backspace', 'SPACE': 'Space', 'SHIFT': 'Shift',
            'RSHIFT': 'Shift', 'LMB': 'LMB', 'RMB': 'RMB', 'MMB': 'MMB'}
KEYS = dict(DEFAULT_KEYS)


def read_bindings(ini=None):
    """launcher.ini [controls]: action = KEY or KEY+KEY ('' = unbound); a missing action keeps its default."""
    import configparser
    keys = {a: list(v) for a, v in DEFAULT_KEYS.items()}
    ini = ini or os.path.join(ROOT, 'launcher.ini')
    cp = configparser.ConfigParser(interpolation=None)
    try:
        cp.read(ini, encoding='utf-16') if open(ini, 'rb').read(2) in (b'\xff\xfe', b'\xfe\xff') else cp.read(ini)
    except (OSError, configparser.Error, UnicodeError):
        return keys
    if cp.has_section('controls'):
        for a in keys:
            if cp.has_option('controls', a):
                keys[a] = [k.strip().upper() for k in cp.get('controls', a).split('+') if k.strip()][:2]
    return keys


def signature(keys):
    return ';'.join('%s=%s' % (a, '+'.join(keys[a])) for a in sorted(keys))


def first(action):
    k = KEYS.get(action) or []
    return k[0] if k else None


def text_of(k):
    return KEY_TEXT.get(k) or (('Num' + k[3:]) if k.startswith('NUM') else k)


def icon(action, style='font', wide=False, menu_frac=0.62):
    """The icon maker for the key an action is bound to. style 'font': the text font page; 'menu': a Menu00 / 08
    plate cell (mice big on a black plate); 'emboss': the Menu00 L2 / R2 engraved text."""
    k = first(action)
    if k is None:   # unbound: an empty plate
        return lambda w, h: down(plate(w, h), w, h)
    if style == 'emboss':
        return emboss(text_of(k) if k not in ('LMB', 'RMB', 'MMB') else {'LMB': 'LMB', 'RMB': 'RMB', 'MMB': 'MMB'}[k])
    mouse = {'LMB': 'left', 'RMB': 'right', 'MMB': 'middle'}.get(k)
    if mouse:
        if style == 'menu':
            return menu_plate_icon(lambda w, h: mouse_icon(w, h, mouse, big=True))
        return lambda w, h: mouse_icon(w, h, mouse)
    if k in ('UP', 'DOWN', 'LEFT', 'RIGHT'):
        return lambda w, h: arrow_key(w, h, [k.lower()])
    if not wide and k in ('SPACE', 'SHIFT', 'RSHIFT', 'ENTER', 'BACK'):
        kind = {'SPACE': 'space', 'SHIFT': 'shift', 'RSHIFT': 'shift', 'ENTER': 'enter', 'BACK': 'back'}[k]
        return lambda w, h: symbol_key(w, h, kind)
    t = text_of(k)
    frac = 0.52 if wide else 0.62 if len(t) == 1 else 0.46
    if style == 'menu':
        return lambda w, h: key_icon(w, h, t, menu_frac if len(t) == 1 else 0.46)
    return kc(t, frac)


def dpad_icon(dirs):
    """The d-pad cells: the arrow cluster while the d-pad is on the arrow keys, else key plates in that layout."""
    ks = [first('dpad_' + d) for d in dirs]
    if ks == [d.upper() for d in dirs]:
        return lambda w, h: arrow_key(w, h, dirs)
    def f(w, h):
        W, H = w * SS, h * SS
        im = Image.new('RGBA', (W, H), (0, 0, 0, 0))
        k = w // 2
        pos = {'up': (W / 4, 0), 'down': (W / 4, H / 2), 'left': (0, H / 2), 'right': (W / 2, H / 2)}
        if len(dirs) == 4:   # three plates side by side below one: labels must not overlap
            k = w // 3
            pos = {'up': (W / 3, 0), 'left': (0, H / 2), 'down': (W / 3, H / 2), 'right': (2 * W / 3, H / 2)}
        if set(dirs) == {'left', 'right'}:
            pos = {'left': (0, H / 4), 'right': (W / 2, H / 4)}
        if set(dirs) == {'up', 'down'}:
            pos = {'up': (W / 4, 0), 'down': (W / 4, H / 2)}
        for d, key in zip(dirs, ks):
            p = plate(k, min(k, h // 2) if len(dirs) == 4 else k)
            if key:
                place_label(p, text_img(text_of(key)[:3]), 0.62)
            im.alpha_composite(p, (int(pos[d][0]), int(pos[d][1])))
        return down(im, w, h)
    return f


def tex(src, name):
    t = [x for x in sf.Tpf(dvd_file(src)).textures if x['name'] == name][0]
    w, h, px = sf.decode_texture(t)
    return Image.frombytes('RGBA', (w, h), bytes(px))


# ---- the game's files, out of USRDIR\dvdbnd.bhd5 (index) + dvdbnd.bdt (data). BHD5, big-endian: "BHD5", 0, 1,
# file size, bucket count, buckets offset; a bucket = file count, offset; a file = path hash, size, offset (u64).
# The path hash is FromSoftware's: h = h * 37 + c over the lower-case path. Files are mostly DCX-compressed.
_DVD = {}


def path_hash(p):
    h = 0
    for c in p.lower():
        h = (h * 37 + ord(c)) & 0xFFFFFFFF
    return h


def dvd_file(src):
    """A file of the game by path ('/font/english/dsfont24.ccm.dcx') or path hash, DCX payload unpacked."""
    if not _DVD:
        bhd = open(os.path.join(U, 'dvdbnd.bhd5'), 'rb').read()
        if bhd[:4] != b'BHD5':
            raise ValueError('dvdbnd.bhd5 is not a BHD5 index')
        nb, bo = struct.unpack_from('>II', bhd, 0x10)
        for b in range(nb):
            cnt, off = struct.unpack_from('>II', bhd, bo + b * 8)
            for i in range(cnt):
                h, size, o = struct.unpack_from('>IIQ', bhd, off + i * 16)
                _DVD[h] = (size, o)
    h = src if isinstance(src, int) else path_hash(src)
    size, o = _DVD[h]
    with open(os.path.join(U, 'dvdbnd.bdt'), 'rb') as f:
        f.seek(o)
        d = f.read(size)
    return sf.dcx_decompress(d)[0] if d[:4] == b'DCX\0' else d


# ---- the game's font: glyph table from dsfont24.ccm (big-endian: group / glyph counts at 0x10, their offsets
# at 0x14; a group = first code, last code, first glyph; a glyph = u1 v1 u2 v2 floats, then pre, width, advance,
# page shorts), pages from dsfont24.tpf (Dark Souls: the same format as Demon's Souls')
FONT_DATA = {}
FONT_DIR = '/font/english/'


def load_font():
    ccm = dvd_file(FONT_DIR + 'dsfont24.ccm.dcx')
    ngr, ngl = struct.unpack_from('>HH', ccm, 0x10)
    go, glo = struct.unpack_from('>II', ccm, 0x14)
    cmap = {}
    for i in range(ngr):
        a, b, first = struct.unpack_from('>III', ccm, go + 12 * i)
        for c in range(a, b + 1):
            cmap[c] = first + c - a
    pages = {i: Image.frombytes('RGBA', (x['w'], x['h']), bytes(sf.decode_texture(x)[2]))
             for i, x in enumerate(sf.Tpf(dvd_file(FONT_DIR + 'dsfont24.tpf.dcx')).textures)}
    FONT_DATA.update(ccm=ccm, glo=glo, cmap=cmap, pages=pages)


def glyph(ch):
    ccm, glo, cmap, pages = FONT_DATA['ccm'], FONT_DATA['glo'], FONT_DATA['cmap'], FONT_DATA['pages']
    u1, v1, u2, v2, pre, width, adv, ti = struct.unpack_from('>4f4h', ccm, glo + 24 * cmap[ord(ch)])
    p = pages[ti]
    box = (round(u1 * p.width), round(v1 * p.height), round(u2 * p.width), round(v2 * p.height))
    return p.crop(box), pre, adv


def text_img(s, track=0):
    """The string in the game font: white RGBA on transparent, at the font's own 24 px."""
    parts = [glyph(c) for c in s]
    w = sum(a for _, _, a in parts) + track * (len(s) - 1) + 4
    h = max(g.height for g, _, _ in parts)
    im = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    x = 2
    for g, pre, adv in parts:
        im.alpha_composite(g, (max(0, x + pre), 0))
        x += adv + track
    a = im.getchannel('A')
    bb = a.getbbox()
    return im.crop(bb) if bb else im


def tint(im, col):
    """The font pages are white glyphs with alpha: keep the alpha, colour by luminance (the outline darker)."""
    a = im.getchannel('A')
    l = im.convert('L')
    r = Image.eval(l, lambda v: v * col[0] // 255)
    g = Image.eval(l, lambda v: v * col[1] // 255)
    b = Image.eval(l, lambda v: v * col[2] // 255)
    return Image.merge('RGBA', (r, g, b, a))


def plate(w, h, round_=True, rim=True):
    """A dark key plate like the game's L1/R1 glyphs: vertical gradient, grey rim, rounded corners. (SS-scaled)"""
    W, H = w * SS, h * SS
    im = Image.new('RGBA', (W, H), (0, 0, 0, 0))
    grad = Image.new('RGBA', (W, H))
    gd = ImageDraw.Draw(grad)
    for y in range(H):
        t = y / max(1, H - 1)
        gd.line((0, y, W, y), fill=tuple(int(PLATE_TOP[i] * (1 - t) + PLATE_BOT[i] * t) for i in range(3)) + (255,))
    m = Image.new('L', (W, H), 0)
    r = int(min(W, H) * (0.22 if round_ else 0.06))
    ImageDraw.Draw(m).rounded_rectangle((SS, SS, W - SS - 1, H - SS - 1), r, fill=255)
    im.paste(grad, (0, 0), m)
    d = ImageDraw.Draw(im)
    if rim:
        d.rounded_rectangle((SS, SS, W - SS - 1, H - SS - 1), r, outline=(120, 120, 126, 255), width=max(1, SS // 2))
        d.rounded_rectangle((0, 0, W - 1, H - 1), r + SS, outline=(0, 0, 0, 200), width=SS)
    return im


def down(im, w, h):
    return im.resize((w, h), Image.LANCZOS)


def place_label(base_ss, lab, frac=0.62, dy=0.0):
    """Centre a game-font label (24 px native) on an SS-scaled plate, height = frac of the plate."""
    W, H = base_ss.size
    lab = tint(lab, CREAM)
    s = min(H * frac / lab.height, W * 0.78 / lab.width)
    L = lab.resize((max(1, int(lab.width * s)), max(1, int(lab.height * s))), Image.LANCZOS)
    shadow = Image.new('RGBA', L.size, (0, 0, 0, 0))
    shadow.putalpha(L.getchannel('A'))
    x, y = (W - L.width) // 2, int((H - L.height) / 2 + dy * H)
    base_ss.alpha_composite(shadow, (x + SS // 2, y + SS // 2))
    base_ss.alpha_composite(L, (x, y))
    return base_ss


def prompt_fit(w, h, draw):
    """A 26 px prompt cell: the game draws it 26 wide but moves on only 24, so a square plate that fills the cell
    runs into the ":" after it (the PS3 circles left room by themselves). Draw 22 x 22, one in from the left."""
    if (w, h) != (26, 26):
        return draw(w, h)
    im = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    im.alpha_composite(draw(22, 22), (1, 2))
    return im


def key_icon(w, h, s, frac=0.62):
    return prompt_fit(w, h, lambda w, h: down(place_label(plate(w, h), text_img(s), frac), w, h))


def arrow(d, cx, cy, size, direction, col=GOLD):
    s = size
    pts = {'up': [(cx, cy - s), (cx - s, cy + s * 0.6), (cx + s, cy + s * 0.6)],
           'down': [(cx, cy + s), (cx - s, cy - s * 0.6), (cx + s, cy - s * 0.6)],
           'left': [(cx - s, cy), (cx + s * 0.6, cy - s), (cx + s * 0.6, cy + s)],
           'right': [(cx + s, cy), (cx - s * 0.6, cy - s), (cx - s * 0.6, cy + s)]}[direction]
    d.polygon(pts, fill=col + (255,), outline=(60, 40, 10, 255))


def arrow_key(w, h, dirs):
    """Arrow keys: one plate per direction listed, laid out like the arrow cluster (gold arrows)."""
    W, H = w * SS, h * SS
    im = Image.new('RGBA', (W, H), (0, 0, 0, 0))
    if len(dirs) == 1:
        p = plate(w, h); d = ImageDraw.Draw(p); arrow(d, W / 2, H / 2, W * 0.24, dirs[0]); return down(p, w, h)
    k = w // 2
    pos = {'up': (W / 4, 0), 'down': (W / 4, H / 2), 'left': (0, H / 2), 'right': (W / 2, H / 2)}
    if set(dirs) == {'left', 'right'}:
        pos = {'left': (0, H / 4), 'right': (W / 2, H / 4)}
    if set(dirs) == {'up', 'down'}:
        pos = {'up': (W / 4, 0), 'down': (W / 4, H / 2)}
    for dr in dirs:
        p = plate(k, k)
        arrow(ImageDraw.Draw(p), p.width / 2, p.height / 2, p.width * 0.26, dr)
        im.alpha_composite(p, (int(pos[dr][0]), int(pos[dr][1])))
    return down(im, w, h)


def mouse_icon(w, h, button=None, moving=False, plate_bg=False, big=False):
    """A mouse in the game's cream line style; button = 'left'|'right'|'middle' lit in gold; moving = arrows."""
    W, H = w * SS, h * SS
    im = plate(w, h, round_=False) if plate_bg else Image.new('RGBA', (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    mw, mh = W * (0.48 if moving else 0.70 if big else 0.56), H * (0.72 if moving else 0.96 if big else 0.80)
    x0, y0 = (W - mw) / 2, (H - mh) / 2
    body = (x0, y0, x0 + mw, y0 + mh)
    r = int(mw * 0.48)
    d.rounded_rectangle(body, r, fill=(20, 20, 22, 255), outline=CREAM + (255,), width=max(2, int(SS * (1.6 if big else 1))))
    split = y0 + mh * (0.46 if big else 0.42)
    if button in ('left', 'right'):   # the lit half of the top
        m = Image.new('L', (W, H), 0)
        md = ImageDraw.Draw(m)
        md.rounded_rectangle(body, r, fill=255)
        md.rectangle((0, split, W, H), fill=0)
        if button == 'left': md.rectangle((x0 + mw / 2, 0, W, H), fill=0)
        else: md.rectangle((0, 0, x0 + mw / 2, H), fill=0)
        m = m.filter(ImageFilter.MinFilter(max(3, (int(SS * (1.6 if big else 1)) + 1) | 1)))
        im.paste(Image.new('RGBA', (W, H), GOLD + (255,)), (0, 0), m)
    d.line((x0 + SS, split, x0 + mw - SS, split), fill=CREAM + (255,), width=max(2, SS // 2 + 1))
    d.line((x0 + mw / 2, y0 + SS, x0 + mw / 2, split), fill=CREAM + (255,), width=max(2, SS // 2 + 1))
    if button == 'middle':
        d.rounded_rectangle((x0 + mw / 2 - SS * 1.4, y0 + mh * 0.12, x0 + mw / 2 + SS * 1.4, y0 + mh * 0.34), SS,
                            fill=GOLD + (255,))
    if moving:
        a = W * 0.10
        arrow(d, W * 0.10, H / 2, a, 'left', CREAM); arrow(d, W * 0.90, H / 2, a, 'right', CREAM)
        arrow(d, W / 2, H * 0.06, a, 'up', CREAM); arrow(d, W / 2, H * 0.94, a, 'down', CREAM)
    return down(im, w, h)


def wasd_icon(w, h):
    """Movement: a small 4-key cluster without letters (keys go by position, AZERTY = ZQSD)."""
    W, H = w * SS, h * SS
    im = Image.new('RGBA', (W, H), (0, 0, 0, 0))
    k = int(W * 0.42)
    for (x, y) in ((W / 2 - k / 2, H * 0.06), (W / 2 - k * 1.5 + 0, H * 0.52), (W / 2 - k / 2, H * 0.52),
                   (W / 2 + k / 2, H * 0.52)):
        p = plate(k // SS, k // SS)
        ImageDraw.Draw(p).rounded_rectangle((SS, SS, p.width - SS - 1, p.height - SS - 1), int(p.width * 0.22),
                                            outline=CREAM + (255,), width=max(2, SS // 2 + 1))
        im.alpha_composite(p, (int(x), int(y)))
    return down(im, w, h)


def symbol_key(w, h, kind):
    return prompt_fit(w, h, lambda w, h: symbol_plate(w, h, kind))


def symbol_plate(w, h, kind):
    p = plate(w, h)
    d = ImageDraw.Draw(p)
    W, H = p.size
    c = CREAM + (255,)
    lw = max(2, int(W * 0.07))
    if kind == 'space':   # the space bar sign
        y = H * 0.62
        d.line((W * 0.22, H * 0.42, W * 0.22, y, W * 0.78, y, W * 0.78, H * 0.42), fill=c, width=lw, joint='curve')
    elif kind == 'shift':   # outlined up arrow
        d.polygon([(W / 2, H * 0.18), (W * 0.20, H * 0.52), (W * 0.36, H * 0.52), (W * 0.36, H * 0.80),
                   (W * 0.64, H * 0.80), (W * 0.64, H * 0.52), (W * 0.80, H * 0.52)], outline=c, width=lw)
    elif kind == 'enter':
        d.line((W * 0.74, H * 0.24, W * 0.74, H * 0.60, W * 0.30, H * 0.60), fill=c, width=lw, joint='curve')
        d.polygon([(W * 0.20, H * 0.60), (W * 0.36, H * 0.46), (W * 0.36, H * 0.74)], fill=c)
    elif kind == 'back':
        d.line((W * 0.78, H / 2, W * 0.32, H / 2), fill=c, width=lw)
        d.polygon([(W * 0.20, H / 2), (W * 0.38, H * 0.34), (W * 0.38, H * 0.66)], fill=c)
    return down(p, w, h)


# ---- the cells (font page 26 px; wide SELECT 112 x 26, START 96 x 26)
def kc(s, frac=0.62):
    return lambda w, h: key_icon(w, h, s, frac)


def menu_plate_icon(inner):
    """Menu00 32 px: black plate like its L1/R1 cells, content inside."""
    def f(w, h):
        base = Image.new('RGBA', (w, h), (0, 0, 0, 0))
        ImageDraw.Draw(base).rectangle((1, 2, w - 2, h - 3), fill=(16, 16, 18, 255))
        ic = inner(w - 2, h - 4)
        base.alpha_composite(ic, (1, 2))
        return base
    return f


def emboss(s):
    """Menu00 L2/R2 'emboss' cells: engraved game-font text in the cell's own muted blue-grey."""
    def f(w, h):
        lab = text_img(s)
        sc = min(h * 0.52 / lab.height, w * 0.92 / lab.width)
        L = lab.resize((max(1, int(lab.width * sc)), max(1, int(lab.height * sc))), Image.LANCZOS)
        im = Image.new('RGBA', (w, h), (0, 0, 0, 0))
        x, y = (w - L.width) // 2, (h - L.height) // 2
        im.alpha_composite(tint(L, (40, 52, 70)), (x + 1, y + 1))
        im.alpha_composite(tint(L, (150, 165, 185)), (x, y))
        return im
    return f


def cells():
    """(box, icon maker) per atlas, for the current KEYS. Dark Souls' DSFont24_1000 keeps Demon's Souls' glyph order
    but not its 26-px grid: each box here is the glyph's own (measured from the alpha), one pixel around it."""
    font = [  # (box, icon maker)            PS3 button -> its key
        ((0, 0, 26, 26), icon('two_hand')),                 # triangle
        ((28, 0, 54, 26), icon('use_item')),                # square
        ((56, 0, 82, 26), icon('roll')),                    # circle
        ((84, 0, 110, 26), icon('interact')),               # cross
        ((112, 0, 138, 26), dpad_icon(['up', 'left', 'down', 'right'])),   # d-pad
        ((140, 0, 166, 26), icon('select')),                # small SELECT
        ((170, 0, 196, 26), icon('attack')),                # R1
        ((200, 0, 226, 26), icon('strong_attack')),         # R2
        ((229, 0, 255, 26), icon('block')),                 # L1
        ((260, 0, 286, 26), icon('parry')),                 # L2
        ((288, 0, 314, 26), icon('lock_on')),               # R3
        ((316, 0, 342, 26), icon('l3')),                    # L3
        ((372, 0, 398, 26), dpad_icon(['left', 'right'])),
        ((400, 0, 426, 26), dpad_icon(['up', 'down'])),
        ((428, 0, 454, 26), icon('start')),                 # small START
        ((456, 0, 482, 26), lambda w, h: mouse_icon(w, h, None, moving=True)),   # right stick -> mouse
        ((484, 0, 510, 26), lambda w, h: wasd_icon(w, h)),                       # left stick -> move keys
        ((0, 27, 26, 53), icon('dpad_down')),
        ((26, 27, 52, 53), icon('dpad_right')),
        ((52, 27, 78, 53), icon('dpad_left')),
        ((456, 27, 482, 53), icon('dpad_up')),
        ((0, 54, 113, 82), icon('select', wide=True)),      # wide SELECT
        ((113, 54, 208, 82), icon('start', wide=True)),     # wide START
    ]
    # Menu11: the equipment / item menus' tab hints "L1<", ">R1", "L2<", ">R2" (serif text). The button part of each
    # becomes the key; the game's own < and > stay.
    menu11 = [((229, 131, 263, 155), icon('block', 'menu')),           # L1 of "L1<"
              ((241, 161, 275, 185), icon('attack', 'menu')),          # R1 of ">R1"
              ((229, 197, 265, 221), icon('parry', 'menu')),           # L2 of "L2<"
              ((241, 228, 281, 252), icon('strong_attack', 'menu'))]   # R2 of ">R2"
    return {'DSFont24_1000': font, 'Menu11': menu11}


# ---- Xbox controller icons (docs/NOTES.md fix 163): the same cells drawn as the Xbox pad's buttons. The runtime shows
# them from textures/xbox while an Xbox-style pad (on Windows every XInput pad) is what was used last.
XBOX_VERSION = 2
XBOX_FACE = {'A': (96, 176, 72), 'B': (210, 64, 52), 'X': (66, 122, 214), 'Y': (232, 190, 52)}


def round_button(w, h, rim=True):
    """A dark round button (SS-scaled), like the game's face-button glyphs."""
    W, H = w * SS, h * SS
    im = Image.new('RGBA', (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    r = min(W, H) / 2 - SS * 0.8
    cx, cy = W / 2, H / 2
    grad = Image.new('RGBA', (W, H))
    gd = ImageDraw.Draw(grad)
    for y in range(H):
        t = y / max(1, H - 1)
        gd.line((0, y, W, y), fill=tuple(int(PLATE_TOP[i] * (1 - t) + PLATE_BOT[i] * t) for i in range(3)) + (255,))
    m = Image.new('L', (W, H), 0)
    ImageDraw.Draw(m).ellipse((cx - r, cy - r, cx + r, cy + r), fill=255)
    im.paste(grad, (0, 0), m)
    if rim:
        d.ellipse((cx - r, cy - r, cx + r, cy + r), outline=(120, 120, 126, 255), width=max(1, SS // 2))
        d.ellipse((cx - r - SS * 0.7, cy - r - SS * 0.7, cx + r + SS * 0.7, cy + r + SS * 0.7), outline=(0, 0, 0, 200),
                  width=max(1, SS // 2))
    return im


def colored_label(base_ss, s, col, frac=0.58):
    """A game-font label in a colour, centred, with a dark shadow (SS-scaled base)."""
    W, H = base_ss.size
    lab = tint(text_img(s), col)
    sc = min(H * frac / lab.height, W * 0.70 / lab.width)
    L = lab.resize((max(1, int(lab.width * sc)), max(1, int(lab.height * sc))), Image.LANCZOS)
    shadow = Image.new('RGBA', L.size, (0, 0, 0, 0))
    shadow.putalpha(L.getchannel('A'))
    x, y = (W - L.width) // 2, (H - L.height) // 2
    base_ss.alpha_composite(shadow, (x + SS // 2, y + SS // 2))
    base_ss.alpha_composite(L, (x, y))
    return base_ss


def face(letter):
    """A B X Y: the letter in its Xbox colour on a dark round button."""
    return lambda w, h: down(colored_label(round_button(w, h), letter, XBOX_FACE[letter]), w, h)


def stick_click(s):
    """LS / RS: a ring (the stick) with the label."""
    def f(w, h):
        im = round_button(w, h)
        W, H = im.size
        r = min(W, H) / 2 - SS * 3.2
        ImageDraw.Draw(im).ellipse((W / 2 - r, H / 2 - r, W / 2 + r, H / 2 + r), outline=CREAM + (255,),
                                   width=max(2, SS))
        return down(colored_label(im, s, CREAM, 0.40), w, h)
    return f


def menu_button(kind, wide_text=None):
    """Menu (three lines) / View (two overlapping squares) on a key plate; wide cells add the word."""
    def f(w, h):
        p = plate(w, h)
        d = ImageDraw.Draw(p)
        W, H = p.size
        c = CREAM + (255,)
        lw = max(2, int(H * 0.07))
        side = H * 0.46
        x0 = (W - side) / 2 if not wide_text else W * 0.08
        y0 = (H - side) / 2
        if kind == 'menu':
            for k in range(3):
                y = y0 + side * (0.16 + 0.34 * k)
                d.line((x0, y, x0 + side, y), fill=c, width=lw)
        else:
            s2 = side * 0.68
            d.rounded_rectangle((x0 + side - s2, y0, x0 + side, y0 + s2), int(lw), outline=c, width=lw)
            d.rounded_rectangle((x0, y0 + side - s2, x0 + s2, y0 + side), int(lw), outline=c, width=lw,
                                fill=PLATE_BOT + (255,))
        if wide_text:
            lab = tint(text_img(wide_text), CREAM)
            sc = H * 0.50 / lab.height
            L = lab.resize((max(1, int(lab.width * sc)), max(1, int(lab.height * sc))), Image.LANCZOS)
            p.alpha_composite(L, (int(x0 + side + W * 0.06), int((H - L.height) / 2)))
        return down(p, w, h)
    return f


def xbox_cells():
    """(box, icon maker) per atlas for the Xbox pad: what each PS3 button is on an Xbox pad (the d-pad and stick
    pictures stay the game's own)."""
    font = [((0, 0, 26, 26), face('Y')),                      # triangle
            ((28, 0, 54, 26), face('X')),                     # square
            ((56, 0, 82, 26), face('B')),                     # circle
            ((84, 0, 110, 26), face('A')),                    # cross
            ((140, 0, 166, 26), menu_button('view')),        # small SELECT
            ((170, 0, 196, 26), kc('RB', 0.46)),             # R1
            ((200, 0, 226, 26), kc('RT', 0.46)),             # R2
            ((229, 0, 255, 26), kc('LB', 0.46)),             # L1
            ((260, 0, 286, 26), kc('LT', 0.46)),             # L2
            ((288, 0, 314, 26), stick_click('RS')),          # R3
            ((316, 0, 342, 26), stick_click('LS')),          # L3
            ((428, 0, 454, 26), menu_button('menu')),        # small START
            ((0, 54, 113, 82), menu_button('view', 'View')),  # wide SELECT
            ((113, 54, 208, 82), menu_button('menu', 'Menu'))]  # wide START
    menu11 = [((229, 131, 263, 155), lambda w, h: key_icon(w, h, 'LB', 0.5)),
              ((241, 161, 275, 185), lambda w, h: key_icon(w, h, 'RB', 0.5)),
              ((229, 197, 265, 221), lambda w, h: key_icon(w, h, 'LT', 0.5)),
              ((241, 228, 281, 252), lambda w, h: key_icon(w, h, 'RT', 0.5))]
    return {'DSFont24_1000': font, 'Menu11': menu11}


# (the file in dvdbnd: path or path hash, texture, the runtime's texture-pack KEY of it as the game draws it, first
# 16 hex digits of the sha1 of the decoded original = the BLUS-30782 English disc's). Another disc's atlas has
# another KEY: skipped. Menu11's file is known only by its hash.
JOBS = [('/font/english/dsfont24.tpf.dcx', 'DSFont24_1000', '9AD1B8C4BE633291', '2bb08999a64520cf'),
        (0x2071192D, 'Menu11', 'B0C1FEE47FF78E42', '95b26c75989681d7')]


def xbox_up_to_date(out):
    """The Xbox icons in out are from this XBOX_VERSION."""
    try:
        with open(os.path.join(out, 'version.txt')) as f:
            return f.read().strip() == str(XBOX_VERSION)
    except OSError:
        return False


def up_to_date(out, keys=None):
    """The icons in out are from this VERSION and these bindings."""
    keys = keys or read_bindings()
    try:
        with open(os.path.join(out, 'version.txt')) as f:
            v = f.read().strip()
        with open(os.path.join(out, 'keys.txt')) as f:
            k = f.read().strip()
    except OSError:
        return False
    return v == str(VERSION) and k == signature(keys)


def make(usrdir, out, preview=False, keys=None, xbox=False):
    """-> how many atlases were written to out (<KEY>_kbm_<name>.png each), plus out\\version.txt and keys.txt
    (the bindings drawn; keys: action -> [key, key], default read_bindings()). xbox: the Xbox pad's icons instead
    (<KEY>_xbox_<name>.png, fix 163; no keys.txt, they do not depend on the bindings)."""
    global U
    U = usrdir
    KEYS.clear()
    KEYS.update(keys or read_bindings())
    load_font()
    table = xbox_cells() if xbox else cells()
    os.makedirs(out, exist_ok=True)
    prev, n = [], 0
    for tpf, name, key, sha in JOBS:
        cl = table[name]
        orig = tex(tpf, name)
        if hashlib.sha1(orig.tobytes()).hexdigest()[:16] != sha:
            print(f'  {name}: not the BLUS-30782 English one, left as it is')
            continue
        im = orig.copy()
        for (x0, y0, x1, y1), mk in cl:
            w, h = x1 - x0, y1 - y0
            im.paste(Image.new('RGBA', (w, h), (0, 0, 0, 0)), (x0, y0))
            im.alpha_composite(mk(w, h), (x0, y0))
        im.save(os.path.join(out, '%s_%s_%s.png' % (key, 'xbox' if xbox else 'kbm', name)))
        n += 1
        if preview:
            xs = [c[0] for c in cl]
            bx = (min(b[0] for b in xs), min(b[1] for b in xs), max(b[2] for b in xs), max(b[3] for b in xs))
            prev.append((orig.crop(bx), im.crop(bx)))
    with open(os.path.join(out, 'version.txt'), 'w') as f:
        f.write(f'{XBOX_VERSION if xbox else VERSION}\n')
    if not xbox:
        with open(os.path.join(out, 'keys.txt'), 'w') as f:
            f.write(signature(KEYS) + '\n')
    if prev:
        Z, rows = 4, []
        for a, b in prev:
            for im in (a, b):
                bg = Image.new('RGBA', im.size, (34, 34, 38, 255)); bg.alpha_composite(im)
                rows.append(bg.resize((im.width * Z, im.height * Z), Image.NEAREST))
        sheet = Image.new('RGBA', (max(r.width for r in rows), sum(r.height + 8 for r in rows)), (10, 10, 12, 255))
        y = 0
        for r in rows:
            sheet.alpha_composite(r, (0, y)); y += r.height + 8
        sheet.save(os.path.join(out, 'preview.png'))
    return n


if __name__ == '__main__':
    a = [x for x in sys.argv[1:] if not x.startswith('--')]
    usr = a[0] if a else U
    if '--xbox' in sys.argv:   # only the Xbox icons (fix 163)
        out = a[1] if len(a) > 1 else os.path.join(ROOT, 'textures', 'xbox')
        if '--if-stale' in sys.argv and xbox_up_to_date(out):
            sys.exit(0)
        n = make(usr, out, '--preview' in sys.argv, xbox=True)
        print(f'  {n} Xbox controller button atlases in {out}')
        sys.exit(0 if n else 1)
    out = a[1] if len(a) > 1 else os.path.join(ROOT, 'textures', 'kbm')
    n = -1
    if not ('--if-stale' in sys.argv and up_to_date(out)):
        n = make(usr, out, '--preview' in sys.argv)
        print(f'  {n} keyboard / mouse button atlases in {out}')
    if len(a) <= 1:   # the default folders: the Xbox icons too, when they are missing or old (fix 163)
        xo = os.path.join(ROOT, 'textures', 'xbox')
        if not ('--if-stale' in sys.argv and xbox_up_to_date(xo)):
            m = make(usr, xo, '--preview' in sys.argv, xbox=True)
            print(f'  {m} Xbox controller button atlases in {xo}')
    sys.exit(0 if n != 0 else 1)
