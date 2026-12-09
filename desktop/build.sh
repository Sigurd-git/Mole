#!/bin/bash
set -euo pipefail

repository="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
cd "$repository"

if [[ "$(uname -s)" != Darwin ]]; then
    printf '%s\n' 'Burrow builds on macOS with the Xcode command line tools and the Go toolchain from go.mod.' >&2
    exit 1
fi

destination="${1:-$repository/.artifacts/desktop/Burrow.app}"
if [[ "$destination" != *.app ]]; then
    printf '%s\n' 'The output path must end in .app.' >&2
    exit 1
fi
mkdir -p -- "$(dirname -- "$destination")"
destination="$(cd -- "$(dirname -- "$destination")" && pwd -P)/$(basename -- "$destination")"
if [[ -e "$destination" || -L "$destination" ]]; then
    if [[ -L "$destination" ]] || [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist" 2> /dev/null)" != io.github.sigurd-git.burrow ]]; then
        printf 'Choose a different output path. %s is not a Burrow bundle.\n' "$destination" >&2
        exit 1
    fi
fi

stage="$(mktemp -d "$(dirname -- "$destination")/.burrow-build.XXXXXX")"
cleanup_build() {
    if [[ -e "$stage/previous.app" && ! -e "$destination" ]]; then
        if ! mv -- "$stage/previous.app" "$destination"; then
            printf 'The previous build was preserved at %s/previous.app\n' "$stage" >&2
            return 1
        fi
    fi
    rm -rf -- "$stage" # SAFE: private mktemp staging directory owned by this build.
}
trap cleanup_build EXIT

bundle="$stage/Burrow.app"
contents="$bundle/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources/CLI/bin" "$resources/UI" "$stage/Burrow.iconset"
cp desktop/native/Info.plist "$contents/Info.plist"
cp LICENSE "$resources/LICENSE"
/usr/bin/plutil -lint "$contents/Info.plist"
/usr/bin/ditto desktop/ui "$resources/UI"
/usr/bin/ditto lib "$resources/CLI/lib"
cp -p mole "$resources/CLI/mole"
cp -p bin/*.sh "$resources/CLI/bin/"

make release-arm64 release-amd64 BIN_DIR="$stage" STATUS_LDFLAGS="-s -w -X main.processListMode=all"
for tool in analyze status; do
    xcrun lipo -create "$stage/$tool-darwin-arm64" "$stage/$tool-darwin-amd64" \
        -output "$resources/CLI/bin/$tool-go"
    /usr/bin/codesign --force --sign - "$resources/CLI/bin/$tool-go"
done

cp desktop/native/Askpass.swift.inc "$stage/askpass.swift"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
for arch in arm64 x86_64; do
    xcrun clang -arch "$arch" -mmacosx-version-min=12.0 desktop/native/session.c -o "$stage/session-$arch"
    xcrun swiftc -sdk "$sdk" -target "$arch-apple-macos12.0" "$stage/askpass.swift" -o "$stage/askpass-$arch"
    xcrun --sdk macosx swiftc -sdk "$sdk" -target "$arch-apple-macos12.0" -swift-version 5 \
        -parse-as-library -O desktop/native/*.swift -o "$stage/Burrow-$arch"
done
xcrun lipo -create "$stage/Burrow-arm64" "$stage/Burrow-x86_64" -output "$contents/MacOS/Burrow"

for helper in session askpass; do
    xcrun lipo -create "$stage/$helper-arm64" "$stage/$helper-x86_64" -output "$contents/MacOS/$helper"
    /usr/bin/codesign --force --sign - "$contents/MacOS/$helper"
done
cp desktop/cleanup.sh "$resources/CLI/bin/burrow-clean.sh"

for dimension in 16 32 128 256 512; do
    /usr/bin/sips -z "$dimension" "$dimension" desktop/native/Burrow.png \
        --out "$stage/Burrow.iconset/icon_${dimension}x${dimension}.png" > /dev/null
    /usr/bin/sips -z "$((dimension * 2))" "$((dimension * 2))" desktop/native/Burrow.png \
        --out "$stage/Burrow.iconset/icon_${dimension}x${dimension}@2x.png" > /dev/null
done
/usr/bin/iconutil -c icns "$stage/Burrow.iconset" -o "$resources/Burrow.icns"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --deep --strict "$bundle"

if [[ -e "$destination" ]]; then
    mv -- "$destination" "$stage/previous.app"
fi
mv -- "$bundle" "$destination"
printf 'Built %s\n' "$destination"
