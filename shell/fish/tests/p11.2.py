#!/usr/bin/env python3
"""Behavioural tests for the fish shell integration (P11.2).

Fish loads the script from its vendor configuration directory, so each test
builds a throwaway data directory and starts a real interactive fish on a
pseudo-terminal. Only the Python standard library is used.
"""

import os
import pty
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
FISH_SCRIPT = os.path.join(os.path.dirname(HERE), "vendor_conf.d", "davinci.fish")

failures = 0


def check(name, condition, detail=b""):
    global failures
    if condition:
        print("ok   %s" % name)
    else:
        failures += 1
        print("FAIL %s" % name)
        if detail:
            print("     %r" % (detail,))


def write_all(fd, data):
    view = memoryview(data)
    while view:
        try:
            written = os.write(fd, view)
        except OSError:
            return
        if written <= 0:
            return
        view = view[written:]


def run_pty(argv, data, env=None, timeout=15.0, settle=1.0):
    """Run argv on a PTY, send data once the shell has had time to start."""
    pid, fd = pty.fork()
    if pid == 0:
        try:
            if env is None:
                os.execvp(argv[0], argv)
            else:
                os.execvpe(argv[0], argv, env)
        except OSError:
            os._exit(127)

    out = bytearray()
    start = time.time()
    sent = False
    saw_output = False

    while True:
        now = time.time()
        if not sent and (saw_output and now - start >= 0.2 or now - start >= settle):
            write_all(fd, data)
            sent = True

        readable, _, _ = select.select([fd], [], [], 0.05)
        if readable:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                break
            if not chunk:
                break
            out.extend(chunk)
            saw_output = True

        if now - start > timeout:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
            break

    try:
        os.waitpid(pid, 0)
    except ChildProcessError:
        pass
    try:
        os.close(fd)
    except OSError:
        pass
    return bytes(out)


def fish_quote(path):
    return "'" + path.replace("\\", "\\\\").replace("'", "\\'") + "'"


def fish_executable():
    return os.environ.get("DAVINCI_TEST_FISH") or shutil.which("fish")


def vendor_env(tmp):
    data = os.path.join(tmp, "data")
    vendor = os.path.join(data, "fish", "vendor_conf.d")
    os.makedirs(vendor)
    shutil.copy(FISH_SCRIPT, os.path.join(vendor, "davinci.fish"))

    home = os.path.join(tmp, "home")
    config = os.path.join(home, ".config", "fish")
    os.makedirs(config)
    with open(os.path.join(config, "config.fish"), "w") as handle:
        handle.write("set -g DAVINCI_TEST_CONFIG 1\n"
                     "function fish_prompt\n"
                     "    printf 'userprompt> '\n"
                     "end\n")

    env = os.environ.copy()
    env["HOME"] = home
    env["XDG_DATA_HOME"] = data
    env.pop("XDG_CONFIG_HOME", None)
    # A dumb terminal has no feature queries to wait on; the test driver does
    # not emulate a real terminal's replies.
    env["TERM"] = "dumb"
    return env, os.path.join(vendor, "davinci.fish")


def test_noninteractive(fish):
    syntax = subprocess.run([fish, "-n", FISH_SCRIPT],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    check("fish: parses", syntax.returncode == 0, syntax.stderr)

    command = ("source %s; "
               "if set -q _DAVINCI_SHELL_INTEGRATION; echo GUARD:set; "
               "else; echo GUARD:unset; end; "
               "echo AFTER") % fish_quote(FISH_SCRIPT)
    run = subprocess.run([fish, "-c", command],
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    check("fish: non-interactive source is silent",
          run.returncode == 0 and run.stdout == b"GUARD:unset\nAFTER\n"
          and b"\033" not in run.stdout and run.stderr == b"",
          (run.returncode, run.stdout, run.stderr))


def test_interactive(fish):
    tmp = tempfile.mkdtemp(prefix="davinci-fish-")
    try:
        env, vendor = vendor_env(tmp)
        data = (
            "source @VENDOR@\n"
            "source @VENDOR@\n"
            "printf 'CONFIG:%s\\n' \"$DAVINCI_TEST_CONFIG\"\n"
            "printf 'FISH_OK\\n'\n"
            "false\n"
            "printf 'AFTER_FALSE\\n'\n"
            "exit\n"
        ).replace("@VENDOR@", fish_quote(vendor))
        out = run_pty([fish, "-i"], data.encode(), env=env)

        check("fish: keeps the user prompt and config",
              b"userprompt>" in out and b"CONFIG:1" in out, out)
        check("fish: marks prompt, input, output and exit",
              b"\033]133;A\033\\" in out and b"\033]133;B\033\\" in out
              and b"\033]133;C\033\\" in out, out)
        check("fish: exit mark carries the command status",
              b"\033]133;D;1\033\\" in out, out)
        check("fish: reports the working directory",
              b"\033]7;file://" in out, out)
        check("fish: source is idempotent",
              b"FISH_OK" in out and b"AFTER_FALSE" in out
              and b"133;" in out, out)
    finally:
        shutil.rmtree(tmp)


def test_nested(fish):
    tmp = tempfile.mkdtemp(prefix="davinci-fish-")
    try:
        env, _ = vendor_env(tmp)
        data = (
            "printf 'OUTER_START\\n'\n"
            "fish\n"
            "set -q _DAVINCI_SHELL_INTEGRATION; and echo NESTED_GUARD:set; "
            "or echo NESTED_GUARD:unset\n"
            "functions -q _davinci_fish_emit; and echo NESTED_INTEGRATED; "
            "or echo NESTED_CLEAN\n"
            "printf 'NESTED_OK\\n'\n"
            "exit\n"
            "printf 'OUTER_OK\\n'\n"
            "exit\n"
        )
        out = run_pty([fish, "-i"], data.encode(), env=env)
        check("fish: nested shell inherits the guard",
              b"NESTED_GUARD:set" in out, out)
        check("fish: nested shell skips integration",
              b"NESTED_CLEAN" in out, out)
        check("fish: nested and outer shells keep running",
              b"NESTED_OK" in out and b"OUTER_OK" in out, out)
    finally:
        shutil.rmtree(tmp)


def test_exec(fish):
    tmp = tempfile.mkdtemp(prefix="davinci-fish-")
    try:
        env, _ = vendor_env(tmp)
        data = (
            "exec @FISH@\n"
            "functions -q _davinci_fish_emit; and echo EXEC_INTEGRATED; "
            "or echo EXEC_CLEAN\n"
            "printf 'EXEC_OK\\n'\n"
            "exit\n"
        ).replace("@FISH@", fish_quote(fish))
        out = run_pty([fish, "-i"], data.encode(), env=env)
        check("fish: exec'd shell inherits the guard and skips integration",
              b"EXEC_CLEAN" in out, out)
        check("fish: exec'd shell remains usable", b"EXEC_OK" in out, out)
    finally:
        shutil.rmtree(tmp)


def main():
    fish = fish_executable()
    if fish is None:
        print("skip fish: not installed (set DAVINCI_TEST_FISH to test it)")
        return 0

    test_noninteractive(fish)
    test_interactive(fish)
    test_nested(fish)
    test_exec(fish)

    if failures:
        print("%d test(s) failed" % failures)
        return 1
    print("all tests passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
