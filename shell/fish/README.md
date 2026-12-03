# fish

Fish loads `vendor_conf.d/*.fish` files from its data directories before the
user's `config.fish`. Install this script there instead of editing the user's
configuration:

```sh
mkdir -p ~/.local/share/fish/vendor_conf.d
ln -s /path/to/daVinci/shell/fish/vendor_conf.d/davinci.fish \
      ~/.local/share/fish/vendor_conf.d/davinci.fish
```

A system-wide install can place it in `/usr/local/share/fish/vendor_conf.d`
or `/opt/homebrew/share/fish/vendor_conf.d`.

The script:

- emits OSC 133 prompt, input, output and exit marks around the normal fish
  prompt, and OSC 7 with the working directory;
- only adds event handlers, so the user's prompt, functions and
  `config.fish` keep working;
- is a no-op when the file is sourced twice or the shell is not interactive;
- leaves a nested fish or an `exec`'d shell to its own configuration; it
  inherits the exported guard and skips the marks so they are not doubled.

## Test

```sh
shell/fish/tests/p11.2.sh
```

The runner uses the Python 3 that ships with the Command Line Tools to drive a
real pseudo-terminal. Set `DAVINCI_TEST_FISH` to test a fish that is not on
`PATH`; the tests are skipped when fish is not installed.
