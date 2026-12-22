#!/usr/bin/env python3
"""Converts Lensfun's lens database into Compositor/Resources/LensProfiles.bin, which Camera Raw's lens profiles are read from.

    git clone --depth 1 https://github.com/lensfun/lensfun <folder>
    python3 -I scripts/make-lens-profiles.py <folder>/data/db Compositor/Resources/LensProfiles.bin

The database is by the Lensfun project's contributors, under CC BY-SA 3.0 (https://creativecommons.org/licenses/by-sa/3.0/),
and so is the file this makes from it. Every number is kept as Lensfun itself reads it, a 32-bit float; left out are comments,
names in languages other than English, lenses with no measurements, makers' other spellings, and the attributes nothing here
reads (real-focal, which Lensfun's own formulas cancel out for these models).

The XML is taken as untrusted: a file with an entity declaration, an element or attribute not known here, or a number out of
range stops the conversion.

The file: "LNP1", then an xz stream of, all little-endian,
    7 x uint32   how many strings, mounts, cameras, lenses, distortions, fringings and vignettings there are
    uint32, UTF-8   the strings, a newline after each, and their length in bytes first
    mounts       uint16 name, uint16 count, count x uint16: the mounts whose lenses fit it too
    cameras      uint16 maker, model, name shown, mount; float32 crop factor
    lenses       uint16 maker, model, name shown; uint8 kind (0 rectilinear, 1 fisheye, 2 other), uint8 count, count x uint16 mounts;
                 float32 crop factor, aspect ratio, shortest and longest focal length, widest aperture (0: not known);
                 3 x uint16 how many distortions, fringings and vignettings are its own, the next ones of each
    distortions  uint8 model each (0 ptlens, 1 poly3, 2 poly5), then the columns focal length, a, b, c (k1, 0, 0; k1, k2, 0)
    fringings    the columns focal length, vr, vb, cr, cb, br, bb (the linear model's kr and kb are vr and vb)
    vignettings  the columns focal length, aperture, distance, k1, k2, k3
A column is its numbers' lowest bytes, then their next and so on: alike bytes together pack smaller.
"""
import glob
import lzma
import math
import os
import re
import struct
import sys
import xml.etree.ElementTree as ElementTree

# One spelling for a maker the database has under several.
MAKERS = {
    "nikon corporation": "Nikon", "leica camera ag": "Leica", "carl zeiss": "Zeiss", "ricoh imaging company": "Ricoh",
    "ricoh imaging company, ltd.": "Ricoh", "olympus corporation": "Olympus", "olympus imaging corp.": "Olympus",
    "olympus optical co.,ltd": "Olympus", "casio computer co.,ltd": "Casio", "casio computer co.,ltd.": "Casio",
    "eastman kodak company": "Kodak", "konica minolta camera, inc.": "Konica Minolta", "minolta co., ltd.": "Minolta",
    "pentax corporation": "Pentax", "asahi optical co.,ltd": "Pentax", "samsung techwin": "Samsung", "samsung techwin co.": "Samsung",
    "seiko epson corp.": "Epson", "lg mobile": "LG", "schneider-kreuznach": "Schneider", "meke": "Meike",
}
KINDS = {None: 0, "rectilinear": 0, "fisheye": 1, "equisolid": 1, "stereographic": 1, "panoramic": 2}
MODELS = {"ptlens": 0, "poly3": 1, "poly5": 2}


def text(element):
    value = " ".join((element.text or "").split())
    if not value or len(value) > 200 or not value.isprintable():
        raise SystemExit("not a name: %r" % element.text)
    return value


def number(value, low, high):
    result = float(value)
    if not math.isfinite(result) or not low <= result <= high:
        raise SystemExit("out of range: %s" % value)
    return result


def ratio(value):
    if ":" in value:
        across, down = value.split(":")
        return number(across, 0.1, 100) / number(down, 0.1, 100)
    return number(value, 0.2, 5)


def only(element, tags, attributes=()):
    unknown = [child.tag for child in element if child.tag not in tags] + [name for name in element.attrib if name not in attributes]
    if unknown:
        raise SystemExit("not known in <%s>: %s" % (element.tag, ", ".join(unknown)))


def names(element, tag):
    """The name in the photo's metadata, and the one to show: the database's English one when it has it."""
    found = element.findall(tag)
    own = next((e for e in found if "lang" not in e.attrib), found[0])
    shown = next((e for e in found if e.get("lang") == "en"), own)
    return text(own), text(shown)


def maker(element):
    found = names(element, "maker")[0]
    return MAKERS.get(found.lower(), found)


def reach(element, model, focals, apertures):
    """The focal lengths a lens has and its widest aperture: as given, else from its name, else from what was measured."""
    low = high = widest = 0.0
    focal, aperture = element.find("focal"), element.find("aperture")
    if focal is not None:
        low = number(focal.get("min", focal.get("value")), 0.5, 5000)
        high = number(focal.get("max", focal.get("value")), 0.5, 5000)
    else:
        named = re.search(r"(\d+(?:\.\d+)?)(?:\s*[-–]\s*(\d+(?:\.\d+)?))?\s*mm", model)
        if named:
            low = float(named.group(1))
            high = float(named.group(2) or named.group(1))
        # A name that says nothing, or something else ("+ 1.4x"), gives way to the measurements.
        if focals and not (named and low <= min(focals) * 1.05 and high >= max(focals) * 0.95 and low <= high):
            low, high = min(focals), max(focals)
    if aperture is not None:
        widest = number(aperture.get("min", aperture.get("value")), 0.5, 100)
    elif apertures:
        widest = min(apertures)
    return low, high, widest


def main(folder, target):
    strings, order = {}, []

    def string(value):
        if value not in strings:
            strings[value] = len(order)
            order.append(value)
        return strings[value]

    mounts, cameras, lenses = {}, [], []
    distortions, fringings, vignettings = [], [], []
    files = sorted(glob.glob(os.path.join(folder, "*.xml")))
    if not files:
        raise SystemExit("no database in " + folder)
    for path in files:
        with open(path, "rb") as file:
            source = file.read()
        if b"<!ENTITY" in source:
            raise SystemExit("an entity declaration in " + path)
        root = ElementTree.fromstring(source)
        only(root, ("mount", "camera", "lens"), ("version",))
        if root.tag != "lensdatabase" or root.get("version") != "2":
            raise SystemExit("not version 2 of the database: " + path)
        for element in root:
            if element.tag == "mount":
                only(element, ("name", "compat"))
                mounts[names(element, "name")[0]] = [text(e) for e in element.findall("compat")]
            elif element.tag == "camera":
                only(element, ("maker", "model", "variant", "mount", "cropfactor"))
                model, shown = names(element, "model")
                cameras.append((maker(element), model, shown, text(element.find("mount")),
                                number(element.findtext("cropfactor"), 0.2, 20)))
            else:
                only(element, ("maker", "model", "mount", "type", "cropfactor", "aspect-ratio", "focal", "aperture", "calibration"))
                calibration = element.find("calibration")
                if calibration is None or not len(calibration):
                    continue
                only(calibration, ("distortion", "tca", "vignetting"))
                own = ([], [], [])
                for entry in calibration:
                    only(entry, (), ("model", "focal", "real-focal", "a", "b", "c", "k1", "k2", "k3", "vr", "vb", "cr", "cb",
                                     "br", "bb", "kr", "kb", "aperture", "distance"))
                    focal = number(entry.get("focal"), 0.5, 5000)

                    def value(name, usual=0.0, low=-40, high=40):
                        return number(entry.get(name, usual), low, high)
                    model = entry.get("model")
                    if entry.tag == "distortion":
                        terms = {"ptlens": ("a", "b", "c"), "poly3": ("k1",), "poly5": ("k1", "k2")}[model]
                        own[0].append([MODELS[model], focal] + [value(t, 0, -1, 1) for t in terms] + [0.0] * (3 - len(terms)))
                    elif entry.tag == "tca":
                        red, blue = {"poly3": ("vr", "vb"), "linear": ("kr", "kb")}[model]
                        own[1].append([focal, value(red, 1, 0.9, 1.1), value(blue, 1, 0.9, 1.1)]
                                      + [value(t, 0, -0.1, 0.1) if model == "poly3" else 0.0 for t in ("cr", "cb", "br", "bb")])
                    else:
                        if model != "pa":
                            raise SystemExit("not known: vignetting model " + str(model))
                        own[2].append([focal, value("aperture", None, 0.5, 200), value("distance", None, 0.001, 100000),
                                       value("k1"), value("k2"), value("k3")])
                # Of a lens measured with two models Lensfun reads the first's measurements only.
                own[0][:] = [entry for entry in own[0] if entry[0] == own[0][0][0]]
                model, shown = names(element, "model")
                focals = [e[1] for e in own[0]] + [e[0] for e in own[1]] + [e[0] for e in own[2]]
                aspect = element.findtext("aspect-ratio")
                lenses.append((maker(element), model, model if shown in ("fixed lens", "fixed") else shown,
                               KINDS[element.findtext("type")], [text(e) for e in element.findall("mount")],
                               number(element.findtext("cropfactor"), 0.2, 20), ratio(aspect) if aspect else 1.5,
                               reach(element, model, focals, [e[1] for e in own[2]]), [len(list) for list in own]))
                distortions += own[0]
                fringings += own[1]
                vignettings += own[2]

    data = bytearray()
    for name in sorted(mounts):
        fits = [m for m in mounts[name] if m != "Generic"]
        data += struct.pack("<HH%dH" % len(fits), string(name), len(fits), *(string(m) for m in fits))
    for made, model, shown, mount, crop in cameras:
        data += struct.pack("<4Hf", string(made), string(model), string(shown), string(mount), crop)
    for made, model, shown, kind, fits, crop, aspect, (low, high, widest), counts in lenses:
        data += struct.pack("<3HBB%dH" % len(fits), string(made), string(model), string(shown), kind, len(fits), *(string(m) for m in fits))
        data += struct.pack("<5f3H", crop, aspect, low, high, widest, *counts)

    def columns(rows):
        out = bytearray()
        for column in zip(*rows):
            packed = struct.pack("<%df" % len(column), *column)
            for plane in range(4):
                out += packed[plane::4]
        return out
    data += bytes(entry[0] for entry in distortions) + columns([entry[1:] for entry in distortions])
    data += columns(fringings) + columns(vignettings)
    if len(order) > 65535:
        raise SystemExit("too many names")
    table = "".join(value + "\n" for value in order).encode("utf-8")
    head = struct.pack("<8I", len(order), len(mounts), len(cameras), len(lenses), len(distortions), len(fringings), len(vignettings), len(table))
    packed = lzma.compress(head + table + bytes(data), format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC32, preset=9 | lzma.PRESET_EXTREME)
    with open(target, "wb") as file:
        file.write(b"LNP1" + packed)
    print("%d cameras, %d lenses, %d mounts; %d distortions, %d fringings, %d vignettings; %d bytes, %d unpacked"
          % (len(cameras), len(lenses), len(mounts), len(distortions), len(fringings), len(vignettings), len(packed) + 4, len(head) + len(table) + len(data)))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    main(sys.argv[1], sys.argv[2])
