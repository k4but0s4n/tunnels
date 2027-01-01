# Homebrew cask for Tunnels. It is published in the tap
# github.com/k4but0s4n/homebrew-tap, as Casks/tunnels.rb. For each release,
# scripts/update-cask.sh fills in version and sha256 from the DMG; then copy
# this file to the tap. See docs/releasing.md.
cask "tunnels" do
  version "5.4.0"
  sha256 "76b825d0a10638185b7d8f5995f5326498797a521e08b27b9579c08cc207c424"

  url "https://github.com/k4but0s4n/tunnels/releases/download/v#{version}/Tunnels-#{version}.dmg"
  name "Tunnels"
  desc "SSH tunnels, terminal and port sharing that never get you banned"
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
