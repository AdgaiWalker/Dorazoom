cask "dorazoom" do
  version "1.5.0"
  sha256 "551702922087164c74221ec2e33c314e97856686beb24232866c50dc0e312a7f"

  url "https://github.com/AdgaiWalker/Dorazoom/releases/download/v#{version}/DoraZoom-#{version}-macOS.dmg"
  name "DoraZoom"
  desc "Native macOS screen zoom, annotation, OCR screenshot, and recording tool"
  homepage "https://github.com/AdgaiWalker/Dorazoom"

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
