import json
from pathlib import Path

tokens = json.loads((Path(__file__).parent.parent / "shared/design-tokens/eekr.json").read_text())
names = ["Midnight", "Nord", "Sakura", "Forest", "Cyber", "Ocean", "Lavender",
         "Crimson", "Mocha", "Snow", "Graphite", "Sunset"]
assert tokens["themeOrder"] == names
assert set(tokens["themes"]) == set(names)


def luminance(rgb):
    assert len(rgb) == 6
    channels = [int(rgb[i:i + 2], 16) / 255 for i in [0, 2, 4]]
    linear = [v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4 for v in channels]
    return sum(value * weight for value, weight in zip(linear, [.2126, .7152, .0722]))


for name, preset in {**tokens["themes"], "baseDark": {"appearance":"dark"}, "baseLight": {"appearance":"light"}}.items():
    assert preset["appearance"] in {"light", "dark"}, name
    palette = tokens[preset["appearance"]] | preset
    for background in ["background", "surface", "raised"]:
        for foreground in ["text", "muted", "accent"]:
            low, high = sorted([luminance(palette[background]), luminance(palette[foreground])])
            assert (high + .05) / (low + .05) >= 4.5, (name, background, foreground)
