import Foundation

/// Match process facts, never a terminal-controlled window title. Only known
/// bundle identifiers are sent to Launch Services, including for SSH panes.
struct ProgramBadge: Equatable {
    let symbol: String
    let bundleID: String?

    static let terminal = ProgramBadge(symbol: "terminal.fill", bundleID: "com.apple.Terminal")

    static func resolve(name: String, executable: String?, processName: String? = nil) -> Self {
        let binary = executable?.split(separator: "/").last.map(String.init)
        for candidate in [name, processName, binary].compactMap({ $0 }) {
            let key = candidate.lowercased().replacingOccurrences(of: " ", with: "")
            if let badge = catalog[key] { return badge }
            let unversioned = key.prefix { !$0.isNumber && $0 != "." }
            if key.dropFirst(unversioned.count).allSatisfy({ $0.isNumber || $0 == "." }),
               let badge = catalog[String(unversioned)] { return badge }
        }
        return terminal
    }

    static let catalog: [String: ProgramBadge] = {
        var badges: [String: ProgramBadge] = [:]
        func add(_ symbol: String, _ names: String, _ bundle: String? = nil) {
            for name in names.split(whereSeparator: \.isWhitespace) {
                badges[String(name)] = ProgramBadge(symbol: symbol, bundleID: bundle)
            }
        }
        add("sun.max.fill", "claude claudecode claude-code @anthropic-ai/claude-code", "com.anthropic.claudefordesktop")
        add("hexagon.fill", "codex codex-cli @openai/codex", "com.openai.codex")
        add("cursorarrow.square.fill", "cursor cursor-agent cursoragent", "com.todesktop.230313mzl4w4u92")
        add("sparkles", """
            gemini gemini-cli aider opencode continue goose llm fabric mods sgpt gpt codellama pi amp
            kimi qwen grok
            """)
        add("bubble.left.fill", "chatgpt openai", "com.openai.chat")
        add("brain", "ollama llama llama-server llama-cli mlx lmstudio vllm", "com.electron.ollama")
        add("chevron.left.forwardslash.chevron.right", "code vscode visualstudiocode", "com.microsoft.VSCode")
        add("hammer.fill", "xcode xcodebuild xcrun simctl xctrace", "com.apple.dt.Xcode")
        add("pencil", "subl subl_text", "com.sublimetext.4")
        add("square.and.pencil", "zed", "dev.zed.Zed")
        add("curlybraces", "idea intellij", "com.jetbrains.intellij")
        add("curlybraces", "pycharm", "com.jetbrains.pycharm")
        add("curlybraces", "webstorm", "com.jetbrains.WebStorm")
        add("curlybraces", "goland", "com.jetbrains.goland")
        add("curlybraces", """
            rustrover clion rider phpstorm rubymine fleet eclipse netbeans android-studio studio
            """)
        add("square.and.pencil", """
            vi vim gvim nvim neovim vimdiff nvimdiff view ex nano pico emacs emacsclient helix hx kak
            kakoune micro joe ed lapce
            """)
        add("arrow.triangle.branch", """
            git git-lfs git-remote-https git-upload-pack lazygit tig gitui delta diff difft difftastic
            hg jj svn fossil bzr sapling sl gitk
            """)
        add("link", "gh glab hub github act gitea tea circleci buildkite-agent gitlab-runner")
        add("network", """
            ssh ssh-add ssh-agent ssh-keygen ssh-copy-id sshfs sshpass mosh mosh-client telnet nc ncat
            netcat socat netstat ifconfig ip route ping ping6 traceroute mtr nmap dig nslookup host
            whois tcpdump tshark tailscale wireguard wg openvpn
            """)
        add("arrow.left.arrow.right", "scp sftp ftp lftp rsync rclone syncthing unison wormhole croc")
        add("globe", """
            curl curlie wget wget2 aria2c http https httpie xh websocat wscat ngrok cloudflared caddy
            nginx httpd apachectl traefik haproxy uvicorn gunicorn hypercorn flask django rails puma
            vite webpack next nuxt astro serve
            """)
        add("safari", "safari", "com.apple.Safari")
        add("globe", "chrome googlechrome google-chrome chromium", "com.google.Chrome")
        add("globe", "firefox", "org.mozilla.firefox")
        add("shippingbox.fill", "docker docker-compose docker-buildx dockerd dockerdesktop", "com.docker.docker")
        add("shippingbox", """
            podman nerdctl container containerd buildah skopeo colima lima limactl rancher orbstack
            multipass vagrant packer
            """)
        add("square.stack.3d.up", """
            kubectl k9s k3s kind helm kubectx kubens minikube kustomize eksctl argocd flux istioctl
            skaffold tilt oc
            """)
        add("cloud.fill", """
            aws aws-vault sam cdk gcloud gsutil bq az aliyun doctl hcloud fly flyctl heroku railway
            render vercel netlify firebase supabase wrangler terraform tofu terragrunt pulumi ansible
            ansible-playbook chef puppet salt vault consul nomad
            """)
        add("cylinder.fill", """
            psql postgres pg_dump pg_restore pgcli mysql mysqld mysqlsh mycli mariadb sqlite sqlite3
            litecli duckdb redis-cli redis-server valkey-cli mongo mongosh mongod couchdb clickhouse
            influx influxd cassandra cqlsh prisma drizzle datagrip
            """)
        add("waveform.path.ecg", """
            top htop btop bottom btm glances nvtop iotop iftop powermetrics vm_stat dstat sar iostat
            lsof ps pgrep watch uptime time hyperfine perf strace dtrace dtruss prometheus grafana
            """)
        add("ladybug.fill", "lldb gdb debugserver dlv pdb ipdb valgrind leaks instruments rr debugpy")
        add("testtube.2", """
            pytest py.test tox nox jest vitest mocha ava tap playwright cypress rspec cucumber junit
            phpunit bats junit5 swift-testing
            """)
        add("checkmark.circle", """
            eslint prettier biome tsc tslint black isort ruff mypy pyright pylint flake8 shellcheck
            shfmt swiftlint swiftformat zigfmt rustfmt gofmt golangci-lint clang-format clang-tidy
            pre-commit
            """)
        add("swift", "swift swiftc swift-build swift-test sourcekit-lsp")
        add("chevron.left.forwardslash.chevron.right", """
            python python3 pythonw pypy ipython jupyter jupyter-lab jupyter-notebook idle ruby irb rake
            perl php lua luajit julia r rscript node nodejs deno bun ts-node tsx tsserver java javac
            jshell kotlin kotlinc scala sbt clojure lein dotnet mono go gopls zig zls rustc
            rust-analyzer elixir iex mix erl ghc ghci ghcup cabal ocaml dune dart flutter racket scheme
            nim crystal groovy
            """)
        add("hammer", """
            make gmake cmake ninja bazel bazelisk meson gcc g++ cc c++ clang clang++ ld ar as ranlib
            strip libtool autotools autoconf automake configure gradle gradlew mvn mvnw ant buck buck2
            just task cargo trunk wasm-pack esbuild rollup parcel turborepo turbo nx
            """)
        add("shippingbox", """
            brew port apt apt-get apt-cache pacman yum dnf snap flatpak nix nix-shell nix-env npm npx
            pnpm yarn yarnpkg bunx corepack pip pip3 pipx uv uvx poetry pipenv conda mamba pyenv
            virtualenv gem bundler bundle composer cocoapods pod carthage rustup nvm fnm volta asdf mise
            sdk sdkman
            """)
        add("magnifyingglass", """
            rg ripgrep grep egrep fgrep ag ack find fd fzf skim sk locate mdfind which whereis peco
            """)
        add("folder.fill", """
            ls exa eza lsd tree ranger yazi lf nnn broot vifm mc zoxide cd pwd du df ncdu dust duf
            diskutil
            """)
        add("doc.text", """
            less more most man info tldr cat bat head tail strings hexdump xxd file stat wc tee log
            journalctl multitail lnav glow pandoc latex pdflatex typst
            """)
        add("text.alignleft", """
            sed awk gawk mawk jq yq xq sort uniq cut paste tr xargs column fmt split sponge miller mlr
            csvkit fx gron
            """)
        add("archivebox.fill", "tar zip unzip gzip gunzip bzip2 xz zstd 7z 7zz rar unrar compress ditto")
        add("rectangle.split.3x1", "tmux screen zellij byobu wezterm kitty alacritty ghostty iterm2 davinci davincid")
        add("lock.fill", "gpg gpg2 age openssl pass op keychain security sops pinentry sudo su doas")
        add("film", "ffmpeg ffprobe ffplay mpv vlc yt-dlp youtube-dl handbrakecli")
        add("photo", "magick convert identify sips inkscape blender gimp pngquant optipng")
        add("music.note", "mpc mpd sox afplay spotify cmus ncmpcpp")
        add("clock", "sleep cron crontab at date cal caffeinate timedatectl")
        return badges
    }()
}
