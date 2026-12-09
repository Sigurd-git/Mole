"""Exercise the protected app route with the hosted runner's administrator grant."""
import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import uuid

app = pathlib.Path(sys.argv[1]).resolve()
token = str(uuid.uuid4())
name = "BurrowAuthorization-" + token
bundle_id = "org.example.burrow.authorization." + token
destination = pathlib.Path("/Library/Input Methods") / (name + ".app")
if not destination.parent.is_dir() or destination.exists():
    sys.exit("Expected the standard Input Methods directory and an unused fixture path")

with tempfile.TemporaryDirectory() as temporary:
    fixture = pathlib.Path(temporary) / destination.name
    contents = fixture / "Contents"
    executable = contents / "MacOS" / "Fixture"
    executable.parent.mkdir(parents=True)
    executable.write_text("#!/bin/sh\nexit 0\n")
    executable.chmod(0o755)
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleName": name, "CFBundleIdentifier": bundle_id, "CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture",
    }))
    subprocess.run(["/usr/bin/sudo", "-n", "/bin/cp", "-R", str(fixture), str(destination)], check=True)

env = dict(os.environ, MOLE_DESKTOP_USER_SCOPE="1", BURROW_AUTH_SESSION="1", SUDO_ASKPASS="/usr/bin/false")
for key in ("MOLE_TEST_MODE", "MOLE_TEST_NO_AUTH"):
    env.pop(key, None)
command = [app / "Contents/MacOS/session", app / "Contents/Resources/CLI/mole",
           "uninstall", "--desktop-review=" + token, "--keep-data", destination, bundle_id]
with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                      text=True, env=env) as process:
    for line in process.stdout:
        print(line, end="", flush=True)
        if line.rstrip() == "BURROW_UNINSTALL_READY " + token:
            if not destination.exists():
                sys.exit("The protected fixture disappeared before confirmation")
            process.stdin.write("confirm " + token + "\n")
            process.stdin.flush()
            break
    rest, _ = process.communicate(timeout=180)
    print(rest)
    if process.returncode or destination.exists():
        sys.exit("The reviewed protected app did not move to the Trash")
trash = pathlib.Path.home() / ".Trash"
if not any(trash.glob(name + ".app*")):
    sys.exit("Expected to recover the app in the invoking user's Trash")
