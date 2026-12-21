"""Regenerate BIDSwiz's bundled references from an AFNI binary directory.

Usage: python3 scripts/extract-defacer.py ~/abin
Only for maintainers. The app does not run Python or AFNI.
"""
import array
import gzip
import struct
import sys
from pathlib import Path

resources = Path(__file__).resolve().parents[1] / "BIDSwiz/Modalities/MRI/Resources"


def extract(name, frame, output, step=1, binary=False):
    with gzip.open(Path(sys.argv[1]) / (name + ".nii.gz")) as src:
        h = bytearray(src.read(352))
        x, y, z = struct.unpack_from("<3h", h, 42)
        offset, scale, bias = struct.unpack_from("<3f", h, 108)
        assert struct.unpack_from("<2h", h, 70) == (4, 16) and scale in (0, 1) and not bias
        assert struct.unpack_from("<3f", h, 80) == (1, 1, 1)
        src.seek(int(offset) + frame * x * y * z * 2)
        data = memoryview(src.read(x * y * z * 2)).cast("h")
        assert len(data) == x * y * z and sys.byteorder == "little"
    dims = [(n - 1) // step + 1 for n in (x, y, z)]
    struct.pack_into("<8h", h, 40, 3, *dims, 1, 1, 1, 1)
    struct.pack_into("<3f", h, 80, step, step, step)
    struct.pack_into("<f", h, 108, 352)
    for i in range(3):
        struct.pack_into("<f", h, 280 + i * 20, step)
    h[148:228] = bytes(80)
    h[348:] = bytes(4)
    if binary:
        # Rebuild frame 1 from the filled shell in frame 0 using AFNI's
        # adjunct_refacer_make_master_addendum2 v1.1. The July 1 2026
        # distribution has the older, shallower frame 1 in the 2.1 file.
        # 3dcalc y is posterior-positive. Include the negative outer shell.
        assert (x, y, z) == (193, 379, 363)
        assert struct.unpack_from("<12f", h, 280) == (1, 0, 0, -96, 0, 1, 0, -182, 0, 0, 1, -198)
        struct.pack_into("<2h", h, 70, 2, 8)
        payload = bytearray(len(data))
        for k in range(z):
            start = k * x * y
            if k - 198 < -90:
                payload[start:start + x*y] = bytes([1]) * (x*y)
            elif k - 198 < -5:
                first = start + (182 - 59 + 1) * x
                end = start + x * y
                payload[first:end] = bytes(v != 0 for v in data[first:end])
    else:
        payload = array.array("h")
        for k in range(0, z, step):
            for j in range(0, y, step):
                start = x * (j + y * k)
                payload.extend(data[start:start + x:step])
    with gzip.GzipFile(resources / ("defacer-" + output + ".nii.gz"), "wb", mtime=0) as dest:
        dest.write(h)
        dest.write(payload)


extract("MNI152_2009_template_SSW", 1, "head", step=2)
extract("MNI152_2009_template_SSW", 2, "weight", step=2)
extract("afni_refacer_shell_sym_2.1", 0, "mask", binary=True)
