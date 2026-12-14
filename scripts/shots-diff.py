#!/usr/bin/env python3
"""Compares two folders of board pictures (BoardSpaceShots, BOARD_SHOTS_OUT) pixel by pixel.

  scripts/shots-diff.py <before> <after> [--pair a.png b.png ...]

Prints one line per picture that differs or is missing, then the count. Exit 0 only when every
picture of <before> is in <after> with the same pixels. Reads PNGs through `sips`, which every
Mac has, so it needs no packages."""
import os, subprocess, sys, tempfile


def pixels(path):
    """The picture as raw BMP bytes: the same pixels give the same bytes."""
    with tempfile.TemporaryDirectory() as d:
        out = os.path.join(d, "p.bmp")
        r = subprocess.run(["/usr/bin/sips", "-s", "format", "bmp", path, "--out", out], capture_output=True)
        if r.returncode != 0:
            raise ValueError("sips could not read %s" % path)
        with open(out, "rb") as f:
            return f.read()


def differ(a, b):
    """None when the two pictures have the same pixels, else why not."""
    x, y = pixels(a), pixels(b)
    if len(x) != len(y):
        return "another size"
    n = sum(1 for i in range(0, len(x), 4) if x[i:i + 4] != y[i:i + 4])
    return None if n == 0 else "%d pixels differ" % n


def main(argv):
    if len(argv) >= 4 and argv[1] == "--pair":
        why = differ(argv[2], argv[3])
        print(why or "same")
        return 1 if why else 0
    if len(argv) != 3:
        print(__doc__)
        return 2
    before, after = argv[1], argv[2]
    names = sorted(n for n in os.listdir(before) if n.endswith(".png"))
    bad = 0
    for n in names:
        other = os.path.join(after, n)
        why = "missing" if not os.path.isfile(other) else differ(os.path.join(before, n), other)
        if why:
            bad += 1
            print("%s: %s" % (n, why))
    print("%d of %d pictures differ" % (bad, len(names)))
    return 1 if bad or not names else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
