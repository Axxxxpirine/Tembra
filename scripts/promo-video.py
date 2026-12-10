#!/usr/bin/env python3
"""Motion design promo video for X (English), from the raw App Store captures.

Needs docs/appstore/raw/en/*.png (scripts/appstore-screenshots.sh en) and ffmpeg.
Writes docs/promo/tembra-x-en.mp4 (1080 x 1350, 30 fps, H.264, silent).
`--still 7.5 12 ...` writes PNG frames at those seconds instead, to check the layout.
"""
import functools
import math
import pathlib
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
RAW = ROOT / "docs" / "appstore" / "raw" / "en"
ICON = ROOT / "Tembra" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon.png"
OUT = ROOT / "docs" / "promo"
FONT = "/System/Library/Fonts/SFNS.ttf"

W, H, FPS = 1080, 1350, 30
DURATION = 30.0
BG_TOP, BG_BOTTOM = (13, 40, 33), (24, 72, 58)
WHITE, MINT, CREAM, MUTED = (246, 250, 246), (138, 218, 174), (232, 240, 220), (176, 205, 192)

SW = 450                      # screen width inside the phone
SH = round(SW * 2868 / 1320)  # 978
BEZEL = 16
PW, PH = SW + 2 * BEZEL, SH + 2 * BEZEL
PHONE_TOP = 318
PHONE_X = (W - PW) // 2

# Scene times (seconds)
T_HOOK, T_REC, T_TRANS, T_VOICE, T_SEARCH, T_PRIV, T_LANG, T_OUT = 3.2, 6.0, 9.8, 13.4, 16.8, 20.4, 23.8, 26.8


# ---------- easing ----------
def clamp(x, a=0.0, b=1.0):
    return max(a, min(b, x))


def prog(t, start, length):
    return clamp((t - start) / length)


def out_cubic(x):
    return 1 - (1 - x) ** 3


def in_cubic(x):
    return x ** 3


def in_out(x):
    return 4 * x ** 3 if x < 0.5 else 1 - (-2 * x + 2) ** 3 / 2


def out_back(x, s=1.7):
    x -= 1
    return 1 + (s + 1) * x ** 3 + s * x ** 2


# ---------- drawing helpers ----------
@functools.lru_cache(maxsize=None)
def font(size, weight):
    f = ImageFont.truetype(FONT, size)
    f.set_variation_by_axes([100, min(96, size), 400, weight])
    return f


@functools.lru_cache(maxsize=None)
def text_img(text, size, weight, color):
    f = font(size, weight)
    left, top, right, bottom = f.getbbox(text)
    img = Image.new("RGBA", (right - left + 8, bottom - top + 8), (0, 0, 0, 0))
    ImageDraw.Draw(img).text((4 - left, 4 - top), text, font=f, fill=color)
    return img


def with_alpha(img, alpha):
    if alpha >= 0.999:
        return img
    out = img.copy()
    out.putalpha(img.getchannel("A").point(lambda v: int(v * alpha)))
    return out


def paste_center(canvas, img, cx, cy, alpha=1.0, scale=1.0):
    if alpha <= 0.001:
        return
    if abs(scale - 1) > 0.001:
        img = img.resize((max(1, round(img.width * scale)), max(1, round(img.height * scale))), Image.BICUBIC)
    img = with_alpha(img, alpha)
    canvas.alpha_composite(img, (round(cx - img.width / 2), round(cy - img.height / 2)))


def rounded_mask(size, radius):
    mask = Image.new("L", size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius, fill=255)
    return mask


def background():
    grad = Image.linear_gradient("L").resize((W, H))
    bg = Image.composite(Image.new("RGB", (W, H), BG_BOTTOM), Image.new("RGB", (W, H), BG_TOP), grad).convert("RGBA")
    glow = Image.new("L", (W, H), 0)
    ImageDraw.Draw(glow).ellipse((W * 0.15, H * 0.25, W * 0.85, H * 0.8), fill=70)
    glow = glow.filter(ImageFilter.GaussianBlur(160))
    bg.paste(Image.new("RGBA", (W, H), (60, 140, 110, 255)), (0, 0), glow)
    return bg


# ---------- phone ----------
def phone(screen):
    body = Image.new("RGBA", (PW, PH), (0, 0, 0, 0))
    ImageDraw.Draw(body).rounded_rectangle((0, 0, PW - 1, PH - 1), 72, fill=(10, 14, 13, 255), outline=(70, 90, 82, 255), width=3)
    body.paste(screen.convert("RGB"), (BEZEL, BEZEL), rounded_mask((SW, SH), 58))
    return body


def load_screen(name):
    return Image.open(RAW / f"{name}.png").convert("RGB").resize((SW, SH), Image.LANCZOS)


def blank_below(screen, frac):
    """The transcript screen with its list area painted over, for the 'being transcribed' reveal."""
    img = screen.copy()
    color = img.getpixel((6, round(SH * 0.335)))
    ImageDraw.Draw(img).rectangle((0, round(SH * frac), SW, SH), fill=color)
    return img


def phone_shadow():
    sh = Image.new("L", (PW + 200, PH + 200), 0)
    ImageDraw.Draw(sh).rounded_rectangle((100, 130, 100 + PW, 130 + PH), 72, fill=150)
    sh = sh.filter(ImageFilter.GaussianBlur(40))
    img = Image.new("RGBA", sh.size, (2, 12, 9, 255))
    img.putalpha(sh)
    return img


# ---------- scene content ----------
HEADLINES = [
    (T_REC, T_TRANS, "Record with one press", "Even with the screen locked"),
    (T_TRANS, T_VOICE, "Transcribed on your iPhone", "Six languages, right on the device"),
    (T_VOICE, T_SEARCH, "Know who said what", "Up to 4 voices told apart and named"),
    (T_SEARCH, T_PRIV, "Find every word", "Search across all your transcripts"),
    (T_PRIV, T_LANG, "Private by design", "Face ID lock. Nothing sent to our servers."),
]
LANGS = ["English", "Français", "Deutsch", "Italiano", "Español", "Português"]
BARS = [0.30, 0.52, 0.78, 1.0, 0.78, 0.52, 0.30]


def draw_bars(canvas, t, cx, cy, height, appear, color=CREAM, bar_w=26, gap=22):
    if appear <= 0:
        return
    draw = ImageDraw.Draw(canvas)
    total = len(BARS) * bar_w + (len(BARS) - 1) * gap
    x0 = cx - total / 2
    for i, base in enumerate(BARS):
        a = out_back(clamp(appear * 1.6 - i * 0.09))
        wobble = 0.72 + 0.28 * math.sin(t * 5.2 + i * 0.9)
        h = max(bar_w, height * base * wobble * a)
        x = x0 + i * (bar_w + gap)
        draw.rounded_rectangle((x, cy - h / 2, x + bar_w, cy + h / 2), bar_w / 2, fill=color)


def headline(canvas, t):
    for start, end, title, sub in HEADLINES:
        if not (start - 0.1 <= t <= end + 0.1):
            continue
        a_in = out_cubic(prog(t, start, 0.4))
        a_out = 1 - in_cubic(prog(t, end - 0.22, 0.22))
        alpha = a_in * a_out
        dy = (1 - a_in) * 40 - (1 - a_out) * 30
        paste_center(canvas, text_img(title, 70, 700, WHITE), W / 2, 150 + dy, alpha)
        sub_in = out_cubic(prog(t, start + 0.15, 0.4))
        paste_center(canvas, text_img(sub, 38, 450, MUTED), W / 2, 232 + dy, sub_in * a_out)


def ring(canvas, cx, cy, t, color, period=1.1, r0=8, r1=46, width=5):
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    for k in (0, 0.5):
        p = ((t / period) + k) % 1
        r = r0 + (r1 - r0) * out_cubic(p)
        d.ellipse((cx - r, cy - r, cx + r, cy + r), outline=color + (int(255 * (1 - p)),), width=width)
    canvas.alpha_composite(layer)


class Video:
    def __init__(self):
        self.bg = background()
        self.shadow = phone_shadow()
        rec, trans, voices = load_screen("02-recording"), load_screen("04-transcript"), load_screen("05-voices")
        self.ph = {
            "rec": phone(rec),
            "trans": phone(trans),
            "trans_blank": phone(blank_below(trans, 0.345)),
            "voices": phone(voices),
            "library": phone(load_screen("01-library")),
            "search": phone(load_screen("06-search")),
            "settings": phone(load_screen("07-settings")),
        }
        icon = Image.open(ICON).convert("RGB").resize((260, 260), Image.LANCZOS)
        self.icon = Image.new("RGBA", icon.size, (0, 0, 0, 0))
        self.icon.paste(icon, (0, 0), rounded_mask(icon.size, 58))

    # Phone contents at time t, before zoom.
    def phone_image(self, t):
        p = self.ph
        def fade(a, b, start, length=0.3):
            return Image.blend(p[a], p[b], in_out(prog(t, start, length)))
        if t < T_TRANS:
            return p["rec"]
        if t < T_TRANS + 0.3:
            return fade("rec", "trans_blank", T_TRANS)
        if t < T_VOICE:
            reveal = in_out(prog(t, T_TRANS + 0.4, 2.2))
            y = BEZEL + round(SH * (0.345 + 0.655 * reveal))
            mask = Image.new("L", (PW, PH), 0)
            ImageDraw.Draw(mask).rectangle((0, 0, PW, y), fill=255)
            return Image.composite(p["trans"], p["trans_blank"], mask)
        if t < T_SEARCH:
            return fade("trans", "voices", T_VOICE)
        if t < T_SEARCH + 1.2:
            return fade("voices", "library", T_SEARCH)
        if t < T_PRIV:
            return fade("library", "search", T_SEARCH + 1.2, 0.35)
        return fade("search", "settings", T_PRIV)

    def screen_point(self, fx, fy, top, scale=1.0, anchor=None):
        x = PHONE_X + BEZEL + fx * SW
        y = top + BEZEL + fy * SH
        if anchor:
            ax, ay = anchor
            x = ax + (x - ax) * scale
            y = ay + (y - ay) * scale
        return x, y

    def frame(self, t):
        canvas = self.bg.copy()

        # 1. Intro: waveform bars, wordmark, tagline
        if t < T_HOOK + 0.2:
            out = 1 - in_cubic(prog(t, T_HOOK - 0.35, 0.4))
            draw_bars(canvas, t, W / 2, 560 - (1 - out) * 60, 300, prog(t, 0.1, 1.0) * out)
            a = out_cubic(prog(t, 0.9, 0.6)) * out
            paste_center(canvas, text_img("Tembra", 120, 700, WHITE), W / 2, 820 + (1 - a) * 40, a)
            b = out_cubic(prog(t, 1.4, 0.6)) * out
            paste_center(canvas, text_img("Record & transcribe meetings", 44, 450, MINT), W / 2, 920 + (1 - b) * 30, b)

        # 2. Hook
        if T_HOOK <= t < T_REC + 0.2:
            out = 1 - in_cubic(prog(t, T_REC - 0.35, 0.35))
            a = out_cubic(prog(t, T_HOOK + 0.05, 0.5)) * out
            paste_center(canvas, text_img("Stop taking notes.", 92, 700, WHITE), W / 2, 590 + (1 - a) * 50, a)
            b = out_cubic(prog(t, T_HOOK + 0.75, 0.5)) * out
            paste_center(canvas, text_img("Start listening.", 92, 700, MINT), W / 2, 720 + (1 - b) * 50, b)
            c = out_cubic(prog(t, T_HOOK + 1.4, 0.5)) * out
            draw_bars(canvas, t, W / 2, 900, 90, c, color=MINT, bar_w=14, gap=12)

        # 3-7. Phone scenes
        if T_REC <= t < T_LANG + 0.8:
            enter = out_cubic(prog(t, T_REC, 0.8))
            leave = in_cubic(prog(t, T_LANG, 0.7))
            top = PHONE_TOP + (1 - enter) * 1100 + leave * 1200
            img = self.phone_image(t)

            zoom_in = in_out(prog(t, T_VOICE + 0.4, 0.8))
            zoom_out = in_out(prog(t, T_SEARCH - 0.45, 0.5))
            scale = 1 + 0.38 * zoom_in * (1 - zoom_out)
            anchor = self.screen_point(0.62, 0.45, top)

            sh = self.shadow
            if scale > 1.001:
                img = img.resize((round(PW * scale), round(PH * scale)), Image.BICUBIC)
                sh = sh.resize((round(sh.width * scale), round(sh.height * scale)), Image.BILINEAR)
            px = anchor[0] + (PHONE_X - anchor[0]) * scale
            py = anchor[1] + (top - anchor[1]) * scale
            py += max(0.0, top - 18 - py)  # zoom grows downward, never over the headline
            canvas.alpha_composite(sh, (round(px - 100 * scale), round(py - 100 * scale)))
            canvas.alpha_composite(img, (round(px), round(py)))

            if T_REC + 0.9 <= t < T_TRANS:
                ring(canvas, *self.screen_point(0.055, 0.815, top), t, (255, 69, 58))
            if T_PRIV + 0.6 <= t < T_LANG:
                ring(canvas, *self.screen_point(0.885, 0.212, top), t, MINT, r0=26, r1=70, width=6)
            headline(canvas, t)

        # 8. Languages
        if T_LANG + 0.3 <= t < T_OUT + 0.2:
            out = 1 - in_cubic(prog(t, T_OUT - 0.35, 0.35))
            a = out_cubic(prog(t, T_LANG + 0.35, 0.5)) * out
            paste_center(canvas, text_img("6 languages", 110, 700, WHITE), W / 2, 420 + (1 - a) * 40, a)
            paste_center(canvas, text_img("transcribed on the device", 44, 450, MUTED), W / 2, 520 + (1 - a) * 40, a)
            for i, name in enumerate(LANGS):
                b = out_back(prog(t, T_LANG + 0.7 + i * 0.16, 0.45)) * out
                col, row = i % 2, i // 2
                cx, cy = W / 2 + (col - 0.5) * 420, 700 + row * 140
                pill = Image.new("RGBA", (360, 104), (0, 0, 0, 0))
                ImageDraw.Draw(pill).rounded_rectangle((0, 0, 359, 103), 52, fill=(255, 255, 255, 30), outline=MINT + (255,), width=3)
                label = text_img(name, 46, 600, WHITE)
                pill.alpha_composite(label, ((360 - label.width) // 2, (104 - label.height) // 2))
                paste_center(canvas, pill, cx, cy, clamp(b), 0.6 + 0.4 * clamp(b))

        # 9. Outro
        if t >= T_OUT:
            a = out_back(prog(t, T_OUT + 0.1, 0.6))
            paste_center(canvas, self.icon, W / 2, 470, clamp(a * 1.5), 0.5 + 0.5 * a)
            b = out_cubic(prog(t, T_OUT + 0.5, 0.5))
            paste_center(canvas, text_img("Tembra", 110, 700, WHITE), W / 2, 700 + (1 - b) * 40, b)
            c = out_cubic(prog(t, T_OUT + 0.8, 0.5))
            paste_center(canvas, text_img("Record & transcribe meetings", 44, 450, MINT), W / 2, 790 + (1 - c) * 30, c)
            d = out_cubic(prog(t, T_OUT + 1.2, 0.5))
            badge = Image.new("RGBA", (560, 110), (0, 0, 0, 0))
            ImageDraw.Draw(badge).rounded_rectangle((0, 0, 559, 109), 55, fill=WHITE + (255,))
            label = text_img("Free on the App Store", 44, 650, BG_TOP)
            badge.alpha_composite(label, ((560 - label.width) // 2, (110 - label.height) // 2))
            paste_center(canvas, badge, W / 2, 960 + (1 - d) * 30, d)
            e = out_cubic(prog(t, T_OUT + 1.5, 0.5))
            paste_center(canvas, text_img("iPhone · iOS 26", 36, 450, MUTED), W / 2, 1070, e)

        return canvas.convert("RGB")


def main():
    video = Video()
    OUT.mkdir(parents=True, exist_ok=True)
    if len(sys.argv) > 2 and sys.argv[1] == "--still":
        for s in sys.argv[2:]:
            path = OUT / f"still-{float(s):05.1f}.png"
            video.frame(float(s)).save(path)
            print(path)
        return
    target = OUT / "tembra-x-en.mp4"
    ffmpeg = subprocess.Popen([
        "ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS),
        "-i", "-", "-c:v", "libx264", "-preset", "slow", "-crf", "18", "-pix_fmt", "yuv420p",
        "-movflags", "+faststart", str(target)], stdin=subprocess.PIPE)
    frames = round(DURATION * FPS)
    for n in range(frames):
        ffmpeg.stdin.write(video.frame(n / FPS).tobytes())
        if n % 150 == 0:
            print(f"{n}/{frames}", flush=True)
    ffmpeg.stdin.close()
    ffmpeg.wait()
    print(target)


if __name__ == "__main__":
    main()
