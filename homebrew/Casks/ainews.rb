# Homebrew cask for AiNews, ready to copy into a tap repository (fidok15/homebrew-tap,
# path Casks/ainews.rb). This is the template: scripts/release.sh fills in version and
# sha256 as dist/ainews.rb, and every release carries that file as an asset. Copy the
# release's ainews.rb into the tap.
cask "ainews" do
  version "0.1.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/fidok15/AiNews/releases/download/v#{version}/AiNews.zip"
  name "AiNews"
  desc "Menu bar app for AI papers, AI company news and trending GitHub repositories"
  homepage "https://github.com/fidok15/AiNews"

  depends_on macos: ">= :golden_gate"
  depends_on arch: :arm64

  app "AiNews.app"
  binary "#{appdir}/AiNews.app/Contents/MacOS/ainews"

  uninstall quit: "io.github.fidok15.AiNews"

  zap trash: "~/Library/Application Support/AiNews"

  caveats <<~EOS
    AiNews is not signed with a Developer ID, so macOS blocks it the first time.
    Open System Settings > Privacy & Security and choose Open Anyway for AiNews.
    Update with brew upgrade --cask ainews (ainews update defers to Homebrew).
  EOS
end
