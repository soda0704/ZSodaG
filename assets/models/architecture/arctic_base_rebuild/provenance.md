# Rebuilt NorthernLab exterior

Authored locally in Blender for NorthernLab, 6 November 2026. The previous envelope and its source files are retained separately. Dimensions follow `blender/arctic_base_exterior_shell/reference_measurements.json`; no interior layout changes.

Blue painted metal PBR source: **Blue Metal Plate**, Rob Tuytel / Poly Haven, https://polyhaven.com/a/blue_metal_plate . Licence: **CC0**, https://polyhaven.com/license . Downloaded 2K maps are in `pbr/`. Pale paint is a colour remap of the scanned diffuse, not a new scan. Normal and roughness remain aligned with the same scanned surface; the Godot wall shader offsets all three maps together.

Snow on the roofs uses the project's user-supplied Snow006 material. Its existing source and licensing information remain applicable. Antenna meshes are reused from the project's existing `selected_antennas_reduced.blend`; no new licence is inferred for those assets. All newly constructed walls, roofs, flashings, canopy and gate geometry were authored for this project.

The editable shell is in `blender/arctic_base_game/Arctic_base_game.blend`. The game uses `arctic_base_rebuild.glb` and the exterior art scene at `scenes/art/base/exterior/arctic_base_exterior_shell.tscn`. On re-export, bake the Blender finish graphs into glTF-compatible maps, keep the concrete UVs on the wall polygons and preserve the roof atlas UVs. Keep texture filenames lowercase and leave position compression disabled so coincident borders on adjacent material surfaces stay aligned. Reimport the GLB and run `tools/authoring/connect_rebuilt_shell.gd` to refresh the collision from `Polar_Envelope`.

The rib and flashing material uses ambientCG [Metal 032](https://ambientcg.com/view?id=Metal032). The base and seals use [Rubber 004](https://ambientcg.com/view?id=Rubber004). The 1K color, OpenGL normal and roughness maps are packed in the Blender source and the GLB under the [ambientCG CC0 license](https://docs.ambientcg.com/license/).

The garage shutter is separate because its existing cooperative controller, AnimationPlayer, handles and moving collision belong to `scenes/objects/garage/garage_gate.tscn`. The visual scene hides the former blockout, retains its named state nodes and mounts `garage_shutter.glb` inside the existing ClosedState.


The current finish uses three additional CC0 scans from Poly Haven. Rusty Metal Sheet (Amal Kumar, https://polyhaven.com/a/rusty_metal_sheet) supplies the facade and roof grain. Metal Plate 02 (Rob Tuytel, https://polyhaven.com/a/metal_plate_02) supplies the worn zinc and portal edging. Green Metal Rust (Rob Tuytel, https://polyhaven.com/a/green_metal_rust) supplies maintenance cabinet enamel. The color maps were remapped for NorthernLab. The insulating-glass frost, wipe roughness and opacity maps were authored for this project.

The satin steel frame and its machined shoulders use the 2K [ambientCG Metal 010](https://ambientcg.com/view?id=Metal010) PBR maps (CC0).

## Blender exterior lighting and wall finish

An earlier Blender wall finish used Poly Haven's [Metal Plate 02](https://polyhaven.com/a/metal_plate_02) by Rob Tuytel (CC0). The 2K diffuse was remapped to cold painted steel, with the original 2K roughness and OpenGL normal maps packed into the scene. Earlier entrance previews used Small and Wide fixtures from the project's Quaternius Modular Sci-Fi MegaKit. The current Blender entrance and service fixtures are original models with forward-facing opal diffusers. The current Blender wall and roof finishes use packed, locally authored 4K colour and roughness atlases with a separate fine powder-coat normal. The exterior light spill collection contains Blender area lights aligned to the fixture lenses and window groups for visual review.

The facade uses [Concrete Tile Facade](https://polyhaven.com/a/concrete_tile_facade) by Charlotte Baglioni (Poly Haven, CC0). The 2K diffuse, roughness and OpenGL normal maps are packed in the source scene with a dedicated wall UV layer. The game uses a 4.06 m repeat to read as larger panels. `polar_cladding.gdshader` places light streaks on the walls using world coordinates and samples the roof normal independently of the roof atlas.

The windows use baked frost and emission with separate intensities per room. The exterior art scene uses short-range Godot spotlights at the Blender window and lamp positions. Their cull mask targets the exterior lighting layer, and they fade with distance.
