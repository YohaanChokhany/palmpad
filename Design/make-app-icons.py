"""Writes the two Icon Composer documents: Palmpad's gel pad (2026-11-29). A soft pad with
ripples spreading from a touch, the macOS pointer on the touch. The iPhone icon is blue
with white shapes; the Mac icon has the colours inverted.

    python3 Design/make-app-icons.py

Render a preview with Icon Composer's tool:
    "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" \\
        PalmpadiOS/AppIcon.icon --export-image --output-file out.png --platform iOS \\
        --rendition Default --width 1024 --height 1024 --scale 1
"""
import json, os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TIP_X, TIP_Y, SCALE = 470, 470, 13.0   # pointer tip (and the touch) on the 1024 pt canvas
# The macOS pointer outline, tip at the origin, in pointer units.
OUTLINE = [(0, 0), (0, 28), (6.5, 22), (10.5, 31.5), (14.5, 29.8), (10.6, 20.6), (19.5, 20.6)]
PAD = (170, 230, 684, 564, 110)         # x, y, width, height, corner radius
BLUE_FILL = "display-p3:0.24000,0.35000,0.93000,1.00000"
WHITE_FILL = "srgb:1.00000,1.00000,1.00000,1.00000"
BLUE_GLYPH = "#3D5AED"
DARK_POINTER = BLUE_FILL                                      # the icon's blue
DARK_SOFT = "display-p3:0.52000,0.62000,1.00000,1.00000"      # mid blue, for the dot and rings
DARK_PAD = "display-p3:0.16000,0.21000,0.48000,1.00000"       # deep blue: the pad stays behind


def svg(body):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{body}</svg>\n'


def pointer(color):
    path = "M" + " L".join(f"{TIP_X + x * SCALE:.1f} {TIP_Y + y * SCALE:.1f}" for x, y in OUTLINE) + " Z"
    # A stroke of the same colour with round joins softens the corners.
    return svg(f'<path d="{path}" fill="{color}" stroke="{color}" stroke-width="26" stroke-linejoin="round"/>')


def touch(color):
    return svg(f'<circle cx="{TIP_X}" cy="{TIP_Y}" r="80" fill="{color}" fill-opacity="0.4"/>')


def ripples(color):
    return svg(f'<circle cx="{TIP_X}" cy="{TIP_Y}" r="135" fill="none" stroke="{color}" stroke-opacity="0.3" stroke-width="18"/>'
               f'<circle cx="{TIP_X}" cy="{TIP_Y}" r="200" fill="none" stroke="{color}" stroke-opacity="0.16" stroke-width="18"/>')


def pad(color, opacity):
    x, y, w, h, r = PAD
    return svg(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{color}" fill-opacity="{opacity}"/>')


def layer(name, dark=None):
    entry = {"image-name": f"{name}.svg", "name": name}
    if dark:
        entry["fill-specializations"] = [{"appearance": "dark", "value": {"solid": dark}}]
    return entry


def write(folder, fill, glyph, pad_opacity):
    base = os.path.join(ROOT, folder, "AppIcon.icon")
    assets = os.path.join(base, "Assets")
    os.makedirs(assets, exist_ok=True)
    for old in os.listdir(assets):
        os.remove(os.path.join(assets, old))
    for name, body in [("pointer", pointer(glyph)), ("touch", touch(glyph)),
                       ("ripples", ripples(glyph)), ("pad", pad(glyph, pad_opacity))]:
        with open(os.path.join(assets, f"{name}.svg"), "w") as f:
            f.write(body)
    doc = {
        "fill": {"solid": fill},
        # First group is drawn on top. In dark mode iOS draws its own black icon; the pointer
        # keeps the icon's blue and the softer shapes a lighter blue, so they stay apart.
        "groups": [
            {"layers": [layer("pointer", DARK_POINTER)],
             "shadow": {"kind": "neutral", "opacity": 0.4},
             "translucency": {"enabled": True, "value": 0.15}},
            {"layers": [layer("touch", DARK_SOFT), layer("ripples", DARK_SOFT)],
             "shadow": {"kind": "neutral", "opacity": 0.15},
             "translucency": {"enabled": True, "value": 0.3}},
            # The pad: gel under glass.
            {"layers": [layer("pad", DARK_PAD)],
             "shadow": {"kind": "neutral", "opacity": 0.2},
             "translucency": {"enabled": True, "value": 0.4}},
        ],
        "supported-platforms": {"squares": "shared"},
    }
    with open(os.path.join(base, "icon.json"), "w") as f:
        json.dump(doc, f, indent=2)
        f.write("\n")


write("PalmpadiOS", BLUE_FILL, "#FFFFFF", 0.22)
write("PalmpadMac", WHITE_FILL, BLUE_GLYPH, 0.14)
