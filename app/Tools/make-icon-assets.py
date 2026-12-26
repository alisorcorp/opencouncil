#!/usr/bin/env python3
"""Builds app/Council/Icons.xcassets from the SVG packs and the avatar PNGs in app/Icons.

Each SVG becomes a template image set (tinted by SwiftUI, vector data preserved). Names are the file name
without the numeric id; when a pack has several icons with the same base name they are numbered in id order:
chat, chat-2, chat-3, ... Run again after adding icons. Prints the name → source mapping.
"""
import json, pathlib, re, shutil, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "Icons"
DST = ROOT / "Council" / "Icons.xcassets"
LOGO = SRC / "logo-2027.svg"

def main() -> int:
    files = sorted(SRC.rglob("*.svg"), key=lambda p: (re.sub(r"-\d+$", "", p.stem), int(re.search(r"(\d+)$", p.stem).group(1)) if re.search(r"(\d+)$", p.stem) else 0))
    if not files:
        sys.exit(f"no SVGs under {SRC}")
    if DST.exists():
        shutil.rmtree(DST)
    DST.mkdir(parents=True)
    (DST / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2))
    seen: dict[str, int] = {}
    mapping = []
    for f in files:
        if f == LOGO:
            continue
        base = re.sub(r"-\d+$", "", f.stem)
        seen[base] = seen.get(base, 0) + 1
        name = base if seen[base] == 1 else f"{base}-{seen[base]}"
        iset = DST / f"{name}.imageset"
        iset.mkdir()
        shutil.copy(f, iset / f"{name}.svg")
        (iset / "Contents.json").write_text(json.dumps({
            "images": [{"filename": f"{name}.svg", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1},
            "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"},
        }, indent=2))
        mapping.append((name, str(f.relative_to(SRC))))
    # Avatars: 64 px PNGs in Icons/avatars, one per member name (claude, codex, deepseek, gemini) plus user.
    # Full-colour, so no template intent; declared 2x so they render at 32 pt without upscaling.
    for f in sorted((SRC / "avatars").glob("*.png")):
        name = f"avatar-{f.stem}"
        iset = DST / f"{name}.imageset"
        iset.mkdir()
        shutil.copy(f, iset / f"{name}@2x.png")
        (iset / "Contents.json").write_text(json.dumps({
            "images": [{"filename": f"{name}@2x.png", "idiom": "universal", "scale": "2x"}],
            "info": {"author": "xcode", "version": 1},
        }, indent=2))
        mapping.append((name, str(f.relative_to(SRC))))
    # Preserve the designer's paths. Asset Catalog's SVG renderer needs the fills
    # on the shapes themselves. Use the same gold in both modes and darken the letters on light.
    iset = DST / "opencouncil-logo.imageset"
    iset.mkdir()
    svg = LOGO.read_text()
    colours = dict(re.findall(r"\.([\w-]+)\s*\{\s*fill:\s*(#[\da-fA-F]+);", svg))
    svg = re.sub(r"(?m)^[ \t]*<defs>.*?</defs>[ \t]*\n?", "", svg, flags=re.S)
    svg = re.sub(r'class="([\w-]+)"', lambda m: f'fill="{colours[m[1]]}"', svg)
    (iset / "council-dark.svg").write_text(svg)
    light = svg.replace('fill="#fff"', 'fill="#101011"')
    (iset / "council-light.svg").write_text(light)
    (iset / "Contents.json").write_text(json.dumps({
        "images": [
            {"filename": "council-light.svg", "idiom": "universal"},
            {"appearances": [{"appearance": "luminosity", "value": "dark"}],
             "filename": "council-dark.svg", "idiom": "universal"},
        ],
        "info": {"author": "xcode", "version": 1},
        "properties": {"preserves-vector-representation": True, "template-rendering-intent": "original"},
    }, indent=2))
    mapping.append(("opencouncil-logo", LOGO.name))

    # Brand colours. AccentColor is what AppKit tints system controls with, so it has to live in the catalog
    # (project.yml points ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME at it); the rest of the palette lives
    # in Palette.swift. Deep teal on light, the wordmark’s mint on charcoal.
    def color_set(name: str, light: str, dark: str) -> None:
        def components(hex_value: str) -> dict:
            return {"alpha": "1.000", "blue": f"0x{hex_value[4:6]}", "green": f"0x{hex_value[2:4]}", "red": f"0x{hex_value[0:2]}"}
        cset = DST / f"{name}.colorset"
        cset.mkdir()
        (cset / "Contents.json").write_text(json.dumps({
            "colors": [
                {"color": {"color-space": "srgb", "components": components(light)}, "idiom": "universal"},
                {"appearances": [{"appearance": "luminosity", "value": "dark"}],
                 "color": {"color-space": "srgb", "components": components(dark)}, "idiom": "universal"},
            ],
            "info": {"author": "xcode", "version": 1},
        }, indent=2))
        mapping.append((name, f"#{light} / #{dark}"))

    color_set("AccentColor", "007267", "52DAC7")

    for name, src in mapping:
        print(f"{name:40s} {src}")
    print(f"\n{len(mapping)} asset entries in {DST.relative_to(ROOT)}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
