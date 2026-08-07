# Homebrew Cask — scaffolded, not yet functional.
#
# A cask needs a real hosted release artifact (url + sha256) to install
# anything. This repo has no tagged GitHub release yet, so the fields below
# are placeholders, not real values — `brew install --cask` against this
# file will fail until you:
#
#   1. Build a release archive:   ./scripts/build-app.sh release
#      then zip dist/Guzzler.app -> Guzzler-<version>.zip
#   2. Publish it as a GitHub release asset (or any stable HTTPS URL).
#   3. Fill in `version`, `sha256` (from `shasum -a 256 Guzzler-<version>.zip`),
#      and `url` below with the real values.
#   4. Either submit this to homebrew/cask, or `brew install --cask ./Casks/guzzler.rb`
#      locally, or host it in your own tap (`brew tap <you>/guzzler`).
#
# Until then, use `./scripts/build-app.sh` directly — see the README.

cask "guzzler" do
  version "0.1.0" # PLACEHOLDER — bump to match the tagged release
  sha256 "0000000000000000000000000000000000000000000000000000000000000000" # PLACEHOLDER

  url "https://github.com/austinhermann/guzzler/releases/download/v#{version}/Guzzler-#{version}.zip" # PLACEHOLDER — no release exists at this URL yet
  name "Guzzler"
  desc "Menu bar app showing Claude Code token usage as water consumed"
  homepage "https://github.com/austinhermann/guzzler" # PLACEHOLDER — update if hosted elsewhere

  depends_on macos: ">= :ventura" # macOS 13, matching Package.swift's platforms

  app "Guzzler.app"

  zap trash: [
    "~/Library/Application Support/Guzzler",
    "~/.guzzler",
    "~/Library/Preferences/com.austinhermann.guzzler.plist",
  ]
end
