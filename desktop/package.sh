#!/bin/bash
set -euo pipefail

repository="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
app="${1:-$repository/.artifacts/desktop/Burrow.app}"
destination="${2:-$repository/.artifacts/desktop/Burrow-macos-universal.dmg}"

if [[ "$(uname -s)" != Darwin ]]; then
    printf '%s\n' 'Packaging Burrow requires macOS.' >&2
    exit 1
fi
if [[ "$destination" != *.dmg || -d "$destination" ]]; then
    printf '%s\n' 'Choose a .dmg output file.' >&2
    exit 1
fi
/usr/bin/codesign --verify --deep --strict "$app"

parent="$(dirname -- "$destination")"
mkdir -p -- "$parent"
stage="$(mktemp -d "$parent/.burrow-dmg.XXXXXX")"
mountpoint="$stage/mounted"
mounted=false
cleanup() {
    if [[ "$mounted" == true ]] && ! /usr/bin/hdiutil detach "$mountpoint"; then
        printf 'Could not detach %s\n' "$mountpoint" >&2
        return 1
    fi
    rm -rf -- "$stage" # SAFE: private mktemp directory with no mounted image.
}
trap cleanup EXIT

mkdir "$stage/payload" "$mountpoint"
/usr/bin/ditto "$app" "$stage/payload/Burrow.app"
ln -s /Applications "$stage/payload/Applications"
image="$stage/Burrow.dmg"
/usr/bin/hdiutil create -volname Burrow -srcfolder "$stage/payload" -fs HFS+ -format UDZO "$image"
/usr/bin/hdiutil verify "$image"
/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$mountpoint" "$image"
mounted=true
/usr/bin/codesign --verify --deep --strict "$mountpoint/Burrow.app"
[[ "$(readlink "$mountpoint/Applications")" == /Applications ]]
/usr/bin/hdiutil detach "$mountpoint"
mounted=false
mv -f -- "$image" "$destination"
printf 'Packaged %s\n' "$destination"
