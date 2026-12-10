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

if [[ "${3:-}" != --prepared ]]; then
    /usr/bin/ditto "$app" "$bundle"
    xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macos12.0" -swift-version 5 \
        -parse-as-library -D BURROW_SMOKE_TEST desktop/native/*.swift desktop/tests/SmokeTest.swift \
        -o "$bundle/Contents/MacOS/Burrow"
    /usr/bin/codesign --force --sign - "$bundle"

    # Cancellation of the password sheet must never produce a password on stdout.
    xcrun --sdk macosx swiftc -D BURROW_SMOKE_TEST desktop/helpers/askpass.swift -o "$output/askpass-test"
    auth_status=0
    "$output/askpass-test" > "$output/password-response" || auth_status=$?
    [[ $auth_status -eq 1 && ! -s "$output/password-response" ]]
fi
[[ "${3:-}" != --prepare ]] || exit 0

# The runner opens an AppKit window and drives its controls through WebKit.
# Every mutation in this smoke run is limited to a freshly created fixture.
MOLE_TEST_NO_AUTH=1 python3 - "$bundle" "$fixture" "$repository/desktop/tests/smoke.js" "$output" << 'PYTHON'
import json
import os
import pathlib
import platform
import plistlib
import subprocess
import sys
import tempfile
import time
import uuid

bundle, fixture, script, output = map(pathlib.Path, sys.argv[1:])
report = output / "smoke.json"
screenshot = output / "overview.png"
for old_output in (report, screenshot):
    old_output.unlink(missing_ok=True)
apps = pathlib.Path.home() / "Applications"
apps.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix="BurrowFixture-", dir=apps) as sandbox:
    test_app = pathlib.Path(sandbox).resolve() / "Burrow Smoke Fixture.app"
    contents = test_app / "Contents"
    executable = contents / "MacOS" / "Fixture"
    executable.parent.mkdir(parents=True)
    executable.write_text("#!/bin/sh\nexit 0\n")
    executable.chmod(0o755)
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleName": "Burrow Smoke Fixture",
        "CFBundleIdentifier": "org.example.burrowsmoke." + uuid.uuid4().hex,
        "CFBundleExecutable": "Fixture",
        "CFBundlePackageType": "APPL",
    }))
    cache = pathlib.Path.home() / "Library/Caches"
    selected = cache / ("Burrow-Selection-Remove-" + uuid.uuid4().hex)
    kept = cache / ("Burrow-Selection-Keep-" + uuid.uuid4().hex)
    leftover = cache / ("org.example.burrowsmokeleftover." + uuid.uuid4().hex)
    kept_leftover = cache.parent / "Logs" / ("org.example.burrowsmokeleftover." + uuid.uuid4().hex)
    selected.write_bytes(bytes(32768))
    kept.write_bytes(bytes(32768))
    try:
        old = time.time() - 45 * 86400
        for item in (leftover, kept_leftover):
            item.write_bytes(bytes(32768))
            os.utime(item, (old, old))
        with tempfile.TemporaryDirectory(prefix="trash-", dir=output) as trash:
            subprocess.run(
                [str(bundle / "Contents/MacOS/Burrow"), "--smoke-test", str(fixture), str(script), str(output), str(test_app),
                 "-AppleLanguages", "(zh-Hans)" if platform.machine() == "arm64" else "(en)"],
                env={**os.environ, "MOLE_TEST_TRASH_DIR": trash, "BURROW_SMOKE_CLEAN": str(selected), "BURROW_SMOKE_KEEP": str(kept),
                     "BURROW_SMOKE_LEFTOVER": str(leftover), "BURROW_SMOKE_LEFTOVER_KEEP": str(kept_leftover)},
                check=True, timeout=630,
            )
            if selected.exists() or not kept.is_file():
                sys.exit("The selected cleanup candidate or its unchecked sibling has the wrong final state.")
            if leftover.exists() or not kept_leftover.is_file() or not any(pathlib.Path(trash).glob(leftover.name + ".*")):
                sys.exit("The checked leftover must move to the isolated Trash and the unchecked leftover must stay.")
            if (fixture / "Project α").exists() or not (fixture / "note.txt").is_file():
                sys.exit("Directory Trash move failed or its sibling disappeared.")
            if test_app.exists() or not any(pathlib.Path(trash).glob("Burrow Smoke Fixture.app.*")):
                sys.exit("The test application was not moved into the isolated Trash.")
    finally:
        selected.unlink(missing_ok=True)
        kept.unlink(missing_ok=True)
        leftover.unlink(missing_ok=True)
        kept_leftover.unlink(missing_ok=True)
if not report.is_file():
    sys.exit("The app exited without a smoke report.")
outcome = json.loads(report.read_text())
if not outcome.get("ok") or len(outcome.get("tests", [])) != 7 or not screenshot.is_file():
    sys.exit("The smoke report or screenshot is incomplete.")
PYTHON
