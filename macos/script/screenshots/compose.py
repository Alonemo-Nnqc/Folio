#!/usr/bin/env python3
"""Puts a window capture on the wallpaper, centred: the README's and the website's screenshots.

    compose.py <window.png> <out.jpg|out.webp> [--wallpaper <image>]
    compose.py <window.png> <out.webp> --bare [--width 1300]
    compose.py <render.png> <out.jpg|out.webp> --frame 16

<window.png> is a window as the screen shows it, with its rounded corners and its shadow on a transparent background
(Folio's `-FolioPreviewWindowShot`, see capture.sh). Every picture comes out the same: 2400 × 1600 (3:2), the
wallpaper filling it, the window 79% of its width (at most 80% of its height) in the middle. With --bare, just the
window without its shadow (transparent corners). With --frame <radius>, the input is an opaque rendering without a
window's corners or shadow (Folio for Windows' interface from a headless browser): it gets rounded corners, a hairline
edge and a shadow first.
"""
import argparse
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

WIDTH, HEIGHT = 2400, 1600
WINDOW_WIDTH, WINDOW_HEIGHT = 0.79, 0.80
DEFAULT_WALLPAPER = os.path.expanduser("~/Library/Application Support/CleanShot/SequoiaLight.png")


def cover(image: Image.Image, width: int, height: int) -> Image.Image:
    """The image scaled to fill width × height, cut to it around its middle."""
    scale = max(width / image.width, height / image.height)
    resized = image.resize((round(image.width * scale), round(image.height * scale)), Image.LANCZOS)
    left, top = (resized.width - width) // 2, (resized.height - height) // 2
    return resized.crop((left, top, left + width, top + height))


def framed(render: Image.Image, radius: int) -> Image.Image:
    """An opaque rendering as a window: rounded corners, a hairline edge, a soft shadow below it."""
    width, height = render.size
    pad = max(width, height) // 14
    mask = Image.new("L", (width, height), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, width - 1, height - 1), radius, fill=255)
    body = render.convert("RGBA")
    edge = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    ImageDraw.Draw(edge).rounded_rectangle((0, 0, width - 1, height - 1), radius, outline=(0, 0, 0, 46), width=2)
    body.alpha_composite(edge)
    body.putalpha(mask)
    shadow = Image.new("L", (width + 2 * pad, height + 2 * pad), 0)
    shadow.paste(mask, (pad, pad + pad // 4))
    shadow = shadow.filter(ImageFilter.GaussianBlur(pad / 2.6)).point(lambda a: a * 115 // 255)
    window = Image.merge("RGBA", (Image.new("L", shadow.size, 0),) * 3 + (shadow,))
    window.alpha_composite(body, (pad, pad))
    return window


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("window")
    parser.add_argument("output")
    parser.add_argument("--wallpaper", default=DEFAULT_WALLPAPER)
    parser.add_argument("--bare", action="store_true")
    parser.add_argument("--width", type=int, default=1300)
    parser.add_argument("--frame", type=int, default=0)
    args = parser.parse_args()

    if args.bare:
        window = Image.open(args.window).convert("RGBA")
        body = window.getchannel("A").point(lambda a: 255 if a >= 250 else 0).getbbox()
        if not body:
            print("no window in", args.window, file=sys.stderr)
            return 1
        window = window.crop(body)
        window = window.resize((args.width, round(window.height * args.width / window.width)), Image.LANCZOS)
        window.save(args.output, "WEBP", quality=88, method=6)
        return 0

    canvas = cover(Image.open(args.wallpaper).convert("RGB"), WIDTH, HEIGHT).convert("RGBA")
    window = Image.open(args.window).convert("RGBA")
    if args.frame:
        window = framed(window, args.frame)
    # The window's own body (opaque), apart from its shadow, sets its size and place.
    body = window.getchannel("A").point(lambda a: 255 if a >= 250 else 0).getbbox()
    if not body:
        print("no window in", args.window, file=sys.stderr)
        return 1
    body_width, body_height = body[2] - body[0], body[3] - body[1]
    scale = min(WIDTH * WINDOW_WIDTH / body_width, HEIGHT * WINDOW_HEIGHT / body_height)
    window = window.resize((round(window.width * scale), round(window.height * scale)), Image.LANCZOS)
    centre_x = (body[0] + body_width / 2) * scale
    centre_y = (body[1] + body_height / 2) * scale
    canvas.alpha_composite(window, (round(WIDTH / 2 - centre_x), round(HEIGHT / 2 - centre_y)))

    picture = canvas.convert("RGB")
    if args.output.endswith(".webp"):
        picture.save(args.output, "WEBP", quality=86, method=6)
    else:
        picture.save(args.output, "JPEG", quality=88, optimize=True, progressive=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
