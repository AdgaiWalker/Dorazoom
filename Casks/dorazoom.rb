cask "dorazoom" do
  version "1.2.2"
  sha256 "fe4f79ba975a44738b55c9eb3b4ce1a9e766370da5854b31d6f11169f23a377e"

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
