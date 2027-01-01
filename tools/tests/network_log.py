"""Separate the five known Godot 4.8 editor diagnostics from game errors."""
import re

_DUPLICATE = re.compile(
    r"ERROR: Object '(?:Terrain3D(?:Mesh|Texture)Asset' already has member '(?:get|set)_name"
    r"|Terrain3DRegion' already has member 'duplicate)'\."
)


def gameplay_log(text):
    if not re.search(r"(?m)^Godot Engine v4\.8\.stable\b", text):
        return text
    lines = text.splitlines()
    known = [line for line in lines if _DUPLICATE.fullmatch(line)]
    if known:
        print(f"Godot 4.8: {len(known)} Terrain3D duplicate bindings (see engine log)")
    return "\n".join(line for line in lines if not _DUPLICATE.fullmatch(line))
