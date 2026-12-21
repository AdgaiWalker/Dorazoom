cask "dorazoom" do
  version "1.4.0"
  sha256 "41e6f01a770e98aae8f8e978ace259303132a266fbf1f75dbea9eba65fde6e1e"

  url "https://github.com/AdgaiWalker/Dorazoom/releases/download/v#{version}/DoraZoom-#{version}-macOS.dmg"
  name "DoraZoom"
  desc "Native macOS screen zoom, annotation, OCR screenshot, and recording tool"
  homepage "https://dorazoom.iwalk.pro/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"

  app "DoraZoom.app"

  zap trash: [
    "~/Library/Application Support/com.duola.dorazoom",
    "~/Library/Caches/com.duola.dorazoom",
    "~/Library/Preferences/com.duola.dorazoom.plist",
    "~/Library/Saved Application State/com.duola.dorazoom.savedState",
  ]
end
