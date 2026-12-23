"""Draw the 6.9-inch App Store promo images: designed feature ads, not UI screenshots.

usage: compose_screens.py OUTPUT_DIR [LOCALE ...]
Writes OUTPUT_DIR/<locale>/<n>.png at 1320x2868 for every locale in listing.json (or only the ones named).

Every image is drawn from the app's own sample pictures (App/Resources/Samples, redrawn by the anime model) and the
public-domain photos they were drawn from (ci/store-listing/photos, see App/Resources/Samples/SAMPLES-SOURCES.txt),
so a before/after pair is a real result. Text comes from promo.json in each storefront's language.
"""
import json
import math
import random
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
W, H = 1320, 2868
SAMPLES = ROOT / "App/Resources/Samples"
PHOTOS = HERE / "photos"
FONT_DIR = ROOT / "App/Resources/Fonts"

# App palette (App/Design/Quiet.swift).
INK = (30, 34, 40)
DUSK = (52, 64, 90)
PAPER = (251, 248, 241)
MIST = (242, 240, 235)
POSTMARK = (168, 69, 58)
YELLOW = (242, 210, 122)
NIGHT = (16, 24, 44)

LOCALE_TEXT = {"zh-Hans": "zh-Hans", "zh-Hant": "zh-Hant", "en-US": "en", "ja": "ja", "ko": "ko",
               "fr-FR": "fr", "fr-CA": "fr", "de-DE": "de", "es-ES": "es", "es-MX": "es", "it": "it",
               "pt-BR": "pt-BR", "pt-PT": "pt-PT"}


# ---------------------------------------------------------------- type

def cjk(lang):
    return lang.startswith(("zh", "ja", "ko"))


def face(kind, size, lang="en"):
    """kind: title, body, italic (Cormorant italic), sans (Oswald), script (signature)."""
    if kind == "script":
        return ImageFont.truetype(str(FONT_DIR / "MrsSaintDelafield-Regular.ttf"), size)
    if kind == "sans":
        font = ImageFont.truetype(str(FONT_DIR / "Oswald-VF.ttf"), size)
        font.set_variation_by_axes([500])
        return font
    if kind in ("title", "body") and cjk(lang):
        return ImageFont.truetype(str(FONT_DIR / "CornerKai.ttf"), size)
    name = "CormorantGaramond-Italic-VF.ttf" if kind == "italic" else "CormorantGaramond-VF.ttf"
    font = ImageFont.truetype(str(FONT_DIR / name), size)
    font.set_variation_by_axes([{"title": 700, "body": 600, "italic": 500}[kind]])
    return font


def fit(draw, lines, kind, size, lang, width, floor=40):
    while size > floor:
        font = face(kind, size, lang)
        if max(draw.textlength(line, font=font) for line in lines) <= width:
            return font, size
        size -= 2
    return face(kind, floor, lang), floor


def headline(canvas, lang, title, subtitle, color, sub_color, top=190):
    """Title and subtitle, centered. Returns the y below them."""
    draw = ImageDraw.Draw(canvas)
    lines = title.split("\n")
    font, size = fit(draw, lines, "title", 132 if cjk(lang) else 138, lang, W - 150)
    step = round(size * (1.24 if cjk(lang) else 1.06))
    y = top
    for line in lines:
        draw.text((W // 2, y), line, font=font, fill=color, anchor="mt")
        y += step
    sub, sub_size = fit(draw, [subtitle], "body", 60 if cjk(lang) else 66, lang, W - 160, 34)
    y += 34
    draw.text((W // 2, y), subtitle, font=sub, fill=sub_color, anchor="mt")
    return y + sub_size + 20


# ---------------------------------------------------------------- pictures

def cover(image, size):
    image = image.convert("RGB")
    scale = max(size[0] / image.width, size[1] / image.height)
    image = image.resize((math.ceil(image.width * scale), math.ceil(image.height * scale)), Image.LANCZOS)
    left, top = (image.width - size[0]) // 2, (image.height - size[1]) // 2
    return image.crop((left, top, left + size[0], top + size[1]))


def sample(name, size):
    return cover(Image.open(SAMPLES / f"Sample{name}.jpg"), size)


def photo(name, size):
    return cover(Image.open(PHOTOS / f"{name}.jpg"), size)


def sharpen(image):
    return image.filter(ImageFilter.UnsharpMask(radius=2, percent=60, threshold=2))


def rounded_mask(size, radius):
    mask = Image.new("L", size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius, fill=255)
    return mask


def place(canvas, card, center, angle=0.0, radius=0, shadow=110, blur=36, drop=26):
    """Pastes an RGB card with rounded corners, a soft shadow and an optional tilt, centred at center."""
    mask = rounded_mask(card.size, radius) if radius else Image.new("L", card.size, 255)
    rgba = card.convert("RGBA")
    rgba.putalpha(mask)
    if angle:
        rgba = rgba.rotate(angle, resample=Image.BICUBIC, expand=True)
    x, y = round(center[0] - rgba.width / 2), round(center[1] - rgba.height / 2)
    if shadow:
        # Shadow drawn at quarter size, then scaled up.
        q = 4
        small = Image.new("L", (W // q, H // q), 0)
        alpha = rgba.getchannel("A").resize((max(1, rgba.width // q), max(1, rgba.height // q)))
        small.paste(alpha.point(lambda v: v * shadow // 255), (x // q, (y + drop) // q))
        small = small.filter(ImageFilter.GaussianBlur(blur / q)).resize((W, H), Image.BILINEAR)
        canvas.paste((6, 10, 22), mask=small)
    canvas.paste(rgba, (x, y), rgba)
    return (x, y, x + rgba.width, y + rgba.height)


def framed(image, border, bottom=None, color=PAPER):
    bottom = border if bottom is None else bottom
    card = Image.new("RGB", (image.width + border * 2, image.height + border + bottom), color)
    card.paste(image, (border, border))
    return card


def chip(canvas, xy, text, lang, dark=True, sparkle=False, anchor="lt", size=46):
    draw = ImageDraw.Draw(canvas)
    font = face("body", size, lang) if cjk(lang) else face("sans", size - 6)
    pad_x, height = 30, size + 34
    icon = height - 18 if sparkle else 0
    width = round(draw.textlength(text, font=font)) + pad_x * 2 + (icon + 10 if sparkle else 0)
    x, y = xy
    if anchor[0] == "r":
        x -= width
    if anchor[0] == "m":
        x -= width // 2
    fill, ink = ((24, 28, 36), (255, 255, 255)) if dark else (PAPER, INK)
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(layer).rounded_rectangle((x, y, x + width, y + height), height // 2, fill=fill + (225,))
    canvas.paste(layer, (0, 0), layer)
    tx = x + pad_x
    if sparkle:
        star(draw, (tx + icon // 2, y + height // 2), icon // 2, YELLOW)
        tx += icon + 10
    draw.text((tx, y + height // 2), text, font=font, fill=ink, anchor="lm")
    return width


def star(draw, center, r, color):
    cx, cy = center
    points = []
    for i in range(8):
        a = i * math.pi / 4 - math.pi / 2
        radius = r if i % 2 == 0 else r * 0.32
        points.append((cx + radius * math.cos(a), cy + radius * math.sin(a)))
    draw.polygon(points, fill=color)


def gradient(top, bottom):
    column = Image.new("RGB", (1, H))
    for y in range(H):
        t = y / (H - 1)
        column.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    return column.resize((W, H))


def paper_ground(tone=MIST):
    """Warm paper with a faint grain."""
    ground = Image.new("RGB", (W, H), tone)
    noise = Image.effect_noise((W // 2, H // 2), 9).resize((W, H)).point(lambda v: 128 + (v - 128) // 3)
    return ImageChops.overlay(ground, Image.merge("RGB", [noise] * 3))


def night_ground():
    ground = gradient((12, 18, 36), (32, 42, 70))
    draw = ImageDraw.Draw(ground)
    rng = random.Random(7)
    for _ in range(170):
        x, y = rng.randrange(W), rng.randrange(H)
        r = rng.choice((1, 1, 1, 2, 2, 3))
        level = rng.randrange(90, 230)
        draw.ellipse((x - r, y - r, x + r, y + r), fill=(level, level, min(255, level + 20)))
    return ground


# ---------------------------------------------------------------- postmark

def postmark(size, ink=POSTMARK, date="12·21", label="STREET CORNER"):
    """The app's round brand postmark: rings, 24-hour ticks, arc lettering and a date plate."""
    s = 4
    big = size * s
    layer = Image.new("L", (big, big), 0)
    draw = ImageDraw.Draw(layer)
    u = big / 120
    c = big / 2

    def ring(r, width):
        draw.ellipse((c - r * u, c - r * u, c + r * u, c + r * u), outline=255, width=max(1, round(width * u)))

    ring(57, 1.6)
    ring(36.5, 1.0)
    for hour in range(24):
        a = hour / 24 * 2 * math.pi - math.pi / 2
        inner = 49 if hour % 6 == 0 else 51
        draw.line([(c + inner * u * math.cos(a), c + inner * u * math.sin(a)),
                   (c + 54.5 * u * math.cos(a), c + 54.5 * u * math.sin(a))], fill=255,
                  width=max(1, round((1.3 if hour % 6 == 0 else 0.8) * u)))
    font = face("sans", round(7.4 * u))
    letters = list(label)
    spread = math.radians(118)
    for i, ch in enumerate(letters):
        a = -math.pi / 2 - spread / 2 + spread * i / (len(letters) - 1)
        glyph = Image.new("L", (round(12 * u), round(12 * u)), 0)
        ImageDraw.Draw(glyph).text((glyph.width / 2, glyph.height / 2), ch, font=font, fill=255, anchor="mm")
        glyph = glyph.rotate(-math.degrees(a) - 90, resample=Image.BICUBIC)
        gx, gy = c + 42.5 * u * math.cos(a), c + 42.5 * u * math.sin(a)
        layer.paste(255, (round(gx - glyph.width / 2), round(gy - glyph.height / 2)), glyph)
    date_font = face("italic", round(17 * u))
    draw.text((c, c - 3 * u), date, font=date_font, fill=255, anchor="mm")
    small = face("sans", round(6.2 * u))
    draw.text((c, c + 13 * u), "2026", font=small, fill=255, anchor="mm")
    mask = layer.resize((size, size), Image.LANCZOS).point(lambda v: v * 215 // 255)
    stamp = Image.new("RGBA", (size, size), ink + (0,))
    stamp.putalpha(mask)
    return stamp


# ---------------------------------------------------------------- shots

def shot_transform(lang, text):
    """1. Night street photo -> anime: a photo print above the anime result."""
    canvas = night_ground()
    bottom = headline(canvas, lang, *text["shots"][0], color=(255, 255, 255), sub_color=(196, 206, 228))
    before = framed(photo("Avenue", (1040, 694)), 22, 22, (246, 244, 238))
    box = place(canvas, before, (W // 2 - 40, bottom + 470), angle=4, shadow=150)
    chip(canvas, (box[0] + 60, box[1] + 70), text["before"], lang, dark=True)
    after = sharpen(sample("Avenue", (1230, 820)))
    box = place(canvas, after, (W // 2 + 20, bottom + 1360), angle=-2.5, radius=34, shadow=170)
    chip(canvas, (box[2] - 60, box[3] - 150), text["after"], lang, dark=False, sparkle=True, anchor="rt")
    draw = ImageDraw.Draw(canvas)
    # Hand-drawn arrow between the two.
    ax, ay = W - 210, bottom + 830
    draw.arc((ax - 120, ay - 30, ax + 80, ay + 230), 280, 80, fill=YELLOW, width=7)
    draw.polygon([(ax + 18, ay + 222), (ax - 20, ay + 202), (ax + 6, ay + 186)], fill=YELLOW)
    brand(canvas, lang, text, (255, 255, 255))
    return canvas


def shot_split(lang, text):
    """2. Daytime scenes: a before/after slider card plus two more results."""
    canvas = paper_ground()
    bottom = headline(canvas, lang, *text["shots"][1], color=INK, sub_color=DUSK)
    size = (1220, 813)
    left, right = photo("Harbor", size), sharpen(sample("Harbor", size))
    split = 470
    card = right.copy()
    card.paste(left.crop((0, 0, split, size[1])), (0, 0))
    draw = ImageDraw.Draw(card)
    draw.line([(split, 0), (split, size[1])], fill=(255, 255, 255), width=6)
    knob = 46
    draw.ellipse((split - knob, size[1] // 2 - knob, split + knob, size[1] // 2 + knob), fill=(255, 255, 255))
    draw.polygon([(split - 12, size[1] // 2 - 14), (split - 28, size[1] // 2), (split - 12, size[1] // 2 + 14)], fill=INK)
    draw.polygon([(split + 12, size[1] // 2 - 14), (split + 28, size[1] // 2), (split + 12, size[1] // 2 + 14)], fill=INK)
    top = bottom + 60
    box = place(canvas, card, (W // 2, top + size[1] // 2), radius=36, shadow=80)
    chip(canvas, (box[0] + 34, box[1] + 34), text["before"], lang)
    chip(canvas, (box[2] - 34, box[1] + 34), text["after"], lang, dark=False, sparkle=True, anchor="rt")
    y = box[3] + 70
    small = (592, 395)
    for i, name in enumerate(("ToriiLake", "Station")):
        cx = 60 + small[0] // 2 + i * (small[0] + 36)
        art = sharpen(sample(name, small))
        inset = framed(photo(name, (200, 133)), 6, 6, (255, 255, 255))
        art.paste(inset, (small[0] - inset.width - 20, small[1] - inset.height - 20))
        place(canvas, art, (cx, y + small[1] // 2), radius=28, shadow=70)
    y += small[1] + 44
    wide = sharpen(sample("ShrinePath", (1220, 560)))
    inset = framed(photo("ShrinePath", (240, 160)), 6, 6, (255, 255, 255))
    wide.paste(inset, (wide.width - inset.width - 22, wide.height - inset.height - 22))
    place(canvas, wide, (W // 2, y + 280), radius=28, shadow=70)
    return canvas


def postcard_card(lang, text, picture, width=1180, date="12.21"):
    """A 留白-layout postcard front: picture above, message, date and signature below, brand postmark on top."""
    pad = 40
    pic_h = round((width - pad * 2) * 2 / 3)
    height = pic_h + pad + 420
    card = Image.new("RGB", (width, height), PAPER)
    card.paste(sharpen(sample(picture, (width - pad * 2, pic_h))), (pad, pad))
    draw = ImageDraw.Draw(card)
    y0 = pad + pic_h + 70
    draw.text((pad + 20, y0 + 40), date, font=face("italic", 104), fill=INK, anchor="ls")
    draw.text((pad + 24, y0 + 96), "2026 · 19:42", font=face("sans", 30), fill=(120, 124, 130), anchor="ls")
    draw.line([(pad + 300, y0 - 40), (pad + 300, y0 + 230)], fill=(226, 222, 212), width=2)
    lines = text["message"].split("\n")
    font, size = fit(draw, lines, "body" if cjk(lang) else "italic", 54 if cjk(lang) else 58, lang,
                     width - pad * 2 - 360, 32)
    for i, line in enumerate(lines):
        draw.text((pad + 340, y0 - 30 + i * round(size * 1.45)), line, font=font, fill=INK, anchor="lt")
    draw.text((width - pad - 30, height - 50), "Yours", font=face("script", 130), fill=(40, 48, 72), anchor="rs")
    # On the bare picture the postmark is printed in paper white, as the app does.
    stamp = postmark(260, ink=(250, 246, 236))
    card.paste(stamp, (width - pad - 290, pad + 30), stamp)
    return card


def shot_postcard(lang, text):
    """3. Write and send: a finished postcard with message, date, signature and postmark."""
    canvas = paper_ground((234, 230, 221))
    bottom = headline(canvas, lang, *text["shots"][2], color=INK, sub_color=DUSK)
    back = postcard_card(lang, text, "Station", 1080, "12.18")
    place(canvas, back, (W // 2 + 50, bottom + 1530), angle=-5, shadow=80)
    front = postcard_card(lang, text, "LightBridge", 1180)
    place(canvas, front, (W // 2 - 20, bottom + 640), angle=3, shadow=130)
    return canvas


def shot_layouts(lang, text):
    """4. Postcard styles: instant print, ticket stub and airmail, fanned out."""
    canvas = night_ground()
    bottom = headline(canvas, lang, *text["shots"][3], color=(255, 255, 255), sub_color=(196, 206, 228))

    # Airmail: striped border.
    art = sharpen(sample("Harbor", (960, 640)))
    air = Image.new("RGB", (1040, 760), PAPER)
    stripes = ImageDraw.Draw(air)
    for i in range(-20, 60):
        x = i * 52
        color = POSTMARK if i % 2 == 0 else DUSK
        stripes.polygon([(x, 0), (x + 26, 0), (x - 734, 760), (x - 760, 760)], fill=color)
    inner = Image.new("RGB", (1000, 720), PAPER)
    inner.paste(art.crop((0, 0, 960, 560)), (20, 20))
    ImageDraw.Draw(inner).text((24, 660), "PAR AVION · BY AIR MAIL", font=face("sans", 32), fill=DUSK, anchor="ls")
    stamp = postmark(150, DUSK)
    inner.paste(stamp, (820, 560), stamp)
    air.paste(inner, (20, 20))
    place(canvas, air, (W // 2 + 60, bottom + 470), angle=-6, shadow=140)

    # Ticket stub.
    ticket = Image.new("RGB", (1120, 520), PAPER)
    ticket.paste(sharpen(sample("Station", (760, 480))), (20, 20))
    draw = ImageDraw.Draw(ticket)
    for y in range(18, 520, 30):
        draw.ellipse((796, y, 808, y + 12), fill=(210, 204, 192))
    draw.text((960, 120), "No. 0012", font=face("sans", 34), fill=DUSK, anchor="mm")
    draw.text((960, 250), "12.21", font=face("italic", 96), fill=INK, anchor="mm")
    draw.text((960, 340), "ADMIT ONE", font=face("sans", 30), fill=POSTMARK, anchor="mm")
    draw.text((960, 440), "Yours", font=face("script", 86), fill=DUSK, anchor="mm")
    place(canvas, ticket, (W // 2 - 50, bottom + 1100), angle=4, shadow=150)

    # Instant print.
    pic = sharpen(sample("ToriiLake", (700, 700)))
    instant = framed(pic, 34, 190, (250, 249, 245))
    ImageDraw.Draw(instant).text((instant.width // 2, instant.height - 82), "Yours", font=face("script", 110),
                                 fill=(40, 48, 72), anchor="mm")
    place(canvas, instant, (W // 2 + 120, bottom + 1720), angle=-3, shadow=170)
    return canvas


def shot_framing(lang, text):
    """5. AI framing: a crooked, off-centre photo becomes a level, well-placed one."""
    canvas = paper_ground()
    bottom = headline(canvas, lang, *text["shots"][4], color=INK, sub_color=DUSK)
    source = Image.open(PHOTOS / "ToriiLake.jpg").convert("RGB")
    # Before: tilted and off to one side.
    crooked = source.rotate(-7, resample=Image.BICUBIC, expand=False)
    w, h = crooked.size
    before = cover(crooked.crop((round(w * 0.30), round(h * 0.18), round(w * 0.98), round(h * 0.98))), (470, 590))
    # After: level, torii on the left third, horizon on the lower third.
    after = cover(source.crop((round(w * 0.0), 0, round(w * 0.92), h)), (1120, 1400))
    after = sharpen(after)
    draw = ImageDraw.Draw(after)
    for i in (1, 2):
        draw.line([(after.width * i // 3, 0), (after.width * i // 3, after.height)], fill=(255, 255, 255), width=2)
        draw.line([(0, after.height * i // 3), (after.width, after.height * i // 3)], fill=(255, 255, 255), width=2)
    # Subject brackets around the torii.
    bx0, by0, bx1, by1 = 120, 300, 680, 1300
    corner = 70
    for (x, y, dx, dy) in ((bx0, by0, 1, 1), (bx1, by0, -1, 1), (bx0, by1, 1, -1), (bx1, by1, -1, -1)):
        draw.line([(x, y), (x + corner * dx, y)], fill=YELLOW, width=8)
        draw.line([(x, y), (x, y + corner * dy)], fill=YELLOW, width=8)
    frame = Image.new("RGB", (after.width + 40, after.height + 200), (14, 14, 16))
    frame.paste(after, (20, 120))
    top = bottom + 50
    box = place(canvas, frame, (W // 2, top + frame.height // 2), radius=48, shadow=110)
    # Camera parameter pills along the top of the dark frame.
    labels = ["1.0×", "AF", "+0.3", "AWB"]
    x = box[0] + 40
    for label in labels:
        x += chip(canvas, (x, box[1] + 26), label, "en", dark=True, size=40) + 16
    chip(canvas, (box[2] - 40, box[1] + 26), "AI", "en", dark=False, sparkle=True, anchor="rt", size=40)
    shot = framed(before, 16, 16, (255, 255, 255))
    small = place(canvas, shot, (300, box[3] - 120), angle=-5, shadow=150)
    chip(canvas, (small[0] + 30, small[1] + 30), text["before"], lang)
    return canvas


def shot_map(lang, text):
    """6. Corner Map: postcards pinned on a quiet paper map."""
    canvas = Image.new("RGB", (W, H), (238, 235, 228))
    draw = ImageDraw.Draw(canvas)
    rng = random.Random(3)
    # Blocks and streets.
    for _ in range(140):
        x, y = rng.randrange(-100, W), rng.randrange(600, H)
        draw.rounded_rectangle((x, y, x + rng.randrange(120, 300), y + rng.randrange(80, 220)), 14, fill=(229, 225, 216))
    for i in range(9):
        y = 640 + i * 270 + rng.randrange(-40, 40)
        draw.line([(-50, y), (W + 50, y + rng.randrange(-160, 160))], fill=(255, 255, 255), width=rng.choice((14, 22, 30)))
    for i in range(6):
        x = i * 260 + rng.randrange(-40, 40)
        draw.line([(x, 560), (x + rng.randrange(-200, 200), H)], fill=(255, 255, 255), width=rng.choice((14, 22)))
    river = [(-60, 1500), (300, 1420), (620, 1600), (900, 1880), (1180, 1900), (1400, 2050)]
    draw.line(river, fill=(217, 227, 234), width=120, joint="curve")
    park = (820, 980, 1180, 1260)
    draw.rounded_rectangle(park, 60, fill=(214, 226, 205))
    fade = gradient((238, 235, 228), (238, 235, 228))
    mask = Image.new("L", (1, H))
    for y in range(H):
        mask.putpixel((0, y), max(0, min(255, round(255 * (1 - (y - 560) / 260)))))
    canvas.paste(fade, (0, 0), mask.resize((W, H)))
    bottom = headline(canvas, lang, *text["shots"][5], color=INK, sub_color=DUSK)
    pins = [("Harbor", (390, bottom + 540), -5, "390 m"), ("LightBridge", (930, bottom + 830), 4, "1.2 km"),
            ("ShrinePath", (380, bottom + 1300), 3, "820 m"), ("Avenue", (900, bottom + 1720), -4, "2.4 km")]
    for name, (cx, cy), angle, distance in pins:
        art = framed(sharpen(sample(name, (500, 333))), 16, 70, PAPER)
        d = ImageDraw.Draw(art)
        d.text((24, art.height - 26), distance, font=face("sans", 32), fill=DUSK, anchor="ls")
        stamp = postmark(96, POSTMARK)
        art.paste(stamp, (art.width - 120, art.height - 112), stamp)
        box = place(canvas, art, (cx, cy), angle=angle, shadow=110)
        pin_x, pin_y = (box[0] + box[2]) // 2, box[3] + 40
        draw = ImageDraw.Draw(canvas)
        draw.ellipse((pin_x - 22, pin_y - 22, pin_x + 22, pin_y + 22), fill=DUSK, outline=(255, 255, 255), width=6)
    # Where you are.
    me = (660, bottom + 2060)
    halo = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(halo).ellipse((me[0] - 90, me[1] - 90, me[0] + 90, me[1] + 90), fill=DUSK + (50,))
    canvas.paste(halo, (0, 0), halo)
    draw = ImageDraw.Draw(canvas)
    draw.ellipse((me[0] - 26, me[1] - 26, me[0] + 26, me[1] + 26), fill=(66, 110, 200), outline=(255, 255, 255), width=8)
    return canvas


def brand(canvas, lang, text, color):
    """App icon and name at the foot of the hero image."""
    icon = Image.open(ROOT / "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png").convert("RGB").resize((120, 120), Image.LANCZOS)
    name = text["name"]
    draw = ImageDraw.Draw(canvas)
    font = face("title", 56 if cjk(lang) else 60, lang)
    width = 120 + 28 + draw.textlength(name, font=font)
    x = round((W - width) / 2)
    y = H - 230
    canvas.paste(icon, (x, y), rounded_mask((120, 120), 28))
    draw.text((x + 148, y + 60), name, font=font, fill=color, anchor="lm")


SHOTS = [shot_transform, shot_split, shot_postcard, shot_layouts, shot_framing, shot_map]


def main():
    output = Path(sys.argv[1])
    only = set(sys.argv[2:])
    listing = json.loads((HERE / "listing.json").read_text())
    promo = json.loads((HERE / "promo.json").read_text())
    for locale, entry in listing["locales"].items():
        if only and locale not in only:
            continue
        text = dict(promo[LOCALE_TEXT[locale]])
        text["name"] = entry["name"].split(" - ")[0].split(" – ")[0].split(":")[0].strip()
        assert len(text["shots"]) == len(SHOTS), locale
        folder = output / locale
        folder.mkdir(parents=True, exist_ok=True)
        for number, draw in enumerate(SHOTS, start=1):
            draw(LOCALE_TEXT[locale], text).save(folder / f"{number}.png")
    print("Composed", len(SHOTS), "promo images per locale")


if __name__ == "__main__":
    main()
