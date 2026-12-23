# Homebrew cask for Tunnels. It is published in the tap
# github.com/k4but0s4n/homebrew-tap, as Casks/tunnels.rb. For each release,
# scripts/update-cask.sh fills in version and sha256 from the DMG; then copy
# this file to the tap. See docs/releasing.md.
cask "tunnels" do
  version "3.0.1"
  sha256 "104a3bd7a905d650f641fc5d0eb6fe60a97824653a0844ed8895ee66edbd0e3b"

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
