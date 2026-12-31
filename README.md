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

ZYSend is a lightweight LAN file and message transfer tool for Windows, macOS, Linux, and Android. With a small footprint and low memory usage, it connects devices directly over TLS-encrypted LAN links without accounts or cloud servers. Send text, screenshots, and files in a familiar chat-style timeline—complete with cross-subnet discovery and direct connection, offline queueing (automatically sends once the peer is back online), 5-minute message recall, one-click resend, and 11 interface languages.

## Features

- Scans adjacent `/24` subnets automatically alongside UDP multicast/broadcast (`224.0.0.168:53318`), plus custom CIDR/IP ranges and direct IP connect.
- Works over a single encrypted WebSocket when only one side can dial out (double NAT), with HTTPS pull/push and WebSocket chunked streaming fallback.
- Generates a self-signed ECDSA P-256 certificate on first launch and pins peer SHA-256 fingerprints over HTTPS/WSS.
- Chat timeline with timestamps, clickable links, staged multi-file + text combined sending, `Ctrl+V` / right-click paste for text, screenshots, and files, drag-and-drop, 5-minute recall, and one-click resend on disconnect or failure.
- Local-only peer renaming, right-click (desktop) / long-press (Android) menus on the conversation list, and right-click copy for images and files.
- Two receive modes: **Whitelist only (default)**, which auto-accepts whitelisted devices and prompts for others, and **Accept all**.
- Native notifications and progress: Android notification progress bar with Accept / Trust / Decline actions, Windows Toast notifications with buttons and taskbar progress, macOS Notification Center with Dock progress, and Linux D-Bus notifications.
- Android system share menu (`SEND` / `SEND_MULTIPLE`), `Download/ZYSend` saving, and APK install-permission guidance.
- Windows right-click "Send to → ZYSend", firewall status check with one-click allow, per-user installer (no admin prompt), compact `920×640` default window, and `Esc` back navigation in settings pages.
- 11 languages (Follow System, zh, zh-Hant, en, ja, ko, es, fr, de, pt, ru, ar) with matching random device names.
- Built-in update check against GitHub Releases. Pure Dart dependencies only, no third-party native Flutter plugins.

## Downloads

ZYSend is **completely free and open-source** and **not listed on any app store**. [GitHub Releases](https://github.com/heiyehk/ZYSend/releases) is the only official source.

The official package ID across platforms is `io.github.heiyehk.zysend`. Android users upgrading from `0.0.5` or earlier should uninstall the older `com.zy.zysend` build first.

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
makensis /INPUTCHARSET UTF8 /DAPP_VERSION=0.0.7 installer\zysend.nsi
```

## License

Copyright (c) 2026 **heiyehk** (`heiyehk@foxmail.com`).

Licensed under the [ZYSend Non-Commercial Attribution and Notification License](LICENSE). Non-commercial use, copying, and modification are allowed as long as attribution to `heiyehk` and the link to [github.com/heiyehk/ZYSend](https://github.com/heiyehk/ZYSend) are kept, and you email `heiyehk@foxmail.com` before or when distributing copies or modified versions. Commercial use requires prior written permission.
