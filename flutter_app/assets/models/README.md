# Real vehicle 3D models (optional)

The app ships an original procedural 3D model for every built-in vehicle
template. To show a real, licensed model instead, drop a binary glTF (`.glb`)
file in this folder and register it in `models.json`. Templates without an
entry keep the procedural model, and a file that fails to load falls back to
it too.

```json
{
  "models": {
    "toyota_corolla_2015": {
      "file": "toyota_corolla_2015.glb",
      "forward": "+z",
      "yawDegrees": 0,
      "paintMaterials": ["Body", "CarPaint"],
      "maxTriangles": 24000,
      "attribution": "\"2015 Corolla\" by <author> (sketchfab.com/...)",
      "license": "CC-BY-4.0"
    }
  }
}
```

| Key | Meaning |
| --- | --- |
| key (e.g. `honda_pilot_2025`) | Built-in template id: `toyota_corolla_2015`, `toyota_camry_2015`, `toyota_rav4_2015`, `honda_civic_2015`, `honda_accord_2015`, `honda_civic_2025`, `honda_accord_2025`, `honda_crv_2025`, `honda_pilot_2025`, `toyota_camry_2025`, `toyota_rav4_2025`, `toyota_tacoma_2025` |
| `file` | `.glb` file name in this folder |
| `forward` | Model axis that points out of the front bumper: `+x`, `-x`, `+z`, `-z` or `auto` (longest axis) |
| `yawDegrees` | Extra turn about the vertical axis if the car still faces the wrong way |
| `paintMaterials` | Material-name substrings that should take the app's paint colour (names containing `paint`, `body` or `exterior` already do) |
| `maxTriangles` | Decimation budget for the on-phone renderer (default 24 000) |
| `attribution`, `license` | Shown in the 3D showroom. **Required for CC-BY models.** |

## Getting models

- Buy a licensed model (CGTrader, TurboSquid, Hum3D) or use one with a
  license that allows redistribution in an app (for example Sketchfab
  CC-BY-4.0 downloads). Check the license before committing a file to this repo.
- Export or convert to **binary glTF 2.0** (`.glb`). In Blender: *File → Export
  → glTF 2.0*, format *glTF Binary*, and leave *Draco compression* off
  (not supported).
- Keep each file reasonably small (≈ 5–15 MB). The loader reads geometry and
  material base colours. Textures are ignored, so models whose detail lives in
  textures look flatter than in a PBR viewer.
- Name the materials sensibly (`Glass`, `Tire`, `Chrome`, `Headlight`,
  `Taillight`, `Body`) so they map to the right surfaces.
