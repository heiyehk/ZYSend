<div align="center">
  <img src="assets/images/zysend_logo.png" width="96" height="96" alt="ZYSend logo" />
  <h1>ZYSend</h1>
  <p>Cross-subnet encrypted LAN file and chat transfer tool.</p>
  <p>跨网段加密局域网文件与对话传输工具</p>

  <p>
    <a href="README.md">English</a> | <a href="README.zh-CN.md">简体中文</a>
  </p>

  <p>
    <img src="https://img.shields.io/badge/Flutter-3.x-02569B?logo=flutter&logoColor=white" alt="Flutter" />
    <img src="https://img.shields.io/badge/Platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android-2563EB" alt="Platforms" />
    <img src="https://img.shields.io/badge/TLS-ECDSA%20P--256-16A34A" alt="TLS" />
    <img src="https://img.shields.io/badge/License-Non--Commercial-orange" alt="License" />
  </p>
</div>

---

## Why ZYSend

ZYSend is inspired by LocalSend and focuses on two common home and office pain points:

1. **Cross-subnet & double-NAT reachability** — When devices sit on `192.168.0.x` and `192.168.1.x` (multicast blocked, TCP reachable), ZYSend scans adjacent subnets automatically, supports manual IP / CIDR / range rules, and reuses a single encrypted WebSocket so both sides can send messages and files even when only one direction can dial out.
2. **Chat-style text transfer** — Text messages appear as a conversation timeline with one-tap copy, clipboard send (`Ctrl+V` / right-click paste), clickable URL chips, delivery status, retry, and local history instead of saving `.txt` files.

## Features

- **Cross-subnet discovery**: UDP multicast/broadcast (`224.0.0.168:53318`) + concurrent HTTPS probe scanner for adjacent `/24` subnets, custom CIDR/IP ranges (`192.168.1`, `192.168.1.0/24`, `192.168.1.10-50`, `IP:port`), and direct IP connect.
- **Double-NAT duplex file transfer**: Pull (`GET`) when the receiver dialed the sender; automatic push upload (`POST`) when the sender dialed the receiver, plus encrypted WebSocket streaming fallback when secondary HTTP connections are blocked by proxies or firewalls.
- **TLS encryption by default**: Local self-signed ECDSA P-256 X.509v3 certificate generated in pure Dart on first launch. All discovery probes, chat messages, and file streams run over `HTTPS` / `WSS` with SHA-256 TOFU fingerprint pinning and mismatch blocking.
- **Conversation & media workflow**:
  - Local-only peer renaming (never synced to the remote device) with quick restore-original support.
  - Right-click (desktop) / long-press (mobile) context menu directly on the conversation list and inside chat headers.
  - Right-click image/file copy (Windows `CF_DIB` + `PNG` / `CF_HDROP`, macOS `NSPasteboard`, Android `ClipData` URI, Linux `wl-copy` / `xclip`), format-specific icons, enhanced image preview lightbox, and open/reveal-in-folder pills.
  - 3-mode receive policy: Off (prompt for unpaired devices), Whitelist, and Auto-accept.
- **11 languages & poetic localized random aliases**: Follow System plus Simplified Chinese, Traditional Chinese, English, Japanese, Korean, Spanish, French, German, Portuguese, Russian, and Arabic (RTL).
- **Platform integrations**:
  - **Windows**: Drag-and-drop into window, Right-Click **Send To → ZYSend** toggle (single-instance forwarding), non-admin firewall check with one-click elevated allow, per-user NSIS installer (`asInvoker`, no UAC shield).
  - **macOS**: Native `NSOpenPanel` pickers, `NSPasteboard` image/file copy, DMG packaging.
  - **Linux**: GTK 3 desktop runner with `zenity` / `kdialog` pickers, `.deb` and `.tar.gz` packages.
  - **Android**: System Share Sheet (`SEND` / `SEND_MULTIPLE` for text, images, videos, audio, and files), streaming SAF picker, `MediaStore` save to `Download/ZYSend`, APK install-permission prompt with auto-resume, edge-to-edge immersive status bar, multicast lock.
- **GitHub release update check**: Check for newer releases directly from the Settings footer.
- **Zero third-party Flutter plugins**: Only pure Dart dependencies (`crypto`, `path`, `pointycastle`, `uuid`), with thin native platform bridges. Windows builds work without enabling Developer Mode.

## Downloads

Tag-triggered releases on [GitHub Releases](https://github.com/heiyehk/ZYSend/releases) publish separate packages per platform and CPU architecture, plus `SHA256SUMS.txt`:

| Package | Target | Notes |
| --- | --- | --- |
| `ZYSend-Setup-<ver>-windows-x64.exe` | Windows 10/11 (x64) | Per-user NSIS installer (`%LOCALAPPDATA%\Programs\ZYSend`), no admin prompt |
| `ZYSend-<ver>-windows-x64-portable.zip` | Windows 10/11 (x64) | Extract and run `zysend.exe` |
| `ZYSend-<ver>-macos.dmg` | macOS (Apple Silicon / Intel) | Drag `ZYSend.app` to Applications |
| `ZYSend-<ver>-linux-x64.deb` | Debian / Ubuntu (x64) | Install with `sudo dpkg -i` |
| `ZYSend-<ver>-linux-x64.tar.gz` | Linux (x64) | Extract and run `./zysend` |
| `ZYSend-<ver>-android-arm64-v8a.apk` | Modern Android phones (64-bit ARM) | Recommended for most phones (~8.5 MB) |
| `ZYSend-<ver>-android-armeabi-v7a.apk` | Older Android devices (32-bit ARM) | For legacy 32-bit hardware |
| `ZYSend-<ver>-android-x86_64.apk` | Android emulators / x86_64 tablets | For emulators and x86_64 devices |

> Notes: Release APKs fall back to debug signing unless repository signing secrets are configured. Unsigned macOS builds can be opened via right-click → Open or `xattr -cr /Applications/ZYSend.app`. On Windows, allow ZYSend in the Firewall prompt or use the one-click button inside ZYSend (default TCP/UDP port `53318`).

## Development

Requirements: Flutter stable (Dart `^3.13.5`), JDK 17 + Android SDK (Android), Visual Studio C++ workload (Windows), Xcode (macOS), GTK 3 + CMake + Ninja (Linux).

```bash
flutter pub get
flutter analyze
flutter test

# Android (split-ABI APKs)
flutter build apk --release --split-per-abi

# Windows
flutter build windows --release

# macOS
flutter build macos --release

# Linux
flutter build linux --release
```

Build the Windows NSIS installer locally (requires NSIS 3.x):

```powershell
makensis /INPUTCHARSET UTF8 /DAPP_VERSION=0.0.1 installer\zysend.nsi
```

## Automated Releases (GitHub Actions)

- `.github/workflows/ci.yml` runs `flutter analyze` and `flutter test` on pushes and PRs.
- `.github/workflows/release.yml` runs on `v*` tags (and manual `workflow_dispatch`):
  - Builds separate Android APKs (`arm64-v8a`, `armeabi-v7a`, `x86_64`)
  - Builds Windows x64 NSIS installer and portable ZIP
  - Builds Linux x64 `.deb` and `.tar.gz`
  - Builds macOS `.dmg`
  - Publishes all 8 packages plus `SHA256SUMS.txt` to GitHub Releases

To cut a release:

```bash
git tag v0.0.1
git push origin v0.0.1
```

## License

Copyright (c) 2026 **heiyehk** (`heiyehk@foxmail.com`).

This project is licensed under the **[ZYSend Non-Commercial Attribution and Notification License](LICENSE)**:
- Free for **non-commercial** use, copying, modification, and redistribution.
- **Commercial use is prohibited** without prior written permission.
- You **must** keep attribution to `heiyehk` and link back to [https://github.com/heiyehk/ZYSend](https://github.com/heiyehk/ZYSend).
- You **must notify the author by email** (`heiyehk@foxmail.com`) before or upon distributing copies or publishing modified versions.
