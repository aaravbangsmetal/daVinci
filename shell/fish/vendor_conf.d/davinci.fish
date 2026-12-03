# daVinci fish integration.
#
# Install this file as a fish vendor configuration file, for example:
#
#     mkdir -p ~/.local/share/fish/vendor_conf.d
#     ln -s /path/to/shell/fish/vendor_conf.d/davinci.fish \
#           ~/.local/share/fish/vendor_conf.d/davinci.fish
#
# Fish sources vendor_conf.d files before the user's own configuration, so we
# only register event handlers and never replace config.fish, the prompt or
# the user's functions. Sourcing this file twice, starting a nested fish or
# exec'ing another shell leaves fish working normally.

status is-interactive; or return

# A shell started from an integrated shell inherits the exported guard. Stay
# out of the way so the outermost shell reports the one command that is
# running; fish still uses its normal prompt and configuration.
if set -q _DAVINCI_SHELL_INTEGRATION
    return
end
set -gx _DAVINCI_SHELL_INTEGRATION fish

function _davinci_fish_emit
    printf '\033]%s\033\\' $argv[1]
end

function _davinci_fish_osc7
    set -l host $hostname
    test -n "$host"; or set host localhost

    set -l path (string escape --style=url -- $PWD)
    test -n "$path"; or set path /

    _davinci_fish_emit "7;file://$host$path"
end

function _davinci_fish_prompt --on-event fish_prompt
    _davinci_fish_emit '133;A'
    _davinci_fish_osc7
end

function _davinci_fish_preexec --on-event fish_preexec
    _davinci_fish_emit '133;B'
    _davinci_fish_emit '133;C'
end

function _davinci_fish_postexec --on-event fish_postexec
    _davinci_fish_emit "133;D;$status"
end
