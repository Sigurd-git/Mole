"""Exercise the packaged CLI and its private session from Burrow's uninstall window.

The GUI runs in the hosted console login. Only the tested CLI runs as the
password-required disposable account. A private socket brings sudo's password
dialog to the console, where the test driver clicks its real AppKit controls.
"""
import json
import os
from pathlib import Path
import plistlib
import secrets
import shlex
import socket
import subprocess
import sys
import tempfile
import threading
import uuid


def root(*args, **kwargs):
    return subprocess.run(["/usr/bin/sudo", "-n", *args], check=True, **kwargs)


def identity(path):
    return root("/usr/bin/stat", "-f", "%d:%i", path, capture_output=True, text=True).stdout.strip()


def run(app, smoke, base, user, password):
    home = Path("/Users") / user
    name = "BurrowFixture-" + uuid.uuid4().hex
    bundle_id = "org.example.burrow." + user
    dest = Path("/Library/Input Methods") / (name + ".app")
    assert dest.parent.is_dir() and not dest.exists()
    fixture = base / dest.name
    contents = fixture / "Contents"
    executable = contents / "MacOS/Fixture"
    executable.parent.mkdir(parents=True)
    executable.write_text("#!/bin/sh\nexit 0\n")
    executable.chmod(0o755)
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleName": name, "CFBundleIdentifier": bundle_id,
        "CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture",
    }))
    root("/bin/cp", "-R", fixture, dest)
    pref = home / "Library/Preferences" / (bundle_id + ".plist")
    trash = home / ".Trash"
    root("-u", user, "/bin/mkdir", "-p", pref.parent, trash)
    root("-u", user, "/bin/chmod", "700", trash)
    root("-u", user, "/usr/bin/tee", pref, input=plistlib.dumps({"personal": True}), stdout=subprocess.DEVNULL)
    app_id, pref_id = identity(dest), identity(pref)

    packaged = base / "Burrow.app"
    subprocess.run(["/usr/bin/ditto", app, packaged], check=True)
    ui = smoke / "Burrow UI Test.app"
    # Redirect the test window's private helper to the packaged executables
    # across the UID boundary. The release bundle itself stays intact.
    ask = base / "ask"
    endpoint = base / "dialog"
    ask.write_text("#!/usr/bin/python3\nimport socket, sys\ns=socket.socket(socket.AF_UNIX)\n"
                   f"s.connect({str(endpoint)!r})\nwith s.makefile('rb') as f: answer=f.readline()\n"
                   "if not answer: sys.stderr.write('BURROW_AUTH_CANCELLED\\n'); sys.exit(1)\nsys.stdout.buffer.write(answer)\n")
    ask.chmod(0o755)
    helper = ui / "Contents/MacOS/session"
    cli = packaged / "Contents/Resources/CLI/mole"
    session = packaged / "Contents/MacOS/session"
    args = ["/usr/bin/sudo", "-n", "-H", "-u", user, "/usr/bin/env", "-i", f"HOME={home}",
            f"USER={user}", f"LOGNAME={user}", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "TERM=dumb", "NO_COLOR=1",
            "BURROW_AUTH_SESSION=1", "MOLE_DESKTOP_USER_SCOPE=1", f"SUDO_ASKPASS={ask}", str(session)]
    helper.write_text('#!/bin/bash\nset -euo pipefail\n[[ "$2" == uninstall && "$4" == --with-data ]]\nshift\n' +
                      shlex.join(args + [str(cli)]) + ' "$@" | /usr/bin/tee -a ' + shlex.quote(str(smoke / "auth.log")) + '\n')
    helper.chmod(0o755)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", ui], check=True)
    assert root("-u", user, "/usr/bin/true").returncode == 0
    cold = subprocess.run(args + ["/usr/bin/sudo", "-n", "/usr/bin/true"], capture_output=True)
    assert cold.returncode != 0 and b"password" in cold.stderr, "Expected an uncached password-required account"

    report_dir = smoke / "authorization"
    report_dir.mkdir()
    test_script = Path("desktop/tests/admin.js").resolve()
    outcomes = []
    errors = []
    with socket.socket(socket.AF_UNIX) as listener:
        listener.bind(str(endpoint))
        root("/usr/sbin/chown", user, endpoint)
        root("/bin/chmod", "600", endpoint)
        listener.listen(1)
        listener.settimeout(150)

        def drive_password_sheet():
            try:
                for scenario in ("cancel", "incorrect", "authorize"):
                    with listener.accept()[0] as connection:
                        assert identity(dest) == app_id and identity(pref) == pref_id, "A rejected grant changed the fixtures"
                        command = [str(smoke / "askpass-test")]
                        answer = ""
                        if scenario != "cancel":
                            command.append("--answer-test")
                            answer = password if scenario == "authorize" else "incorrect-fixture-response"
                        result = subprocess.run(command, input=answer + "\n", text=True, capture_output=True, timeout=30)
                        if scenario == "cancel":
                            assert result.returncode == 1 and result.stdout == "" and "BURROW_AUTH_CANCELLED" in result.stderr
                        else:
                            assert result.returncode == 0 and result.stdout == answer + "\n", "Password field did not submit"
                            connection.sendall(result.stdout.encode())
                        outcomes.append(scenario)
            except Exception as error:
                errors.append(str(error))

        driver = threading.Thread(target=drive_password_sheet, daemon=True)
        driver.start()
        subprocess.run([ui / "Contents/MacOS/Burrow", "--smoke-test", base, test_script, report_dir, dest,
                        "-AppleLanguages", "(zh-Hans)"], env={**os.environ, "MOLE_TEST_NO_AUTH": "1"}, check=True, timeout=500)
        report = report_dir / "smoke.json"
        if not report.exists():
            log = smoke / "auth.log"
            if log.exists():
                print(log.read_text()[-6000:], flush=True)
            raise RuntimeError(f"The window did not finish. Password scenarios: {outcomes}. {errors}")
        assert json.loads(report.read_text()) == {"ok": True, "tests": outcomes}
        assert outcomes == ["cancel", "incorrect", "authorize"] and not errors
        driver.join(5)
    assert not dest.exists()
    assert root("-u", user, "/usr/bin/test", "!", "-e", pref).returncode == 0
    assert identity(trash / dest.name) == app_id and identity(trash / pref.name) == pref_id
    print("Confirmed both original objects in the disposable user's Trash; both survived each rejected grant.")


def main():
    if os.environ.get("GITHUB_ACTIONS") != "true" or sys.platform != "darwin":
        sys.exit("This fixture requires a disposable hosted macOS runner.")
    user = "burrow" + uuid.uuid4().hex[:10]
    password = secrets.token_urlsafe(32)
    rule = Path("/private/etc/sudoers.d") / user
    # Avoid including even a fixture password in a subprocess exception.
    add = subprocess.run(["/usr/bin/sudo", "-n", "/usr/sbin/sysadminctl", "-addUser", user,
                          "-password", password], stdout=subprocess.DEVNULL)
    if add.returncode:
        sys.exit("Could not provision the disposable user.")
    try:
        with tempfile.TemporaryDirectory(prefix="burrow-auth-", dir="/private/tmp") as directory:
            base = Path(directory)
            base.chmod(0o755)
            policy = base / "policy"
            policy.write_text(f"Defaults:{user} authenticate,passwd_tries=1,verifypw=all\n{user} ALL=(ALL) PASSWD: ALL\n")
            root("/usr/sbin/visudo", "-cf", policy)
            root("/bin/mkdir", "-p", rule.parent)
            root("/usr/bin/install", "-m", "0440", "-o", "root", policy, rule)
            run(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), base, user, password)
    finally:
        root("/bin/rm", "-f", rule)
        root("/usr/sbin/sysadminctl", "-deleteUser", user)


if __name__ == "__main__":
    main()
