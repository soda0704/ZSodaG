#!/usr/bin/env bash
# Run from a disposable checkout: resource preparation updates generated files.
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
godot="${GODOT:-godot}"
version="$("$godot" --version)"
commit="$(git rev-parse HEAD)"
source_patch_sha="$(git diff --binary HEAD | sha256sum | cut -d " " -f 1)"
case "$version" in
  4.7.stable.*|4.7.2.stable.*) ;;
  *) printf 'Expected Godot 4.7 stable or project-pinned 4.7.2 stable with matching templates; found %s\n' "$version" >&2; exit 1 ;;
esac
out="$root/build/linux-playtest"
if [[ -e "$out" ]]; then
  printf 'Preserve or move the existing build before retrying: %s\n' "$out" >&2
  exit 1
fi
"$godot" --headless --editor --path "$root" --import
for script in prepare_level_loading prepare_export_resources write_build_identity; do
  "$godot" --headless --path "$root" --script "res://tools/$script.gd"
done
mkdir -p "$out"
"$godot" --headless --path "$root" --export-release "Linux Playtest" "$out/NorthernLab.x86_64"
for file in NorthernLab.x86_64 NorthernLab.pck libsteam_api.so libgodotsteam.linux.template_release.x86_64.so libterrain.linux.release.x86_64.so; do
  test -s "$out/$file" || { printf 'Missing runtime file: %s\n' "$file" >&2; exit 1; }
done
install -m 644 tools/distribution/godot_license.txt tools/distribution/godot_copyright.txt "$out/"
cat > "$out/Play-Offline.sh" <<'LAUNCH'
#!/usr/bin/env sh
set -eu
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$base"
export LD_LIBRARY_PATH="$base${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$base/NorthernLab.x86_64" "$@" -- --offline-demo
LAUNCH
chmod +x "$out/Play-Offline.sh" "$out/NorthernLab.x86_64"
if [[ "$(uname -s):$(uname -m)" == Linux:x86_64 ]]; then
  profile="$(mktemp -d)"
  trap 'rm -rf -- "$profile"' EXIT
  XDG_CONFIG_HOME="$profile/config" XDG_DATA_HOME="$profile/data" XDG_CACHE_HOME="$profile/cache" \
    LD_LIBRARY_PATH="$out${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
    timeout 90 "$out/NorthernLab.x86_64" --headless --log-file "$profile/smoke.log" -- --offline-demo --startup-check
  if ! grep -Eq '^PASS packaged executable' "$profile/smoke.log" || grep -Eq '(^|[[:space:]])(SCRIPT ERROR|ERROR):' "$profile/smoke.log"; then
    cat "$profile/smoke.log" >&2
    exit 1
  fi
else
  printf 'Exported but native Linux smoke not run on this host.\n' >&2
fi
printf 'commit=%s\ntracked_diff_sha256=%s\nengine=%s\n' "$commit" "$source_patch_sha" "$version" > "$out/BUILD-INFO.txt"
(cd "$out" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
tar -C "$(dirname "$out")" -czf "$out.tar.gz" "$(basename "$out")"
printf 'Package: %s\n' "$out.tar.gz"
