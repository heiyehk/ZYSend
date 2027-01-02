<div align="center">
  <img src="assets/images/zysend_logo.png" width="88" height="88" alt="ZYSend" />
  <h1>ZYSend</h1>
  <p>Cross-subnet encrypted LAN file and chat transfer tool.<br/>跨网段加密局域网文件与对话传输工具</p>
  <p><a href="README.md">English</a> | <a href="README.zh-CN.md">简体中文</a></p>
  <p>
    <img src="https://img.shields.io/badge/Flutter-3.x-02569B?logo=flutter&logoColor=white" alt="Flutter" />
    <img src="https://img.shields.io/badge/Platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android-2563EB" alt="Platforms" />
    <img src="https://img.shields.io/badge/TLS-ECDSA%20P--256-16A34A" alt="TLS" />
    <img src="https://img.shields.io/badge/License-Non--Commercial-orange" alt="License" />
  </p>
</div>

<p align="center">
  <img src="docs/screenshots/desktop-en.png" width="68%" alt="ZYSend Desktop (Light)" />
  &nbsp;
  <img src="docs/screenshots/mobile-en.png" width="23.5%" alt="ZYSend Mobile (Dark)" />
</p>

ZYSend is a lightweight LAN file and message transfer tool for Windows, macOS, Linux, and Android. With a small footprint and low memory usage, it connects devices directly over TLS-encrypted LAN links without accounts or cloud servers. Send text, screenshots, and files in a familiar chat-style timeline—complete with cross-subnet discovery and direct connection, topic-based message groups, offline queueing (auto-sends when the peer comes back online), 5-minute recall, one-click resend, desktop system tray background mode, and 11 interface languages.

## Features

- **Cross-subnet discovery & direct connect**: Scans adjacent `/24` subnets automatically alongside UDP multicast/broadcast (`224.0.0.168:53318`), plus custom CIDR/IP ranges and direct IP connect.
- **Double-NAT duplex & fallback streaming**: Shares a single encrypted WebSocket for two-way chat and file transfer when only one side can dial out, with HTTPS pull/push and WebSocket chunked streaming fallback.
- **Local TLS encryption**: Generates a self-signed ECDSA P-256 certificate on first launch and pins peer SHA-256 fingerprints over HTTPS/WSS.
- **Chat-style transfer experience**: Timestamps, clickable links, staged multi-file + text combined sending, drag-and-drop, `Ctrl+V` / right-click paste for text, screenshots, and files, 5-minute recall, and one-click resend on disconnect or failure.
- **Message groups & paginated history**: Per-peer isolated message groups (up to 24 characters) with a top switcher between **All** and **Groups** plus a quick-switch bar for existing groups. Messages are ungrouped by default; entering a group tags both sending and replies to that group, with local-only rename, full group deletion, and paginated message loading for large histories.
- **Offline send queue**: Compose text and files even while a peer is offline—items wait in queue (with single or batch cancel) and transmit automatically once the peer reconnects.
- **Peer management & receive policy**: Local-only peer renaming, right-click (desktop) / long-press (Android) menus, right-click copy/open/reveal for images and files, and two receive modes: **Whitelist only (default)** and **Accept all**.
- **Desktop system tray & native notifications**: Native system tray on Windows, macOS, and Linux with **Minimize to tray on close** enabled by default (configurable in Settings). Native notifications and progress across Android, Windows Toast + taskbar progress, macOS Notification Center + Dock progress, and Linux D-Bus.
- **Platform integration**: Android system share menu (`SEND` / `SEND_MULTIPLE`), `Download/ZYSend` saving, and APK install guidance; Windows right-click "Send to → ZYSend", firewall check with one-click allow, per-user installer (no admin prompt); compact `920×640` desktop window and `Esc` back navigation in settings.
- **11 languages & zero native plugins**: Follow System plus 11 interface languages (zh, zh-Hant, en, ja, ko, es, fr, de, pt, ru, ar) with localized random device names, built-in GitHub Releases update check, and pure Dart dependencies with no third-party native Flutter plugins.

## Downloads

ZYSend is **free for non-commercial use (source-available)** and **not listed on any app store**. [GitHub Releases](https://github.com/heiyehk/ZYSend/releases) is the only official source, using unified package ID `io.github.heiyehk.zysend` across all platforms.

| File | Platform | Notes |
| --- | --- | --- |
| `ZYSend-Setup-<ver>-windows-x64.exe` | Windows 10/11 (x64) | Per-user installer, no admin prompt |
| `ZYSend-<ver>-windows-x64-portable.zip` | Windows 10/11 (x64) | Unzip and run `zysend.exe` |
| `ZYSend-<ver>-macos.dmg` | macOS | Drag `ZYSend.app` to Applications |
| `ZYSend-<ver>-linux-x64.deb` | Debian / Ubuntu (x64) | `sudo dpkg -i <file>` |
| `ZYSend-<ver>-linux-x64.tar.gz` | Linux (x64) | Extract and run `./zysend` |
| `ZYSend-<ver>-android-arm64-v8a.apk` | Android (64-bit ARM) | Recommended for most phones |
| `ZYSend-<ver>-android-armeabi-v7a.apk` | Android (32-bit ARM) | Older 32-bit devices |
| `ZYSend-<ver>-android-x86_64.apk` | Android (x86_64) | Emulators and x86_64 tablets |

Unsigned macOS builds can be opened via right-click → Open or `xattr -cr /Applications/ZYSend.app`. Default port is TCP/UDP `53318`.

## Build

Requires Flutter stable (Dart `^3.13.5`) plus the target platform SDK/toolchain.

```bash
flutter pub get
flutter analyze --no-fatal-infos
flutter test

flutter build apk --release --split-per-abi
flutter build windows --release
flutter build macos --release
flutter build linux --release
```

Windows NSIS installer (requires NSIS 3.x):

```powershell
makensis /INPUTCHARSET UTF8 /DAPP_VERSION=0.0.10 installer\zysend.nsi
```

## License

Copyright (c) 2026 **heiyehk** (`heiyehk@foxmail.com`).

Licensed under the [ZYSend Non-Commercial Attribution and Notification License](LICENSE). Non-commercial use, copying, and modification are allowed as long as attribution to `heiyehk` and the link to [github.com/heiyehk/ZYSend](https://github.com/heiyehk/ZYSend) are kept, and you email `heiyehk@foxmail.com` before or when distributing copies or modified versions. Commercial use requires prior written permission.
