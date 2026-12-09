"""Export platform icons and render the checked-in SVG artwork."""

import argparse
import io
import json
import shutil
import struct
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps
from resvg_py import svg_to_bytes

ROOT = Path(__file__).resolve().parents[1]
APP_SIZES = (16, 20, 24, 32, 40, 48, 64, 128, 256, 512, 1024)
ICO_SIZES = (16, 20, 24, 32, 40, 48, 64, 256)
ICONSET_SLOTS = tuple((size, scale) for size in (16, 32, 128, 256, 512) for scale in (1, 2))
SCALES = (("1x", "", 2), ("1.5x", "@1.5x", 3), ("2x", "@2x", 4))
THEMES = ("light", "dark")
BACKGROUNDS = ("#FFFFFF", "#EBECF0", "#1E1F22", "#2B2D30")
TEMPLATE_COLORS = ("#6C707E", "#868A91")
STATUS_NAMES = {
    "error", "warning", "info", "success", "inspection-ok", "bulb",
    "breakpoint", "breakpoint-conditional", "breakpoint-disabled",
    *(f"spinner-{frame}" for frame in range(1, 9)),
}


def asset_path(path):
    return path.relative_to(ROOT).as_posix()


def read_icon(path):
    with Image.open(path) as image:
        if image.format != "PNG" or image.mode != "RGBA":
            raise ValueError(f"{path}: expected a 32-bit RGBA PNG")
        return image.copy()


def render(source, target, size, *, template=False):
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(svg_to_bytes(svg_path=str(source), width=size, height=size))
    verify_png(target, size, template=template)


def verify_png(target, size, *, template=False):
    image = read_icon(target)
    alpha = image.getchannel("A")
    if image.size != (size, size) or alpha.getextrema()[0] != 0 or not alpha.getbbox():
        raise ValueError(f"{target}: bad dimensions, empty icon, or missing transparency")
    if template:
        black = Image.new("RGB", image.size)
        black.paste(image.convert("RGB"), mask=alpha.point(lambda value: 255 if value else 0))
        if black.getbbox():
            raise ValueError(f"{target}: template includes a non-black visible pixel")


def render_scales(source, target, size, *, template=False):
    files = {}
    for scale, suffix, multiplier in SCALES:
        output = target.with_stem(target.stem + suffix)
        render(source, output, size * multiplier // 2, template=template)
        files[scale] = asset_path(output)
    return files


def write_ico(target, pngs):
    target.parent.mkdir(parents=True, exist_ok=True)
    payloads = [(size, path.read_bytes()) for size, path in pngs.items()]
    offset = 6 + 16 * len(payloads)
    with target.open("wb") as ico:
        ico.write(struct.pack("<HHH", 0, 1, len(payloads)))
        for size, data in payloads:
            entry_size = size % 256
            ico.write(struct.pack("<BBBBHHII", entry_size, entry_size, 0, 0, 1, 32, len(data), offset))
            offset += len(data)
        for _, data in payloads:
            ico.write(data)

    with Image.open(target) as ico:
        expected = {(size, size) for size in pngs}
        if ico.ico.sizes() != expected:
            raise ValueError(f"{target}: incorrect ICO sizes")
        for size, source in pngs.items():
            decoded = ico.ico.getimage((size, size)).convert("RGBA")
            if decoded.tobytes() != read_icon(source).tobytes():
                raise ValueError(f"{target}: embedded {size}px image differs from its source")


def app_canvas(artwork, tile_size, *, shadow=False):
    tile = ImageOps.contain(artwork, (tile_size, tile_size), Image.Resampling.LANCZOS)
    canvas = Image.new("RGBA", (1024, 1024))
    x = (canvas.width - tile.width) // 2
    y = (canvas.height - tile.height) // 2
    if shadow:
        shadow_alpha = Image.new("L", canvas.size)
        shadow_alpha.paste(tile.getchannel("A").point(lambda value: round(value * 0.32)), (x, y + 16))
        shadow_layer = Image.new("RGBA", canvas.size, "#142856")
        shadow_layer.putalpha(shadow_alpha.filter(ImageFilter.GaussianBlur(19)))
        canvas.alpha_composite(shadow_layer)
    canvas.alpha_composite(tile, (x, y))
    return canvas


def export_app_png(canvas, target, size):
    target.parent.mkdir(parents=True, exist_ok=True)
    canvas.resize((size, size), Image.Resampling.LANCZOS).save(target, optimize=True)
    verify_png(target, size)


def build_app():
    app = ROOT / "AppIcon"
    master_path = app / "AppIcon-generated.png"
    legacy = {
        "standard": app / "AppIcon.svg",
        "small": app / "AppIcon-small.svg",
        "macos": app / "AppIcon-macos.svg",
    }
    master = read_icon(master_path)
    # Measure the tile without near-transparent pixels outside the silhouette.
    artwork_bounds = master.getchannel("A").point(lambda value: 255 if value >= 4 else 0).getbbox()
    if artwork_bounds is None:
        raise ValueError(f"{master_path}: no visible artwork")
    left, top, right, bottom = artwork_bounds
    artwork = master.crop((
        max(0, left - 2), max(0, top - 2),
        min(master.width, right + 2), min(master.height, bottom + 2),
    ))
    windows_canvas = app_canvas(artwork, 956)
    macos_canvas = app_canvas(artwork, 824, shadow=True)
    pngs = {}
    for size in APP_SIZES:
        output = app / "png" / f"{size}.png"
        export_app_png(windows_canvas, output, size)
        pngs[size] = output

    concepts = {}
    for source in sorted((app / "concepts").glob("*.svg")):
        output = source.with_suffix(".png")
        render(source, output, 128)
        concepts[source.stem] = {"svg": asset_path(source), "png": asset_path(output)}

    ico = app / "windows" / "ChillIt.ico"
    write_ico(ico, {size: pngs[size] for size in ICO_SIZES})

    mac_files = {}
    iconset = app / "macos" / "AppIcon.iconset"
    for size, scale in ICONSET_SLOTS:
        suffix = "" if scale == 1 else "@2x"
        output = iconset / f"icon_{size}x{size}{suffix}.png"
        export_app_png(macos_canvas, output, size * scale)
        mac_files[output.stem] = asset_path(output)
    mac = {"iconset": mac_files}
    iconutil = shutil.which("iconutil")
    if iconutil:
        icns = iconset.with_suffix(".icns")
        subprocess.run([iconutil, "-c", "icns", str(iconset), "-o", str(icns)], check=True)
        mac["icns"] = asset_path(icns)

    return {
        "name": "chillit",
        "type": "original",
        "baseSize": 1024,
        "source": asset_path(master_path),
        "generationPrompt": asset_path(app / "generation-prompt.txt"),
        "legacySvg": {key: asset_path(value) for key, value in legacy.items()},
        "png": {str(size): asset_path(path) for size, path in pngs.items()},
        "windows": {"ico": asset_path(ico), "sizes": list(ICO_SIZES)},
        "macos": mac,
        "concepts": concepts,
    }


def glyph_size(name):
    if name.startswith("window-"):
        return 10
    if name == "close":
        return 12
    if name.startswith("tool-"):
        return 20
    return 16


def require_exact_names(paths, expected, label):
    actual = {path.stem for path in paths}
    if actual != expected:
        raise ValueError(f"{label}: missing {sorted(expected - actual)}, extra {sorted(actual - expected)}")


def require_grid(source, size):
    if ET.parse(source).getroot().get("viewBox") != f"0 0 {size} {size}":
        raise ValueError(f"{source}: expected a {size}px square artboard")


def build_glyphs():
    folder = ROOT / "Icons"
    sources = sorted((folder / "svg").glob("*.svg"))
    if not STATUS_NAMES.issubset({source.stem for source in sources}):
        raise ValueError("Template set is missing a status glyph")
    tabs = {}
    for source in sources:
        name = source.stem
        size = glyph_size(name)
        require_grid(source, size)
        variants = {}
        for theme in THEMES:
            colored = folder / "status-svg" / theme / source.name
            if colored.exists():
                require_grid(colored, size)
                variants[theme] = {
                    "type": "original",
                    "svg": asset_path(colored),
                    "png": render_scales(colored, folder / "status" / theme / source.with_suffix(".png").name, size),
                }
        tabs[name] = {
            "name": name,
            "type": "template",
            "baseSize": size,
            "svg": asset_path(source),
            "png": render_scales(source, folder / "png" / source.with_suffix(".png").name, size, template=True),
            **({"variants": variants} if variants else {}),
        }
    for theme in THEMES:
        require_exact_names((folder / "status-svg" / theme).glob("*.svg"), STATUS_NAMES, f"{theme} statuses")
    return list(tabs.values())


def build_file_icons():
    folder = ROOT / "FileIcons"
    mapping = json.loads((folder / "mapping.json").read_text(encoding="utf-8"))
    for theme in THEMES:
        require_exact_names((folder / "svg" / theme).glob("*.svg"), set(mapping), f"{theme} file icons")
    entries = []
    for name, matches in mapping.items():
        variants = {}
        for theme in THEMES:
            source = folder / "svg" / theme / f"{name}.svg"
            require_grid(source, 16)
            variants[theme] = {
                "svg": asset_path(source),
                "png": render_scales(source, folder / "png" / theme / f"{name}.png", 16),
            }
        entries.append({"name": name, "type": "original", "baseSize": 16, **matches, "variants": variants})
    return entries


def icon_for_preview(entry, theme):
    variant = entry.get("variants", {}).get(theme)
    png = (variant or entry)["png"]
    image = read_icon(ROOT / png["1x"])
    if entry["type"] == "template" and not variant:
        tint = TEMPLATE_COLORS[THEMES.index(theme)]
        colored = Image.new("RGBA", image.size, tint)
        colored.putalpha(image.getchannel("A"))
        return colored
    return image


def preview_app_entries(app):
    standard = {
        "name": "ChillIt · Windows", "type": "original",
        "png": {"1x": app["png"]["16"]},
    }
    macos = {
        "name": "ChillIt · macOS", "type": "original",
        "png": {"1x": app["macos"]["iconset"]["icon_16x16"]},
    }
    concepts = []
    for name, files in app["concepts"].items():
        data = svg_to_bytes(svg_path=str(ROOT / files["svg"]), width=16, height=16)
        concepts.append({"name": name, "concept16": data})
    return [standard, macos, *concepts]


def build_preview(app, glyphs, files):
    template_only = [{**entry, "variants": {}} for entry in glyphs]
    colored_status = [{
        "name": entry["name"],
        "type": "original",
        "variants": entry["variants"],
    } for entry in glyphs if "variants" in entry]
    groups = [
        ("App icon and concepts", preview_app_entries(app)),
        ("UI glyphs · template", template_only),
        ("Statuses and breakpoints · original", colored_status),
        ("File types and folders · original", files),
    ]

    columns, tile_width, tile_height, margin = 3, 368, 134, 20
    section_top = 37
    canvas_width = 2 * margin + columns * tile_width
    canvas_height = 92 + margin + sum(
        section_top + ((len(items) + columns - 1) // columns) * tile_height for _, items in groups
    )
    sheet = Image.new("RGB", (canvas_width, canvas_height), "#D6DBE5")
    draw = ImageDraw.Draw(sheet)
    heading = ImageFont.load_default(size=24)
    section = ImageFont.load_default(size=16)
    label = ImageFont.load_default(size=13)
    secondary = ImageFont.load_default(size=12)
    draw.text((margin, 15), "ChillIt IDE icons", font=heading, fill="#182130")
    draw.text((margin, 52), "Native size at top · 4x nearest-neighbor below · white, light gray, dark, and dark gray",
              font=secondary, fill="#374461")
    y = 82
    swatch_width = 86
    for title, items in groups:
        draw.text((margin, y), title, font=section, fill="#182130")
        y += section_top
        for index, entry in enumerate(items):
            top = y + (index // columns) * tile_height
            left = margin + (index % columns) * tile_width
            draw.text((left + 2, top), entry["name"], font=label, fill="#182130")
            for swatch_index, palette in enumerate(BACKGROUNDS):
                theme = THEMES[swatch_index // 2]
                sx, sy = left + swatch_index * (swatch_width + 3), top + 21
                draw.rounded_rectangle((sx, sy, sx + swatch_width, sy + 109), radius=4, fill=palette)
                if "concept16" in entry:
                    with Image.open(io.BytesIO(entry["concept16"])) as original:
                        icon = original.convert("RGBA")
                else:
                    icon = icon_for_preview(entry, theme)
                sheet.paste(icon, (sx + (swatch_width - icon.width) // 2, sy + 4), icon)
                large = ImageOps.scale(icon, 4, resample=Image.Resampling.NEAREST)
                sheet.paste(large, (sx + (swatch_width - large.width) // 2, sy + 25 + (82 - large.height) // 2), large)
        y += ((len(items) + columns - 1) // columns) * tile_height
    sheet.save(ROOT / "preview.png", optimize=True)


def validate_manifest(manifest):
    def walk(node):
        if isinstance(node, dict):
            for value in node.values():
                yield from walk(value)
        elif isinstance(node, list):
            for value in node:
                yield from walk(value)
        elif isinstance(node, str) and ("/" in node or node == "preview.png"):
            yield node

    for relative in walk(manifest):
        path = ROOT / relative
        if not path.is_file():
            raise ValueError(f"Manifest references a missing file: {relative}")

    recorded_images = {value for value in walk(manifest) if value.endswith(".png")}
    actual_images = {
        asset_path(path)
        for directory in ("AppIcon", "Icons", "FileIcons")
        for path in (ROOT / directory).rglob("*.png")
    }
    actual_images.add("preview.png")
    if recorded_images != actual_images:
        raise ValueError(f"Manifest PNG mismatch: {sorted(recorded_images ^ actual_images)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--group", choices=("app", "ui", "files", "all"), default="all")
    args = parser.parse_args()
    app = build_app() if args.group in ("app", "all") else None
    glyphs = build_glyphs() if args.group in ("ui", "all") else None
    files = build_file_icons() if args.group in ("files", "all") else None
    if args.group == "all":
        build_preview(app, glyphs, files)
        manifest = {
            "schemaVersion": 1,
            "scales": {"1x": 1, "1.5x": 1.5, "2x": 2},
            "preview": "preview.png",
            "app": app,
            "interface": glyphs,
            "fileIcons": files,
        }
        validate_manifest(manifest)
        (ROOT / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        print(f"Rendered {len(glyphs)} UI glyphs, {len(files)} file/folder icons, and app icons.")


if __name__ == "__main__":
    main()
