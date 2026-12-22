# Homebrew cask for Tunnels. Not published yet: it goes in a tap
# (github.com/k4but0s4n/homebrew-tap, Casks/tunnels.rb) once the main
# repository and its releases are public. scripts/update-cask.sh fills in
# version and sha256 from a release DMG. See docs/releasing.md.
cask "tunnels" do
  version "2.2.0"
  sha256 "8b5d476e338268a6a1ea14ccb3a8d8eb4c3adae2919525707c25000288aa97f6"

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
