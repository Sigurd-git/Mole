"""Test sudo ticket visibility for a fresh password-required macOS identity."""
import os
import pathlib
import plistlib
import secrets
import shutil
import subprocess
import sys
import tempfile
import uuid

def root(*args, **kwargs):
    return subprocess.run(["/usr/bin/sudo", "-n", *args], check=True, **kwargs)

def main():
    if os.environ.get("GITHUB_ACTIONS") != "true" or sys.platform != "darwin":
        sys.exit("Run this account fixture on a disposable hosted macOS runner")
    user = "burrow" + uuid.uuid4().hex[:10]
    password = secrets.token_urlsafe(32)
    home = pathlib.Path("/Users") / user
    root("/usr/sbin/sysadminctl", "-addUser", user, "-password", password, stdout=subprocess.DEVNULL)
    rule = pathlib.Path("/private/etc/sudoers.d") / user
    root("/bin/mkdir", "-p", rule.parent)
    root("/usr/bin/install", "-m", "0440", "-o", "root", "/dev/null", rule)
    root("/usr/bin/tee", rule, input=f"Defaults:{user} authenticate,passwd_tries=1,verifypw=all\n{user} ALL=(ALL) PASSWD: ALL\n", text=True, stdout=subprocess.DEVNULL)
    root("/usr/sbin/visudo", "-cf", rule)
    try:
        with tempfile.TemporaryDirectory(prefix="burrow-auth-", dir="/private/tmp") as directory:
            base = pathlib.Path(directory)
            base.chmod(0o755)
            session = base / "session"
            subprocess.run(["xcrun", "clang", "desktop/helpers/session.c", "-o", session], check=True)
            ask = base / "ask"
            ask.write_text('#!/bin/sh\n/bin/cat "$HOME/.fixture-password"\n')
            ask.chmod(0o755)
            root("/usr/bin/install", "-m", "600", "-o", user, "/dev/null", home / ".fixture-password")
            subprocess.run(["sudo", "-n", "-u", user, "/usr/bin/tee", home / ".fixture-password"],
                           input=password + "\n", text=True, stdout=subprocess.DEVNULL, check=True)
            probe = r'''
cold=0
/usr/bin/sudo -n /usr/bin/true 2>/dev/null || cold=$?
[ "$cold" != 0 ] || exit 80
/bin/ps -o pid,ppid,sess,tty,stat,comm -p $$
/usr/bin/sudo -A -v </dev/null || exit 81
direct=0
/usr/bin/sudo -n /usr/bin/true </dev/null || direct=$?
child=0
/bin/sh -c '/usr/bin/sudo -n /usr/bin/true </dev/null; x=$?; exit $x' || child=$?
printf 'ticket direct=%s nested=%s\n' "$direct" "$child"
'''
            # stdin/stdout/stderr are pipes, exactly as in CLICommand.
            def check(executable):
                result = subprocess.run(["sudo", "-n", "-H", "-u", user, "/usr/bin/env", "SUDO_ASKPASS=" + str(ask),
                              executable, "/bin/sh", "-c", probe], input="", capture_output=True, text=True)
                print(result.stdout, result.stderr, flush=True)
                result.check_returncode()
            print("packaged session topology", flush=True)
            check(session)
            text = pathlib.Path("desktop/helpers/session.c").read_text()
            for name, change in [("hold", "/* hold slave */"), ("fd2", "dup2(slave, 2); close(slave);")]:
                variant = base / (name + ".c")
                variant.write_text(text.replace("        close(slave);", "        " + change, 1))
                subprocess.run(["xcrun", "clang", variant, "-o", base / name], check=True)
                print(name, flush=True)
                check(base / name)
    finally:
        root("/bin/unlink", rule)
        root("/usr/sbin/sysadminctl", "-deleteUser", user)

if __name__ == "__main__":
    main()
