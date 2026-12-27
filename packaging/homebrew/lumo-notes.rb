cask "lumo-notes" do
  version "1.2.0"
  sha256 :no_check

  url "https://github.com/lumofyi/lumo-notes/releases/download/v#{version}/%E7%AE%80%E5%85%89.%E4%BE%BF%E7%AD%BE-#{version}.dmg"
  name "简光.便签"
  name "Lumo Notes"
  desc "Desktop glass sticky notes, checklists, Apple Reminders sync, and local-keychain AI weekly reports"
  homepage "https://lumofyi.com"

  depends_on macos: ">= :ventura"

  app "简光.便签.app"

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-cr", "#{appdir}/简光.便签.app"],
                   sudo: false
  end

  zap trash: [
    "~/Library/Application Support/LumoNotes",
    "~/Library/Preferences/com.lumofyi.lumo-notes.plist",
  ]
end
