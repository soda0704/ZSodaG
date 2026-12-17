# NorthernLab macOS Playtest

Target: universal x86_64/arm64 ZIP, macOS 15 or newer. The existing Terrain3D release framework declares 15.0 as its minimum for both CPU slices. This is a private alpha test, not a claim of finished macOS support.

## Build in a disposable checkout

Install Git LFS, Python 3.9+ and the project-approved Godot 4.7 editor with its matching export templates. Run `git lfs pull` first. Execute `GODOT=/absolute/path/to/godot bash tools/build_macos_playtest.sh` (omit GODOT if on PATH). Preserve the ZIP, SHA-256 file and Godot notices. ZIP creation/inspection on Linux or macOS does not verify launch.

## Test on a real Mac

Use `sw_vers -productVersion` for macOS 15+ and `uname -m` to identify the hardware. Check the SHA-256 and extract in Finder. On a company-managed Mac only open via the company's permitted process. The default private build is ad-hoc signed, not notarized. For distribution that requires verified provenance, use an approved Developer ID-signed, notarized package; do not disable Gatekeeper or change management policy.

For an approved, extracted bundle:

```sh
lipo -archs ./NorthernLab.app/Contents/MacOS/NorthernLab
codesign --verify --deep --strict --verbose=2 ./NorthernLab.app
spctl --assess --type execute --verbose=2 ./NorthernLab.app
open -n ./NorthernLab.app --args -- --offline-demo
```

With Steam closed, check the menu, start a clean solo run, leave the helicopter and make a save. Quit completely; reopen in the same mode and check Continue. Save data belongs to the Godot user directory, not inside the signed .app. Record macOS version, Intel or Apple Silicon, archive SHA and first failing step. Reconfirm with Steam separately before claiming external Steam co-op, and use matching builds on each platform.
