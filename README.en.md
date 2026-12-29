<div align="center">
  <a href="https://lumofyi.com">
    <img src="./assets/lumo-brand.png" width="76" alt="Lumo Logo" style="border-radius: 16px;" />
  </a>

  # Lumo Notes（简光.便签）

  [简体中文](./README.md) · **English**

  **Crafted by [Lumo AI Directory · lumofyi.com](https://lumofyi.com)**

  A native macOS desktop sticky note & todo checklist app pinned to the wallpaper layer, with Apple Reminders sync, iCloud Drive sync, and local-keychain AI weekly reports.

  [![Website](https://img.shields.io/badge/Lumo-lumofyi.com-B13621?style=flat-square)](https://lumofyi.com)
  [![License](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](./LICENSE)
  [![macOS](https://img.shields.io/badge/macOS-13%2B%20(Universal)-black?style=flat-square)](#download)
  [![CI](https://img.shields.io/github/actions/workflow/status/lumofyi/lumo-notes/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/lumofyi/lumo-notes/actions)

  <a name="download"></a>
  ### Download (Universal · Ready Out of the Box)

  - **[All Releases & Downloads →](https://github.com/lumofyi/lumo-notes/releases/latest)**
  - Homebrew Cask manifest: [packaging/homebrew/lumo-notes.rb](./packaging/homebrew/lumo-notes.rb)
</div>

---

## Highlights

- **Pinned to the Wallpaper Layer**: Uses `normalWindow - 1` level so notes stay visible on the desktop across all Spaces without ever covering active app windows.
- **Native Glass & Paper Skins**: Supports native `NSGlassEffectView` Liquid Glass on macOS 26+ (graceful `.hudWindow` fallback on macOS 13–25), procedural paper textures, system dark/light auto-switching, and custom background images.
- **Lossless Text ↔ Checklist Conversion**: Preserves item IDs, completion state, priorities, due dates, and Reminder links when switching between plain text and checklist modes (`【Project】` headers map cleanly to global projects).
- **Projects, Priorities, Notes & Drag-and-Drop**: Global project management (color, reorder, archive without deleting history), P0/P1/P2 priorities, inline notes, link detection, drag reordering, and delete confirmation for non-empty notes.
- **Apple Reminders Sync**: Quick This Week / Next Week due-date picker synced directly to macOS Reminders.
- **Local-First AI Weekly Reports**: Completed items are grouped weekly with one-click prompt copy. Configure your own API key (stored **strictly in your local macOS Keychain**) to call DeepSeek or any OpenAI-compatible HTTPS endpoint directly — zero intermediary servers.
- **Lumo Unified Account Sync + Local-First + iCloud Drive**: Optionally sign in with the same account as [lumofyi.com](https://lumofyi.com) (WeChat Official Account QR, SMS code, or email code) to sync notes, projects, and completion history across devices with optimistic locking and lossless merge — while keeping full offline/local and iCloud Drive support.
- **Secure Auto-Update**: Uses Lumo's own HTTPS server (`https://app.lumofyi.com/api/v1/release/notes/update.json`) as the primary feed with automatic fallback to GitHub Releases `latest.json`. Supports live download progress, SHA-256 checksum, bundle ID, version, and code signature integrity verification before safe in-place replacement.

---

## Build & Test From Source

```bash
# Strict Swift typecheck
swiftc -typecheck -warnings-as-errors -swift-version 5 Sources/*.swift

# Client unit tests
bash Tests/run.sh

# Build universal macOS app (arm64 + x86_64)
./build.sh

# Package DMG & ZIP
./release.sh

# Optional Go backend checks
cd server && go vet ./... && go test -race -v ./...
```

> **First-launch note**: Official release builds are signed with an Apple Developer ID certificate and notarized by Apple — drag to *Applications* and open directly. Only self-built or CI ad-hoc builds require allowing once in *System Settings → Privacy & Security* or running `xattr -cr "/Applications/简光.便签.app"`.

## Links

- **Website**: [https://lumofyi.com](https://lumofyi.com) (Lumo AI Directory)
- **Issues**: [GitHub Issues](https://github.com/lumofyi/lumo-notes/issues)
- **License**: [MIT](./LICENSE)
