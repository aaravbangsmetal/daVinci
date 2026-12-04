import Foundation

/// Fixed remote scripts. Every value that varies is validated first and
/// shell-quoted anyway. Paths are relative to the remote `$HOME`; no script
/// uses `sudo`, writes under `/Applications`, or targets a non-GUI launchd
/// domain.
enum RemoteInstallScripts {
    static func inspect() -> RemoteInstallCommand {
        let label = RemoteShell.quote(RemoteInstallLayout.label)
        let script = """
        [ -n "$HOME" ] && [ "$HOME" != "/" ] || exit 10
        uid=$(/usr/bin/id -u) || exit 10
        /usr/bin/printf 'os=%s\\n' "$(/usr/bin/uname -s 2>/dev/null)"
        if /bin/launchctl print "gui/$uid"/\(label) >/dev/null 2>&1; then
          /usr/bin/printf 'loaded=yes\\n'
        else
          /usr/bin/printf 'loaded=no\\n'
        fi
        d="$HOME/Library/Application Support/daVinci/daemons"
        if [ -d "$d" ]; then
          for v in "$d"/*; do
            [ -d "$v" ] || continue
            [ -f "$v/davincid" ] || continue
            name=${v##*/}
            case $name in
              ''|.*|*[!A-Za-z0-9.+-]*) continue ;;
            esac
            /usr/bin/printf 'version=%s\\n' "$name"
            h=$(/usr/bin/shasum -a 256 "$v/davincid" 2>/dev/null | /usr/bin/awk '{print $1}')
            /usr/bin/printf 'hash=%s=%s\\n' "$name" "$h"
          done
        fi
        exit 0
        """
        return RemoteInstallCommand(script: script)
    }

    static func install(
        version: RemoteInstallVersion,
        sha256: String
    ) -> RemoteInstallCommand {
        let label = RemoteShell.quote(RemoteInstallLayout.label)
        let installedVersion = RemoteShell.quote(version.text)
        let expectedHash = RemoteShell.quote(sha256)
        let script = """
        [ -n "$HOME" ] && [ "$HOME" != "/" ] || exit 10
        umask 077
        state="$HOME/Library/Application Support/daVinci"
        daemons="$state/daemons"
        target="$daemons"/\(installedVersion)
        plist="$HOME/Library/LaunchAgents"/\(label).plist
        uid=$(/usr/bin/id -u) || exit 10
        /bin/mkdir -p "$daemons" "$HOME/Library/LaunchAgents" || exit 11
        staging=$(/usr/bin/mktemp -d "$state/.install.XXXXXX") || exit 12
        created_target=no
        had_plist=no
        cleanup() {
          /bin/rm -rf "$staging"
          if [ "$created_target" = yes ]; then /bin/rm -rf "$target"; fi
        }
        trap cleanup EXIT HUP INT TERM
        if [ -f "$plist" ]; then
          /bin/cp -p "$plist" "$staging/previous.plist" || exit 13
          had_plist=yes
        fi
        /bin/cat > "$staging/davincid" || exit 14
        /bin/chmod 700 "$staging/davincid" || exit 15
        h=$(/usr/bin/shasum -a 256 "$staging/davincid" | /usr/bin/awk '{print $1}') || exit 16
        if [ "$h" != \(expectedHash) ]; then exit 17; fi
        /usr/bin/codesign --verify --strict "$staging/davincid" >/dev/null 2>&1 || exit 18
        info=$(/usr/bin/file -b "$staging/davincid") || exit 19
        case "$info" in *"universal binary"*) ;; *) exit 20 ;; esac
        case "$info" in *x86_64*) ;; *) exit 21 ;; esac
        case "$info" in *arm64*) ;; *) exit 22 ;; esac
        if [ -d "$target" ]; then
          old=$(/usr/bin/shasum -a 256 "$target/davincid" 2>/dev/null | /usr/bin/awk '{print $1}')
          if [ "$old" != \(expectedHash) ]; then exit 23; fi
        else
          /bin/mkdir -p "$target" || exit 24
          created_target=yes
        fi
        /bin/mv -f "$staging/davincid" "$target/davincid" || exit 25
        /bin/chmod 700 "$target/davincid" || exit 26
        # A matching version already running from this path is left alone, so
        # re-running install never restarts the daemon or ends a session.
        if [ -f "$plist" ]; then
          active=$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$plist" 2>/dev/null)
          if [ "$active" = "$target/davincid" ]; then
            if /bin/launchctl print "gui/$uid"/\(label) 2>/dev/null | /usr/bin/grep -q 'state = running'; then
              created_target=no
              /usr/bin/printf 'current\n'
              exit 0
            fi
          fi
        fi
        new="$staging/agent.plist"
        /usr/bin/plutil -create xml1 "$new" || exit 27
        /usr/bin/plutil -insert Label -string \(label) "$new" || exit 28
        /usr/bin/plutil -insert ProgramArguments -array "$new" || exit 29
        /usr/bin/plutil -insert ProgramArguments.0 -string "$target/davincid" "$new" || exit 30
        /usr/bin/plutil -insert RunAtLoad -bool true "$new" || exit 31
        /usr/bin/plutil -insert KeepAlive -dict "$new" || exit 32
        /usr/bin/plutil -insert KeepAlive.SuccessfulExit -bool false "$new" || exit 33
        /usr/bin/plutil -insert ProcessType -string Interactive "$new" || exit 34
        /usr/bin/plutil -insert LimitLoadToSessionType -string Aqua "$new" || exit 35
        /usr/bin/plutil -insert ThrottleInterval -integer 10 "$new" || exit 36
        /usr/bin/plutil -lint "$new" >/dev/null || exit 37
        /bin/chmod 600 "$new" || exit 38
        /bin/launchctl bootout "gui/$uid"/\(label) >/dev/null 2>&1 || true
        if ! /bin/mv -f "$new" "$plist"; then
          if [ "$had_plist" = yes ]; then
            /bin/mv -f "$staging/previous.plist" "$plist"
            /bin/launchctl bootstrap "gui/$uid" "$plist" >/dev/null 2>&1 || true
          fi
          exit 39
        fi
        if ! /bin/launchctl bootstrap "gui/$uid" "$plist" >/dev/null 2>&1; then
          /bin/rm -f "$plist"
          if [ "$had_plist" = yes ]; then
            /bin/mv -f "$staging/previous.plist" "$plist"
            /bin/launchctl bootstrap "gui/$uid" "$plist" >/dev/null 2>&1 || true
          fi
          exit 40
        fi
        i=0
        while [ "$i" -lt 50 ]; do
          if /bin/launchctl print "gui/$uid"/\(label) 2>/dev/null | /usr/bin/grep -q 'state = running'; then
            break
          fi
          /bin/sleep 0.1
          i=$((i+1))
        done
        if ! /bin/launchctl print "gui/$uid"/\(label) 2>/dev/null | /usr/bin/grep -q 'state = running'; then
          /bin/launchctl bootout "gui/$uid"/\(label) >/dev/null 2>&1 || true
          /bin/rm -f "$plist"
          if [ "$had_plist" = yes ]; then
            /bin/mv -f "$staging/previous.plist" "$plist"
            /bin/launchctl bootstrap "gui/$uid" "$plist" >/dev/null 2>&1 || true
          fi
          exit 41
        fi
        created_target=no
        /usr/bin/printf 'installed\\n'
        exit 0
        """
        return RemoteInstallCommand(script: script)
    }

    static func uninstall() -> RemoteInstallCommand {
        let label = RemoteShell.quote(RemoteInstallLayout.label)
        let script = """
        [ -n "$HOME" ] && [ "$HOME" != "/" ] || exit 10
        plist="$HOME/Library/LaunchAgents"/\(label).plist
        daemons="$HOME/Library/Application Support/daVinci/daemons"
        uid=$(/usr/bin/id -u) || exit 10
        /bin/launchctl bootout "gui/$uid"/\(label) >/dev/null 2>&1 || true
        /bin/rm -f "$plist" || exit 11
        /bin/rm -rf "$daemons" || exit 12
        if /bin/launchctl print "gui/$uid"/\(label) >/dev/null 2>&1; then exit 13; fi
        /usr/bin/printf 'uninstalled\\n'
        exit 0
        """
        return RemoteInstallCommand(script: script)
    }
}
