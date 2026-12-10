#!/usr/bin/env python3
"""App Store screenshots with a caption, from the raw simulator captures.

Reads docs/appstore/listing.json (captions, order) and docs/appstore/raw/<lang>/<name>.png
(scripts/appstore-screenshots.sh), writes docs/appstore/screens/<locale>/6.9/NN-name.png
(1320 x 2868) and docs/appstore/screens/<locale>/6.3/NN-name.png (1206 x 2622).
"""
import json
import pathlib

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
APPSTORE = ROOT / "docs" / "appstore"
FONT = "/System/Library/Fonts/SFNS.ttf"
W, H = 1320, 2868
TOP, BOTTOM = (240, 247, 236), (205, 232, 216)
TITLE, SUBTITLE = (24, 82, 66), (61, 92, 80)
SHOT_W = 1000
SHOT_Y = 610
RADIUS = 96


def font(size, weight):
    f = ImageFont.truetype(FONT, size)
    f.set_variation_by_axes([100, min(96, size), 400, weight])
    return f


def wrap(draw, text, f, width):
    lines, line = [], ""
    for word in text.split():
        trial = f"{line} {word}".strip()
        if draw.textlength(trial, font=f) <= width or not line:
            line = trial
        else:
            lines.append(line)
            line = word
    return lines + [line]


def fitted(draw, text, size, weight, width, max_lines):
    while True:
        f = font(size, weight)
        lines = wrap(draw, text, f, width)
        if len(lines) <= max_lines or size < 40:
            return f, lines
        size -= 4


def frame(raw, title, subtitle):
    canvas = Image.new("RGB", (W, H))
    gradient = Image.linear_gradient("L").resize((W, H))
    canvas.paste(Image.composite(Image.new("RGB", (W, H), BOTTOM), Image.new("RGB", (W, H), TOP), gradient))
    draw = ImageDraw.Draw(canvas)

    title_font, title_lines = fitted(draw, title, 104, 700, W - 160, 2)
    sub_font, sub_lines = fitted(draw, subtitle, 54, 450, W - 200, 2)
    y = 150 if len(title_lines) == 1 else 110
    for line in title_lines:
        draw.text((W / 2, y), line, font=title_font, fill=TITLE, anchor="mt")
        y += title_font.size * 1.12
    y += 26
    for line in sub_lines:
        draw.text((W / 2, y), line, font=sub_font, fill=SUBTITLE, anchor="mt")
        y += sub_font.size * 1.25

    shot = raw.convert("RGB").resize((SHOT_W, round(raw.height * SHOT_W / raw.width)), Image.LANCZOS)
    mask = Image.new("L", shot.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, *shot.size), RADIUS, fill=255)
    x = (W - SHOT_W) // 2
    shadow = Image.new("L", (W, H), 0)
    ImageDraw.Draw(shadow).rounded_rectangle((x, SHOT_Y + 24, x + SHOT_W, SHOT_Y + 24 + shot.height), RADIUS, fill=70)
    shadow = shadow.filter(ImageFilter.GaussianBlur(40))
    canvas.paste(Image.new("RGB", (W, H), (30, 60, 50)), (0, 0), shadow)
    border = Image.new("RGB", (SHOT_W + 12, shot.height + 12), (255, 255, 255))
    border_mask = Image.new("L", border.size, 0)
    ImageDraw.Draw(border_mask).rounded_rectangle((0, 0, *border.size), RADIUS + 6, fill=255)
    canvas.paste(border, (x - 6, SHOT_Y - 6), border_mask)
    canvas.paste(shot, (x, SHOT_Y), mask)
    return canvas


def main():
    listing = json.loads((APPSTORE / "listing.json").read_text())
    for locale, folder in listing["screenshots"].items():
        captions = listing["locales"][locale]["captions"]
        for size in ("6.9", "6.3"):
            (APPSTORE / "screens" / locale / size).mkdir(parents=True, exist_ok=True)
        for index, name in enumerate(listing["order"], start=1):
            raw = Image.open(APPSTORE / "raw" / folder / f"{name}.png")
            image = frame(raw, *captions[name])
            stem = f"{index:02d}-{name.split('-', 1)[1]}.png"
            image.save(APPSTORE / "screens" / locale / "6.9" / stem, optimize=True)
            image.resize((1206, 2622), Image.LANCZOS).save(APPSTORE / "screens" / locale / "6.3" / stem, optimize=True)
        print(locale, "ok")


if __name__ == "__main__":
    main()
