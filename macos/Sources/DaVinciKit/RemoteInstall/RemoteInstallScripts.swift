import Foundation

/// Fixed remote scripts. Every value that varies is validated first and
/// shell-quoted anyway. Paths are relative to the remote `$HOME`; no script
/// uses `sudo`, writes under `/Applications`, or targets a non-GUI launchd
/// domain.
enum RemoteInstallScripts {
    static func inspect() -> RemoteInstallCommand {
        let label = RemoteShell.quote(RemoteInstallLayout.label)
        let serviceName = RemoteShell.quote(RemoteInstallLayout.linuxServiceName)
        let script = """
        [ -n "$HOME" ] && [ "$HOME" != "/" ] || exit 10
        os_name=$(uname -s 2>/dev/null) || exit 10
        arch_name=$(uname -m 2>/dev/null || true)
        printf 'os=%s\\n' "$os_name"
        if [ -n "$arch_name" ]; then
          printf 'arch=%s\\n' "$arch_name"
        fi
        if [ "$os_name" = "Linux" ]; then
          if command -v systemctl >/dev/null 2>&1 && systemctl --user is-active --quiet \(serviceName) >/dev/null 2>&1; then
            printf 'loaded=yes\\n'
          else
            printf 'loaded=no\\n'
          fi
          d="$HOME/.local/share/davinci/daemons"
          if [ -d "$d" ]; then
            for v in "$d"/*; do
              [ -d "$v" ] || continue
              [ -f "$v/davincid" ] || continue
              name=${v##*/}
              case $name in
                ''|.*|*[!A-Za-z0-9.+-]*) continue ;;
              esac
              printf 'version=%s\\n' "$name"
              h=$(sha256sum "$v/davincid" 2>/dev/null | awk '{print $1}')
              printf 'hash=%s=%s\\n' "$name" "$h"
            done
          fi
          exit 0
        fi
        uid=$(/usr/bin/id -u) || exit 10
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

    static func installLinux(
        version: RemoteInstallVersion,
        sha256: String,
        expectedArchitecture: String
    ) -> RemoteInstallCommand {
        let serviceName = RemoteShell.quote(RemoteInstallLayout.linuxServiceName)
        let installedVersion = RemoteShell.quote(version.text)
        let expectedHash = RemoteShell.quote(sha256)
        let expectedArch = RemoteShell.quote(expectedArchitecture)
        let script = """
        [ -n "$HOME" ] && [ "$HOME" != "/" ] || exit 10
        umask 077
        state="$HOME/.local/share/davinci"
        daemons="$state/daemons"
        target="$daemons"/\(installedVersion)
        unit_dir="$HOME/.config/systemd/user"
        unit="$unit_dir"/\(serviceName)
        mkdir -p "$daemons" "$unit_dir" || exit 11
        staging=$(mktemp -d "$state/.install.XXXXXX") || exit 12
        created_target=no
        had_unit=no
        cleanup() {
          rm -rf "$staging"
          if [ "$created_target" = yes ]; then rm -rf "$target"; fi
        }
        trap cleanup EXIT HUP INT TERM
        if [ -f "$unit" ]; then
          cp -p "$unit" "$staging/previous.service" || exit 13
          had_unit=yes
        fi
        cat > "$staging/davincid" || exit 14
        chmod 700 "$staging/davincid" || exit 15
        h=$(sha256sum "$staging/davincid" | awk '{print $1}') || exit 16
        if [ "$h" != \(expectedHash) ]; then exit 17; fi
        remote_arch=$(uname -m 2>/dev/null) || exit 19
        case "$remote_arch" in
          x86_64) norm_arch=x86_64 ;;
          aarch64|arm64) norm_arch=arm64 ;;
          *) exit 20 ;;
        esac
        if [ "$norm_arch" != \(expectedArch) ]; then exit 21; fi
        if [ -d "$target" ]; then
          old=$(sha256sum "$target/davincid" 2>/dev/null | awk '{print $1}')
          if [ "$old" != \(expectedHash) ]; then exit 23; fi
        else
          mkdir -p "$target" || exit 24
          created_target=yes
        fi
        mv -f "$staging/davincid" "$target/davincid" || exit 25
        chmod 700 "$target/davincid" || exit 26
        if [ -f "$unit" ] && grep -qF "ExecStart=$target/davincid" "$unit" 2>/dev/null; then
          if command -v systemctl >/dev/null 2>&1 && systemctl --user is-active --quiet \(serviceName) >/dev/null 2>&1; then
            created_target=no
            printf 'current\\n'
            exit 0
          fi
        fi
        new="$staging/service"
        cat > "$new" <<EOF || exit 27
        [Unit]
        Description=daVinci Remote Daemon

        [Service]
        ExecStart=$target/davincid
        Restart=on-failure
        RestartSec=10

        [Install]
        WantedBy=default.target
        EOF
        chmod 600 "$new" || exit 38
        if ! mv -f "$new" "$unit"; then
          if [ "$had_unit" = yes ]; then
            mv -f "$staging/previous.service" "$unit" || true
          fi
          exit 39
        fi
        if command -v systemctl >/dev/null 2>&1; then
          systemctl --user daemon-reload >/dev/null 2>&1 || true
          if ! systemctl --user enable --now \(serviceName) >/dev/null 2>&1; then
            rm -f "$unit"
            if [ "$had_unit" = yes ]; then
              mv -f "$staging/previous.service" "$unit" || true
              systemctl --user daemon-reload >/dev/null 2>&1 || true
              systemctl --user enable --now \(serviceName) >/dev/null 2>&1 || true
            fi
            exit 40
          fi
          if ! systemctl --user is-active --quiet \(serviceName) >/dev/null 2>&1; then
            systemctl --user disable --now \(serviceName) >/dev/null 2>&1 || true
            rm -f "$unit"
            if [ "$had_unit" = yes ]; then
              mv -f "$staging/previous.service" "$unit" || true
              systemctl --user daemon-reload >/dev/null 2>&1 || true
              systemctl --user enable --now \(serviceName) >/dev/null 2>&1 || true
            fi
            exit 41
          fi
        fi
        created_target=no
        printf 'installed\\n'
        exit 0
        """
        return RemoteInstallCommand(script: script)
    }

    static func uninstallLinux() -> RemoteInstallCommand {
        let serviceName = RemoteShell.quote(RemoteInstallLayout.linuxServiceName)
        let script = """
        [ -n "$HOME" ] && [ "$HOME" != "/" ] || exit 10
        unit="$HOME/.config/systemd/user"/\(serviceName)
        daemons="$HOME/.local/share/davinci/daemons"
        if command -v systemctl >/dev/null 2>&1; then
          systemctl --user disable --now \(serviceName) >/dev/null 2>&1 || true
          systemctl --user daemon-reload >/dev/null 2>&1 || true
        fi
        rm -f "$unit" || exit 11
        rm -rf "$daemons" || exit 12
        if command -v systemctl >/dev/null 2>&1 && systemctl --user is-active --quiet \(serviceName) >/dev/null 2>&1; then
          exit 13
        fi
        printf 'uninstalled\\n'
        exit 0
        """
        return RemoteInstallCommand(script: script)
    }
}
