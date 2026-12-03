#!/usr/bin/env python3
"""Behavioural tests for the bash shell integration (P11.2).

The script only does anything in an interactive shell attached to a terminal,
so the behavioural tests run a real pseudo-terminal and feed commands to it.
Syntax and non-interactive checks use plain subprocesses. Only the Python
standard library is used.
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
BASH_SCRIPT = os.path.join(os.path.dirname(HERE), "davinci.bash")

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


def run_pty(argv, data, timeout=15.0, settle=1.0):
    """Run argv on a PTY, send data once the shell has had time to start."""
    pid, fd = pty.fork()
    if pid == 0:
        try:
            os.execvp(argv[0], argv)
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


def bash_quote(path):
    return "'" + path.replace("'", "'\\''") + "'"


def run_bash(body, extra=None):
    data = "PS1='@ '\n" + body
    data = data.replace("@BASH@", bash_quote(BASH_SCRIPT))
    for token, value in (extra or {}).items():
        data = data.replace(token, value)
    return run_pty(["/bin/bash", "--noprofile", "--norc", "-i"], data.encode())


def test_noninteractive():
    syntax = subprocess.run(["/bin/bash", "-n", BASH_SCRIPT],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    check("bash: parses", syntax.returncode == 0, syntax.stderr)

    command = (
        'source "$1"; '
        'printf "GUARD:%s\\n" "${_DAVINCI_SHELL_INTEGRATION:-none}"; '
        'printf "AFTER\\n"'
    )
    run = subprocess.run(["/bin/bash", "--noprofile", "--norc", "-c", command,
                          "bash", BASH_SCRIPT],
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    check("bash: non-interactive source is silent",
          run.returncode == 0 and run.stdout == b"GUARD:none\nAFTER\n"
          and b"\033" not in run.stdout and run.stderr == b"",
          (run.returncode, run.stdout, run.stderr))


def test_interactive():
    out = run_bash(
        "PROMPT_COMMAND='printf \"HOOK:%s\\n\" \"$?\"'\n"
        "source @BASH@\n"
        "source @BASH@\n"
        "printf 'FUNC:%s\\n' \"$(declare -F _davinci_prompt_command)\"\n"
        "printf 'WRAPPER:%s\\n' \"$PROMPT_COMMAND\"\n"
        "printf 'GUARD:%s\\n' \"$_DAVINCI_SHELL_INTEGRATION\"\n"
        "false\n"
        "cd /tmp\n"
        "printf 'DIR:%s\\n' \"$PWD\"\n"
        "exit\n"
    )

    check("bash: marks prompt, input, output and exit",
          b"\033]133;A\033\\" in out and b"\033]133;B\033\\" in out
          and b"\033]133;C\033\\" in out and b"\033]133;D;0\033\\" in out,
          out)
    check("bash: exit mark carries the command status",
          b"\033]133;D;1\033\\" in out, out)
    check("bash: reports the working directory",
          b"\033]7;file://" in out and b"/tmp\033\\" in out, out)
    check("bash: existing PROMPT_COMMAND runs with the command status",
          b"HOOK:1" in out, out)
    check("bash: source is idempotent",
          b"FUNC:_davinci_prompt_command" in out
          and b"WRAPPER:_davinci_prompt_command" in out
          and b"GUARD:bash" in out, out)


def test_osc7_encoding():
    tmp = tempfile.mkdtemp(prefix="davinci-osc7-")
    try:
        space = os.path.join(tmp, "a b")
        os.makedirs(space)
        out = run_bash(
            "source @BASH@\n"
            "cd @DIR@\n"
            "printf 'DIR:%s\\n' \"$PWD\"\n"
            "exit\n",
            {"@DIR@": bash_quote(space)},
        )
        check("bash: percent-encodes the working directory",
              b"a%20b\033\\" in out, out)
    finally:
        shutil.rmtree(tmp)


def test_existing_debug_trap():
    out = run_bash(
        "trap ':' DEBUG\n"
        "source @BASH@\n"
        "printf 'TRAP:%s\\n' \"$(trap -p DEBUG)\"\n"
        "printf 'WRAPPER:%s\\n' \"${PROMPT_COMMAND:-unset}\"\n"
        "printf 'OK\\n'\n"
        "exit\n"
    )
    check("bash: leaves another DEBUG trap alone",
          b"TRAP:" in out and b"_davinci_preexec" not in out, out)
    check("bash: still integrates the prompt with a foreign DEBUG trap",
          b"WRAPPER:_davinci_prompt_command" in out
          and b"\033]133;A\033\\" in out and b"OK" in out, out)


def test_nested():
    out = run_bash(
        "source @BASH@\n"
        "printf 'OUTER_START\\n'\n"
        "/bin/bash --noprofile --norc -i\n"
        "source @BASH@\n"
        "printf 'NESTED_GUARD:%s\\n' \"${_DAVINCI_SHELL_INTEGRATION:-none}\"\n"
        "printf 'NESTED_WRAPPER:%s\\n' \"${PROMPT_COMMAND:-unset}\"\n"
        "printf 'NESTED_OK\\n'\n"
        "exit\n"
        "printf 'OUTER_OK\\n'\n"
        "exit\n"
    )
    check("bash: nested shell inherits the guard",
          b"NESTED_GUARD:bash" in out, out)
    check("bash: nested shell skips integration",
          b"NESTED_WRAPPER:unset" in out, out)
    check("bash: nested and outer shells keep running",
          b"NESTED_OK" in out and b"OUTER_OK" in out, out)


def test_exec():
    out = run_bash(
        "source @BASH@\n"
        "exec /bin/bash --noprofile --norc -i\n"
        "source @BASH@\n"
        "printf 'EXEC_GUARD:%s\\n' \"${_DAVINCI_SHELL_INTEGRATION:-none}\"\n"
        "printf 'EXEC_WRAPPER:%s\\n' \"${PROMPT_COMMAND:-unset}\"\n"
        "printf 'EXEC_OK\\n'\n"
        "exit\n"
    )
    check("bash: exec'd shell inherits the guard and skips integration",
          b"EXEC_GUARD:bash" in out and b"EXEC_WRAPPER:unset" in out, out)
    check("bash: exec'd shell remains usable", b"EXEC_OK" in out, out)


def main():
    test_noninteractive()
    test_interactive()
    test_osc7_encoding()
    test_existing_debug_trap()
    test_nested()
    test_exec()

    if failures:
        print("%d test(s) failed" % failures)
        return 1
    print("all tests passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
