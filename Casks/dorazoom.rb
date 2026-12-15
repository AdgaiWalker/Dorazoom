cask "dorazoom" do
  version "1.3.0"
  sha256 "66e6498f7f17809730dad14e4a6ea0e88d625fd3a900b8d3c70518969927dab1"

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
