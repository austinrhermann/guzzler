cask "guzzler" do
  version "0.1.0"
  sha256 "d4ab09d7838c5d674eb9eaff19dbf5aa0924d717eab34b72238691c1ff05a920"

  url "https://github.com/austinrhermann/guzzler/releases/download/v#{version}/Guzzler-#{version}.zip"
  name "Guzzler"
  desc "Menu bar app showing Claude Code token usage as water consumed"
  homepage "https://github.com/austinrhermann/guzzler"

  depends_on macos: :ventura # macOS 13, matching Package.swift's platforms

  app "Guzzler.app"

  # Not signed/notarized — Gatekeeper will block a plain launch. Users need
  # to right-click -> Open once, or `xattr -d com.apple.quarantine`.
  caveats <<~EOS
    Guzzler isn't signed or notarized. The first launch, right-click
    Guzzler.app in Applications and choose Open, then confirm the
    Gatekeeper prompt.
  EOS

  zap trash: [
    "~/Library/Application Support/Guzzler",
    "~/.guzzler",
    "~/Library/Preferences/com.austinhermann.guzzler.plist",
  ]
end
