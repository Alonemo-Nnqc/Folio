#!/usr/bin/env python3
"""Puts a window capture on the wallpaper, centred: the README's and the website's screenshots.

    compose.py <window.png> <out.jpg|out.webp> [--wallpaper <image>]
    compose.py <window.png> <out.webp> --bare [--width 1300]


<window.png> is a window as the screen shows it, with its rounded corners and its shadow on a transparent background
(Folio's `-FolioPreviewWindowShot`, see capture.sh). Every picture comes out the same: 2400 × 1600 (3:2), the
wallpaper filling it, the window 79% of its width (at most 80% of its height) in the middle. With --bare, just the
window without its shadow (transparent corners), for the website's sections that frame it themselves.
"""
import argparse
import os
import sys

from PIL import Image

WIDTH, HEIGHT = 2400, 1600
WINDOW_WIDTH, WINDOW_HEIGHT = 0.79, 0.80
DEFAULT_WALLPAPER = os.path.expanduser("~/Library/Application Support/CleanShot/SequoiaLight.png")


def cover(image: Image.Image, width: int, height: int) -> Image.Image:
    """The image scaled to fill width × height, cut to it around its middle."""
    scale = max(width / image.width, height / image.height)
    resized = image.resize((round(image.width * scale), round(image.height * scale)), Image.LANCZOS)
    left, top = (resized.width - width) // 2, (resized.height - height) // 2
    return resized.crop((left, top, left + width, top + height))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("window")
    parser.add_argument("output")
    parser.add_argument("--wallpaper", default=DEFAULT_WALLPAPER)
    parser.add_argument("--bare", action="store_true")
    parser.add_argument("--width", type=int, default=1300)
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
