#!/usr/bin/env python3
"""probe-raf.py — structural probe for Fujifilm RAF test fixtures.

Reports, using only the Python standard library:
  * file size, MD5 and SHA-256 (compared against the expected hashes of
    the owner's X-H2S samples when they match by filename),
  * the RAF header signature/version and embedded camera model,
  * the embedded-preview JPEG (offset, pixel dimensions, byte length),
  * the EXIF thumbnail JPEG, and
  * the principal EXIF fields (make/model/software, orientation,
    exposure time, f-number, ISO, focal length, lens, capture time).

Nothing is modified: fixtures are read-only inputs. This script exists
so the D-RAW-1 evidence (docs/15, docs/fixtures/xh2s-raf.md) can be
reproduced on any machine with python3 — no macOS toolchain required.
The macOS-side decode evidence (CIRAWFilter) comes from the
fixture-gated tests in PHOTOTests.

Usage:
    python3 scripts/probe-raf.py [file.raf ...]
Default: every *.RAF in PHOTO-fixtures/ (or $PHOTO_FIXTURES_DIR).
"""
import hashlib
import os
import struct
import sys

# Expected hashes for the owner's DSCF6374–6376.RAF samples
# (Google Drive md5Checksum values; SHA-256 computed at intake).
EXPECTED = {
    "DSCF6374.RAF": {
        "bytes": 25005648,
        "md5": "cfdd123b2eea9415470cca3c2c2c17dd",
        "sha256": "d3b768b65e4dd2bbef9c32962dd41d3f683d5d2703998cb09c99f89e55db640d",
    },
    "DSCF6375.RAF": {
        "bytes": 24844320,
        "md5": "4a3933920413a2b8feb8bf1e6888a2e4",
        "sha256": "ae938401a12f7910cde84d6100411d44f61e53c59b5c6aeb9dc343d98becfd2a",
    },
    "DSCF6376.RAF": {
        "bytes": 25212192,
        "md5": "df5a4e39d96608c2c8d03f39200dde24",
        "sha256": "d94a2144d255fecbcf815cc17174befcbbcf21cd24f9467442605caec6c67763",
    },
}

TYPES = {1: ("B", 1), 2: ("s", 1), 3: ("H", 2), 4: ("I", 4), 5: ("II", 8),
         7: ("B", 1), 9: ("i", 4), 10: ("ii", 8), 11: ("f", 4), 12: ("d", 8)}


def jpeg_dims(data, off):
    """(width, height) from the first SOF0/1/2 segment, or None."""
    i = off + 2
    n = len(data)
    while i < n - 1:
        if data[i] != 0xFF:
            return None
        marker = data[i + 1]
        if marker in (0xC0, 0xC1, 0xC2):
            if i + 9 <= n:
                h, w = struct.unpack(">HH", data[i + 5:i + 9])
                return (w, h)
            return None
        if marker in (0xDA, 0xD9):
            return None
        if i + 4 > n:
            return None
        ln = struct.unpack(">H", data[i + 2:i + 4])[0]
        if ln < 2:
            return None
        i += 2 + ln
    return None


def jpeg_true_len(data, off):
    """Byte length of the JPEG at `off` by walking its segments and
    entropy-coded scan (FF00 stuffing and restart markers handled)."""
    i = off + 2
    n = len(data)
    while i < n - 1:
        if data[i] != 0xFF:
            return None
        m = data[i + 1]
        if m == 0xDA:  # SOS: header length, then entropy data
            ln = struct.unpack(">H", data[i + 2:i + 4])[0]
            i += 2 + ln
            while i < n - 1:
                if data[i] == 0xFF:
                    nxt = data[i + 1]
                    if nxt == 0x00 or 0xD0 <= nxt <= 0xD7:
                        i += 2
                        continue
                    if nxt == 0xD9:
                        return i + 2 - off
                    break
                i += 1
            continue
        ln = struct.unpack(">H", data[i + 2:i + 4])[0]
        i += 2 + ln
    return None


def parse_tiff(data, base):
    """Minimal TIFF/EXIF reader: returns (IFD0, ExifIFD) dicts tag->value."""
    endian = "<" if data[base:base + 2] == b"II" else ">"
    ifd0off = struct.unpack(endian + "I", data[base + 4:base + 8])[0]

    def read_ifd(off):
        entries = {}
        if off == 0 or base + off + 2 > len(data):
            return entries
        count = struct.unpack(endian + "H", data[base + off:base + off + 2])[0]
        for k in range(count):
            e = base + off + 2 + k * 12
            if e + 12 > len(data):
                break
            tag, typ, cnt = struct.unpack(endian + "HHI", data[e:e + 8])
            raw4 = data[e + 8:e + 12]
            fmt, sz = TYPES.get(typ, ("B", 1))
            total = sz * cnt
            src = raw4 if total <= 4 else data[base + struct.unpack(endian + "I", raw4)[0]:][:total]
            try:
                if typ == 2:
                    val = src.split(b"\x00")[0].decode("utf-8", "replace")
                elif typ == 5:
                    val = [struct.unpack(endian + "II", src[i * 8:i * 8 + 8]) for i in range(cnt)]
                elif typ == 10:
                    val = [struct.unpack(endian + "ii", src[i * 8:i * 8 + 8]) for i in range(cnt)]
                elif cnt == 1:
                    val = struct.unpack(endian + fmt, src[:sz])[0]
                else:
                    val = list(struct.unpack(endian + fmt * cnt, src[:total]))
            except Exception as exc:  # malformed entry: report, don't die
                val = "<err %s>" % exc
            entries[tag] = val
        return entries

    ifd0 = read_ifd(ifd0off)
    exif = read_ifd(ifd0[34665]) if isinstance(ifd0.get(34665), int) else {}
    return ifd0, exif


def ratio(v):
    if isinstance(v, list) and v and isinstance(v[0], tuple):
        num, den = v[0]
        return (num / den) if den else float("nan")
    return v


def probe(path):
    data = open(path, "rb").read()
    name = os.path.basename(path)
    print("== %s (%d bytes)" % (name, len(data)))

    exp = EXPECTED.get(name)
    if exp:
        md5 = hashlib.md5(data).hexdigest()
        sha = hashlib.sha256(data).hexdigest()
        ok = (len(data) == exp["bytes"] and md5 == exp["md5"] and sha == exp["sha256"])
        print("   hashes: md5=%s sha256=%s... %s" % (md5, sha[:16], "MATCH" if ok else "MISMATCH vs intake record"))
    else:
        print("   md5=%s sha256=%s" % (hashlib.md5(data).hexdigest(), hashlib.sha256(data).hexdigest()))

    header = data[:16].decode("ascii", "replace")
    version = data[16:20].decode("ascii", "replace")
    model_at = data.find(b"X-H2S")
    print("   RAF header: %r version=%r model-at=%d" % (header, version, model_at))

    # Embedded preview JPEGs: SOF-bearing SOIs above a plausible size.
    previews = []
    i = 0
    while True:
        j = data.find(b"\xff\xd8\xff", i)
        if j < 0:
            break
        dims = jpeg_dims(data, j)
        ln = jpeg_true_len(data, j) if dims else None
        if dims and ln and ln > 4096:
            previews.append((j, dims, ln))
        i = j + 3
    for off, dims, ln in previews:
        kind = "preview" if dims[0] > 1000 else "thumbnail"
        print("   %s JPEG @%d: %dx%d, %d bytes" % (kind, off, dims[0], dims[1], ln))

    # EXIF lives in the APP1 of the main preview (TIFF header shortly after SOI).
    tiff_at = data.find(b"II*\x00", 148)
    if tiff_at < 0:
        tiff_at = data.find(b"MM\x00*", 148)
    if tiff_at >= 0:
        ifd0, exif = parse_tiff(data, tiff_at)
        print("   Make=%r Model=%r Software=%r" % (ifd0.get(271), ifd0.get(272), ifd0.get(305)))
        print("   Orientation=%r DateTime=%r PixelXDimension=%r PixelYDimension=%r" % (
            ifd0.get(274), ifd0.get(306), exif.get(40962), exif.get(40963)))
        print("   ExposureTime=1/%gs FNumber=f/%g ISO=%r FocalLength=%gmm Lens=%r" % (
            1.0 / ratio(exif.get(33434)) if ratio(exif.get(33434)) else -1,
            ratio(exif.get(33437)) or -1,
            exif.get(34855),
            ratio(exif.get(37386)) or -1,
            exif.get(42036)))
    print()


def main():
    if len(sys.argv) > 1:
        paths = sys.argv[1:]
    else:
        root = os.environ.get("PHOTO_FIXTURES_DIR") or os.path.join(os.path.dirname(__file__), "..", "PHOTO-fixtures")
        paths = [os.path.join(root, n) for n in sorted(os.listdir(root)) if n.lower().endswith(".raf")]
        if not paths:
            print("No .RAF fixtures found in %s" % root)
            print("Place the owner's samples there (git-ignored; see docs/fixtures/xh2s-raf.md).")
            return 1
    for p in paths:
        probe(p)
    return 0


if __name__ == "__main__":
    sys.exit(main())
