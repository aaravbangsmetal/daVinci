# bash

macOS ships bash 3.2. It has no startup file hook that can be added without
taking over the file the user already owns, so installation is one explicit
line in the user's own profile:

```sh
source /path/to/daVinci/shell/bash/davinci.bash
```

Put it at the end of `~/.bash_profile` for a login shell or `~/.bashrc` for an
interactive non-login shell. Nothing else is installed and no file is
replaced. Keep it after anything else that sets `PROMPT_COMMAND` or `PS1`.

The script:

- appends OSC 133 prompt (`A`), input (`B`), output (`C`) and exit (`D`)
  marks and reports the working directory with OSC 7;
- leaves `PS1` alone and replays an existing `PROMPT_COMMAND` with its
  original `$?`;
- is a no-op when sourced twice or from a non-interactive shell;
- leaves another `DEBUG` trap in place, falling back to prompt and
  directory marks when one already exists;
- does nothing to a nested shell or an `exec`'d shell. They inherit the
  exported guard and stay plain shells, so the outer shell reports the
  whole command instead of two shells fighting over the same marks.

## Test

```sh
shell/bash/tests/p11.2.sh
```

The runner uses the Python 3 that ships with the Command Line Tools to drive a
real pseudo-terminal.
