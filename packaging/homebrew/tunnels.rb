# Homebrew cask for Tunnels. Not published yet: it goes in a tap
# (github.com/k4but0s4n/homebrew-tap, Casks/tunnels.rb) once the main
# repository and its releases are public. scripts/update-cask.sh fills in
# version and sha256 from a release DMG. See docs/releasing.md.
cask "tunnels" do
  version "1.2.0"
  sha256 "4425449cc14ac46fdc8df5963a43f9c96348c17e55e5ef368b78829adc15b8e7"

  url "https://github.com/k4but0s4n/tunnels/releases/download/v#{version}/Tunnels-#{version}.dmg"
  name "Tunnels"
  desc "Menu bar app that keeps SSH tunnels up without getting you banned"
  homepage "https://github.com/k4but0s4n/tunnels"

  livecheck do
    url :url
    strategy :github_latest
  end

  # Tunnels updates itself with Sparkle once updates are on.
  auto_updates true
  depends_on macos: :sonoma

  app "Tunnels.app"
  binary "#{appdir}/Tunnels.app/Contents/Helpers/tunnels"

  uninstall quit: "io.github.k4but0s4n.tunnels"

  zap trash: [
    "~/Library/Application Support/Tunnels",
    "~/Library/Caches/io.github.k4but0s4n.tunnels",
    "~/Library/HTTPStorages/io.github.k4but0s4n.tunnels",
    "~/Library/Preferences/io.github.k4but0s4n.tunnels.plist",
  ]
end
