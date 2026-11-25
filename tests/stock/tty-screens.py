# /// script
# requires-python = ">=3.10"
# dependencies = ["pyte==0.8.2", "pillow==11.3.0"]
# ///
"""Run a scenario in a terminal Emacs and save PNG snapshots of its screen.

    uv run tests/stock/tty-screens.py OUT_DIR -- emacs -Q -nw -L REPO -l SCENARIO.el

Emacs runs in a pseudo-terminal of COLUMNS x LINES (env T3_TTY_SIZE, default 150x45). The
scenario asks for a snapshot by writing NAME to the file in $T3_SCREEN_REQUEST; this harness
waits for the screen to go quiet, renders OUT_DIR/NAME.png, and deletes the request file as
the acknowledgement. Emacs's stderr (where the scenario prints PASS/FAIL lines) goes to this
process's stderr. Exit status is Emacs's.
"""
import fcntl
import os
import pty
import select
import struct
import subprocess
import sys
import termios
import time

import pyte
from PIL import Image, ImageDraw, ImageFont

FONT = "/System/Library/Fonts/Menlo.ttc"
FALLBACK = "/System/Library/Fonts/Supplemental/Arial Unicode.ttf"
SIZE = 15
# Light palette for the 16 ANSI colours (xterm-like, readable on white).
BASE16 = ["000000", "c91b00", "00a600", "a68b00", "0225c7", "b200b2", "00a6b2", "bfbfbf",
          "686868", "ff6e67", "2cb31a", "c7b100", "5f6eff", "ff77ff", "00a6b2", "ffffff"]
NAMES = {"black": 0, "red": 1, "green": 2, "brown": 3, "yellow": 3, "blue": 4, "magenta": 5,
         "cyan": 6, "white": 7}


def xterm256(index):
    if index < 16:
        return BASE16[index]
    if index < 232:
        index -= 16
        steps = [0, 95, 135, 175, 215, 255]
        return "%02x%02x%02x" % (steps[index // 36], steps[(index // 6) % 6], steps[index % 6])
    level = 8 + (index - 232) * 10
    return "%02x%02x%02x" % (level, level, level)


def colour(value, default, bold=False):
    if value == "default":
        return default
    if value in NAMES:
        index = NAMES[value] + (8 if bold and NAMES[value] < 8 else 0)
        return "#" + BASE16[index]
    if value.startswith("bright"):
        return "#" + BASE16[NAMES.get(value[6:], 7) + 8]
    if len(value) == 6:
        return "#" + value
    return default


def render(screen, path):
    font = ImageFont.truetype(FONT, SIZE)
    bold_font = ImageFont.truetype(FONT, SIZE, index=1)
    fallback = ImageFont.truetype(FALLBACK, SIZE)
    notdef = {False: bytes(font.getmask("\U0010FFFD")), True: bytes(bold_font.getmask("\U0010FFFD"))}
    cell_w = font.getlength("M")
    cell_h = int(SIZE * 1.3)
    image = Image.new("RGB", (int(cell_w * screen.columns) + 16, cell_h * screen.lines + 16), "#ffffff")
    draw = ImageDraw.Draw(image)
    for y in range(screen.lines):
        row = screen.buffer[y]
        for x in range(screen.columns):
            char = row[x]
            fg = colour(char.fg, "#1a1a1a", char.bold)
            bg = colour(char.bg, "#ffffff")
            if char.reverse:
                fg, bg = bg, fg
            px, py = 8 + x * cell_w, 8 + y * cell_h
            if bg != "#ffffff":
                draw.rectangle([px, py, px + cell_w, py + cell_h], fill=bg)
            if char.data and char.data != " ":
                face = bold_font if char.bold else font
                # Menlo draws a .notdef box for glyphs it lacks; fall back like a terminal would.
                mask = face.getmask(char.data)
                if not mask.getbbox() or bytes(mask) == notdef[face is bold_font]:
                    face = fallback
                draw.text((px, py + 2), char.data, font=face, fill=fg)
            if char.underscore:
                draw.line([px, py + cell_h - 2, px + cell_w, py + cell_h - 2], fill=fg)
    cursor = screen.cursor
    if not cursor.hidden:
        px, py = 8 + cursor.x * cell_w, 8 + cursor.y * cell_h
        draw.rectangle([px, py, px + cell_w, py + cell_h], outline="#d0021b", width=2)
    image.save(path)


def main():
    out = sys.argv[1]
    command = sys.argv[sys.argv.index("--") + 1:]
    os.makedirs(out, exist_ok=True)
    columns, lines = (int(v) for v in os.environ.get("T3_TTY_SIZE", "150x45").split("x"))
    request = os.path.join(out, ".request")
    if os.path.exists(request):
        os.remove(request)
    screen = pyte.Screen(columns, lines)
    stream = pyte.ByteStream(screen)
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", lines, columns, 0, 0))
    env = dict(os.environ, TERM="xterm-256color", T3_SCREEN_REQUEST=request, COLUMNS=str(columns), LINES=str(lines))
    proc = subprocess.Popen(command, stdin=slave, stdout=slave, stderr=sys.stderr, env=env,
                            start_new_session=True)
    os.close(slave)
    last_output = time.time()
    saved = []
    while True:
        ready, _, _ = select.select([master], [], [], 0.05)
        if ready:
            try:
                data = os.read(master, 65536)
            except OSError:
                data = b""
            if data:
                stream.feed(data)
                last_output = time.time()
            elif proc.poll() is not None:
                break
        if os.path.exists(request) and time.time() - last_output > 0.4:
            with open(request) as handle:
                name = handle.read().strip() or "screen"
            path = os.path.join(out, name + ".png")
            render(screen, path)
            saved.append(path)
            os.remove(request)
        if proc.poll() is not None and not ready:
            break
    status = proc.wait()
    print("screenshots: " + " ".join(os.path.basename(p) for p in saved), file=sys.stderr)
    sys.exit(status)


if __name__ == "__main__":
    main()
