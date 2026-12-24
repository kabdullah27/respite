# Respite

A calm macOS cleaner. Free, local, and honest about what it can and can't do.

![License](https://img.shields.io/badge/license-GPL--3.0-blue)
![Platform](https://img.shields.io/badge/macOS-13%2B-lightgrey)
[![CI](https://github.com/kabdullah27/respite/actions/workflows/ci.yml/badge.svg)](https://github.com/kabdullah27/respite/actions/workflows/ci.yml)

Most cleaning apps are built around fear: big red numbers, warnings about a "slow Mac", one-click magic that deletes first and explains later. Respite takes the opposite approach — it scans, explains what it found and why it's safe to remove, and moves everything to the Trash so you can undo. If a number can't be trusted, it doesn't show that number at all.

<p align="center">
  <img src="assets/screens/home.webp" alt="Respite Home — status, storage, and one Clean Up My Mac button" width="100%">
</p>

<p align="center">
  <img src="assets/screens/diagnostic.webp" alt="Why Is My Mac Slow?" width="49%">
  <img src="assets/screens/temperature.webp" alt="Mac Temperature" width="49%">
</p>

## What it does

Every tool works the same way: a short explanation, one **Start Scan** button, a clear "X GB can be freed" summary, and one main action. Technical details stay behind **Show details**.

**Free Up Space**

- **Quick Clean** — app caches and old logs in one pass, grouped per app, each with a reason why it's safe to remove.
- **Large Files** — big files you haven't opened in a long time. Recently used files are never pre-selected.
- **Duplicate Files** (exact copies, hard-link aware) and **Similar Photos** (near-identical shots, EXIF-aware). One copy in every group is always kept.
- **Uninstall Apps** — removes an app together with its leftover files, and finds leftovers from apps you deleted long ago.
- **Browser Data** — cache, history, or cookies for Chrome, Arc, Brave, Edge, Firefox, and Safari. Open browsers are skipped, with an explanation why.

**Check Your Mac**

- **Why Is My Mac Slow?** — a plain-language status, what was found, and a button that takes you straight to the fix.
- **Why Is My Disk Full?** — shows which folders grew since yesterday, last week, or last month, with a button to the tool that can clean them. Can warn you before the disk fills up. Sizes only, kept on your Mac.
- **Heavy Apps** — the apps using the most memory and processor power, with Quit and Force Quit, plus "refresh without restarting".
- **Mac Temperature** and **Battery** — measured, not guessed.
- **SSD Life** — how much of your SSD's rated life is left, how much has been written to it, and any signs of failure. No password needed.
- Menu bar with a live health score, memory/storage/processor/temperature at a glance, and one-click **Clean Up Mac**.

**More Tools** (for advanced users, folded away by default)

- **Developer Cache** — Xcode, Homebrew, CocoaPods/SPM, Composer, Go, Cargo, Gradle/Maven, npm/Yarn/Bun, pip/uv, node_modules, and local AI app logs (models are never touched). For Rust it tells old builds in `target/` apart from the ones you still use; for Odoo it finds sessions and filestores whose database is gone.
- **DNS** — see which DNS servers your Mac uses, check the address of a domain, and clear the DNS cache.
- **Login Apps**, **Delete Permanently**, **Keyboard Lock** (hold key presses behind a full-screen overlay while you wipe the screen), and **Power On Lid Open** (firmware-level, reversible).

**Everywhere**

- Scans keep running when you switch tools; a banner shows what's still scanning.
- File-access permission status is always visible in the sidebar, with a one-click path to fix it.
- **English by default**, with full Indonesian — switch in Settings, which is also available right inside the main window.

## How it stays safe

- Everything removable goes to the **Trash** first. The only irreversible tool is Delete Permanently, behind a type-to-confirm step.
- Every destructive action is written to an audit **ledger before** it runs — exportable from Settings.
- A hard-coded protected list guards system paths; your own exclusions sit on top, right-clickable from any result.
- Every clean shows what will happen and asks first. Protected items are reported, never silently skipped or counted as "freed".

## What it won't tell you

- It won't claim to clean "purgeable" space — macOS reclaims that on its own, and pretending otherwise is how cleaners inflate their numbers.
- CPU temperature comes from the Mac's own sensors (Intel and Apple Silicon). If a Mac doesn't expose them, Respite shows the thermal state instead of inventing a number.
- It has no background network activity. The only network call is "Check for Updates", and only when you press the button.

## Download

**[Download Respite.dmg](https://github.com/kabdullah27/respite/releases/latest/download/Respite.dmg)** from GitHub, open it, and drag Respite to Applications. Older versions and checksums are on the [releases page](https://github.com/kabdullah27/respite/releases).

It is also on [Ko-fi](https://ko-fi.com/s/b18fe31629) — pay what you want, **$0 included**.

The app is **not notarized by Apple yet**, so macOS will warn you on first launch:
- Right-click the app → **Open**, or
- Go to **System Settings → Privacy & Security → Open Anyway**, or
- Run in Terminal:
  ```bash
  xattr -cr /Applications/Respite.app
  ```
That warning disappears once a Developer ID certificate is added to the release pipeline.

Every release DMG is built from this source code by [GitHub Actions](.github/workflows/release.yml). You can also build it yourself with `tools/build-dmg.sh`.

## Building from source

Requirements: Xcode 15+, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
xcodebuild -project Respite.xcodeproj -scheme Respite \
  -configuration Release -destination 'platform=macOS' build CODE_SIGNING_ALLOWED=NO
```

The core logic lives in `RespiteCore`, a UI-free Swift package:

```bash
cd RespiteCore && swift test
```

### Publishing a release

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `project.yml`, run `xcodegen generate`, and merge to `main`.
2. Tag that commit with the same version and push the tag:
   ```bash
   git tag v1.4.0 && git push origin v1.4.0
   ```

GitHub Actions runs the tests, builds the DMG, and publishes the release. It stops if the tag and the app version don't match.

## Why not the Mac App Store?

App Store apps must be sandboxed, and a sandboxed app cannot scan `~/Library`, read browser caches, manage login items, or stop processes. This isn't a workaround — it's the product. Respite is distributed directly, like most cleaners in this category (CleanMyMac included).

## License

[GPL-3.0](LICENSE). Use it, study it, change it — just keep derivatives open under the same terms.

Respite is free on GitHub, and on [Ko-fi](https://ko-fi.com/s/b18fe31629) as pay-what-you-want, $0 included. If you want to tip or support ongoing development directly, you can visit [ko-fi.com/kabdullah](https://ko-fi.com/kabdullah). That's not a contradiction: the GPL explicitly allows selling copies at any price, and it guarantees you get the same source and the same freedoms either way.
