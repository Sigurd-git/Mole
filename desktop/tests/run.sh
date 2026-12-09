#!/bin/bash
set -euo pipefail
repository="$(cd -- "$(dirname -- "$0")/../.." && pwd -P)"
cd "$repository"
app="${1:?Pass the path of the built Burrow.app}"
output="${2:?Pass a directory for the smoke report and screenshot}"

mkdir -p "$output"
output="$(cd -- "$output" && pwd -P)"
bundle="$output/Burrow UI Test.app"
fixture="$output/Scan Fixture's [lab]"
mkdir -p "$fixture/Project α"
dd if=/dev/zero of="$fixture/Project α/sample.bin" bs=1024 count=64 2> /dev/null
printf 'Burrow scan fixture\n' > "$fixture/note.txt"
fixture="$(cd -- "$fixture" && pwd -P)"

/usr/bin/ditto "$app" "$bundle"
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macos12.0" -swift-version 5 \
    -parse-as-library -D BURROW_SMOKE_TEST desktop/native/*.swift desktop/tests/SmokeTest.swift \
    -o "$bundle/Contents/MacOS/Burrow"
/usr/bin/codesign --force --sign - "$bundle"

# The runner opens an AppKit window and drives its controls through WebKit.
# CLI operations are read-only or use --dry-run. Test auth guards prevent prompts.
MOLE_TEST_NO_AUTH=1 python3 - "$bundle" "$fixture" "$repository/desktop/tests/smoke.js" "$output" << 'PYTHON'
import json
import pathlib
import subprocess
import sys

bundle, fixture, script, output = map(pathlib.Path, sys.argv[1:])
report = output / "smoke.json"
screenshot = output / "overview.png"
for old_output in (report, screenshot):
    old_output.unlink(missing_ok=True)
subprocess.run(
    [str(bundle / "Contents/MacOS/Burrow"), "--smoke-test", str(fixture), str(script), str(output)],
    check=True, timeout=480,
)
if not report.is_file():
    sys.exit("The app exited without a smoke report.")
outcome = json.loads(report.read_text())
if not outcome.get("ok") or len(outcome.get("tests", [])) != 5 or not screenshot.is_file():
    sys.exit("The smoke report or screenshot is incomplete.")
PYTHON
