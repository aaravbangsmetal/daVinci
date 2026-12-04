# Homebrew cask for daVinci.
#
# The checked-in copy is the shape used by tests and by `scripts/package`.
# The package command rewrites a copy in its artifact directory with the real
# release version and the SHA-256 of the universal zip. Never publish this
# placeholder with :no_check; publish the generated cask from a release.
cask "davinci" do
  version "0.0.0"
  sha256 :no_check

  url "https://github.com/aaravbangsmetal/daVinci/releases/download/v#{version}/daVinci-#{version}.zip"
  name "daVinci"
  desc "Terminal multiplexer with persistent sessions and browser panes"
  homepage "https://github.com/aaravbangsmetal/daVinci"

  depends_on macos: :sonoma

  app "daVinci.app"
  binary "#{appdir}/daVinci.app/Contents/Resources/bin/davinci"

  uninstall launchctl: "com.davinci.app.agent",
            quit:      "com.davinci.app"

  zap trash: [
    "~/Library/Application Support/daVinci",
    "~/Library/Caches/com.davinci.app",
    "~/Library/Caches/daVinci",
    "~/Library/Cookies/com.davinci.app.binarycookies",
    "~/Library/HTTPStorages/com.davinci.app",
    "~/Library/HTTPStorages/com.davinci.app.binarycookies",
    "~/Library/LaunchAgents/com.davinci.agent.plist",
    "~/Library/LaunchAgents/com.davinci.app.agent.plist",
    "~/Library/Logs/daVinci",
    "~/Library/Preferences/com.davinci.app.plist",
    "~/Library/Saved Application State/com.davinci.app.savedState",
    "~/Library/WebKit/com.davinci.app",
  ]
end
