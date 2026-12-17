#!/usr/bin/env python3
"""Compose Resources/AppIcon.icns from Resources/icon-symbol.png (rendered from an SF Symbol)."""
import os, subprocess, tempfile
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = 2048

# Diagonal gradient background.
yy, xx = np.mgrid[0:S, 0:S].astype(np.float32)
t = np.clip((xx + yy) / (2 * S), 0, 1)
c0 = np.array([22, 72, 190], dtype=np.float32)
c1 = np.array([0, 176, 170], dtype=np.float32)
grad = c0[None, None, :] * (1 - t[..., None]) + c1[None, None, :] * t[..., None]
arr = np.zeros((S, S, 4), dtype=np.uint8)
arr[..., :3] = grad.astype(np.uint8)
arr[..., 3] = 255

# Rounded-square mask (macOS-style continuous corner approximated by big radius).
mask = Image.new("L", (S, S), 0)
d = ImageDraw.Draw(mask)
inset = 76
d.rounded_rectangle([inset, inset, S - inset, S - inset], radius=430, fill=255)
base = Image.fromarray(arr, "RGBA")
base.putalpha(mask)

# Soft highlight top-left.
highlight = Image.new("L", (S, S), 0)
hd = ImageDraw.Draw(highlight)
hd.ellipse([-S * 0.25, -S * 0.35, S * 0.75, S * 0.5], fill=70)
highlight = highlight.filter(ImageFilter.GaussianBlur(180))
highlight = Image.composite(highlight, Image.new("L", (S, S), 0), mask)
white = Image.new("RGBA", (S, S), (255, 255, 255, 0))
white.putalpha(highlight)
base = Image.alpha_composite(base, white)

# Symbol with soft shadow.
symbol_path = os.path.join(ROOT, "Resources", "icon-symbol.png")
symbol = Image.open(symbol_path).convert("RGBA")
# Render the symbol white, keeping its alpha channel.
sym_arr = np.array(symbol)
sym_arr[..., :3] = 255
symbol = Image.fromarray(sym_arr, "RGBA")
target = int(S * 0.56)
ratio = target / max(symbol.size)
symbol = symbol.resize((int(symbol.size[0] * ratio), int(symbol.size[1] * ratio)), Image.LANCZOS)
alpha = symbol.getchannel("A")
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
shadow_alpha = Image.new("L", (S, S), 0)
sx = (S - symbol.size[0]) // 2
sy = (S - symbol.size[1]) // 2
shadow_alpha.paste(alpha, (sx, sy + 26))
shadow_alpha = shadow_alpha.filter(ImageFilter.GaussianBlur(24)).point(lambda v: int(v * 0.38))
shadow.putalpha(shadow_alpha)
base = Image.alpha_composite(base, shadow)

layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
layer.paste(symbol, (sx, sy), symbol)
base = Image.alpha_composite(base, layer)

icon = base.resize((1024, 1024), Image.LANCZOS)
png_path = os.path.join(ROOT, "Resources", "icon-1024.png")
icon.save(png_path)

iconset = os.path.join(ROOT, ".build", "AppIcon.iconset")
os.makedirs(iconset, exist_ok=True)
for size, name in [(16, "icon_16x16.png"), (32, "icon_16x16@2x.png"), (32, "icon_32x32.png"),
                   (64, "icon_32x32@2x.png"), (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
                   (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"), (512, "icon_512x512.png"),
                   (1024, "icon_512x512@2x.png")]:
    subprocess.run(["sips", "-z", str(size), str(size), png_path, "--out", os.path.join(iconset, name)],
                   check=True, stdout=subprocess.DEVNULL)
icns = os.path.join(ROOT, "Resources", "AppIcon.icns")
subprocess.run(["iconutil", "-c", "icns", iconset, "-o", icns], check=True)
print("wrote", png_path, "and", icns)
