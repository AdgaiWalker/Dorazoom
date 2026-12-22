cask "dorazoom" do
  version "1.5.0"
  sha256 "42c0369f7a634eb578e3949fffb94de58bdac53722e9e42abbfb0dcb7a109465"

  url "https://github.com/AdgaiWalker/Dorazoom/releases/download/v#{version}/DoraZoom-#{version}-macOS.dmg"
  name "DoraZoom"
  desc "Native macOS screen zoom, annotation, OCR screenshot, and recording tool"
  homepage "https://dorazoom.goodloop.si/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"

  app "DoraZoom.app"
  binary "#{appdir}/DoraZoom.app/Contents/Helpers/dorazoom"

  zap trash: [
    "~/Library/Application Support/com.duola.dorazoom",
    "~/Library/Caches/com.duola.dorazoom",
    "~/Library/Preferences/com.duola.dorazoom.plist",
    "~/Library/Saved Application State/com.duola.dorazoom.savedState",
  ]
end
