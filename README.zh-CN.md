<div align="center">
  <img src="assets/images/zysend_logo.png" width="96" height="96" alt="ZYSend logo" />
  <h1>ZYSend</h1>
  <p>跨网段加密局域网文件与对话传输工具</p>
  <p>Cross-subnet encrypted LAN file and chat transfer tool.</p>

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

## 为什么做 ZYSend

ZYSend 受 LocalSend 启发，重点解决两个日常痛点：

1. **跨网段与双层路由可达性** — 设备分别位于 `192.168.0.x` 与 `192.168.1.x`（组播不通、TCP 可通）时，自动扫描相邻网段，支持手动 IP / CIDR / 范围规则，并复用单条加密 WebSocket 实现双向收发消息与文件。
2. **对话式文本传输** — 文本以聊天气泡呈现，支持一键复制、`Ctrl+V` / 右键粘贴发送、可点击链接、发送状态、失败重试与本地历史记录，不必再下载 `.txt` 文件。

## 主要功能

- **跨网段发现**：UDP 组播/广播（`224.0.0.168:53318`）+ 并发 HTTPS 探测扫描相邻 `/24` 网段、自定义 CIDR/IP 范围（`192.168.1`、`192.168.1.0/24`、`192.168.1.10-50`、`IP:端口`）与直连 IP。
- **双层路由双向文件传输**：接收方主动连出时走拉取（`GET`），发送方主动连出时自动走推送（`POST`），代理/防火墙拦住副连接时自动回落为加密 WebSocket 分块流传输。
- **默认 TLS 加密**：首次启动在纯 Dart 中生成自签名 ECDSA P-256 X.509v3 证书，所有探测、对话与文件流都走 `HTTPS` / `WSS`，支持 SHA-256 TOFU 指纹固定与变更拦截。
- **对话与文件体验**：
  - 本地备注重命名（仅本机可见，不会同步给对方），支持一键恢复原名。
  - 对话列表支持桌面右键 / 移动端长按呼出更多菜单，与聊天右上角菜单保持一致。
  - 支持右键 / 长按复制图片（Windows `CF_DIB` + `PNG`、macOS `NSPasteboard`、Android `ClipData` URI、Linux `wl-copy` / `xclip`）、复制文件、复制文件名/路径、按文件格式区分图标、图片大图预览工具栏与右侧「打开 / 目录」快捷按钮。
  - 三档接收策略：关闭（未配对设备弹窗确认）、白名单、默认接收。
- **11 种语言国际化与本地化诗意随机昵称**：跟随系统 + 简体中文、繁體中文、English、日本語、한국어、Español、Français、Deutsch、Português、Русский、العربية（RTL）。
- **系统集成**：
  - **Windows**：窗口拖放发送、右键「发送到 → ZYSend」（单实例转发）、非管理员防火墙检测与一键提权放行、普通用户级 NSIS 安装包（`asInvoker`，无管理员盾牌）。
  - **macOS**：原生 `NSOpenPanel` 选择文件/目录、`NSPasteboard` 复制图片/文件、DMG 打包。
  - **Linux**：GTK 3 桌面端、`zenity` / `kdialog` 选择器、`.deb` 与 `.tar.gz` 打包。
  - **Android**：系统分享面板（`SEND` / `SEND_MULTIPLE` 覆盖图片、视频、音频、文本与文件）、流式 SAF 文件选择、`MediaStore` 存至 `Download/ZYSend`、APK 安装权限引导与自动继续安装、沉浸式状态栏、组播锁。
- **版本更新检查**：在设置页底部一键检查 GitHub 最新版本。
- **零第三方 Flutter 插件**：仅使用纯 Dart 包（`crypto`、`path`、`pointycastle`、`uuid`），Windows 无需开启开发者模式即可编译。

## 下载

推送 `v*` 标签后，[GitHub Releases](https://github.com/heiyehk/ZYSend/releases) 会自动按平台与 CPU 架构输出独立安装包及 `SHA256SUMS.txt`：

| 安装包 | 适用平台 | 说明 |
| --- | --- | --- |
| `ZYSend-Setup-<ver>-windows-x64.exe` | Windows 10/11 (x64) | 用户级 NSIS 安装包（`%LOCALAPPDATA%\Programs\ZYSend`），无需管理员权限 |
| `ZYSend-<ver>-windows-x64-portable.zip` | Windows 10/11 (x64) | 解压运行 `zysend.exe` |
| `ZYSend-<ver>-macos.dmg` | macOS (Apple Silicon / Intel) | 拖入 Applications 使用 |
| `ZYSend-<ver>-linux-x64.deb` | Debian / Ubuntu (x64) | `sudo dpkg -i` 安装 |
| `ZYSend-<ver>-linux-x64.tar.gz` | Linux (x64) | 解压运行 `./zysend` |
| `ZYSend-<ver>-android-arm64-v8a.apk` | 主流 64 位 Android 手机 | 大多数手机推荐（约 8.5 MB） |
| `ZYSend-<ver>-android-armeabi-v7a.apk` | 旧款 32 位 ARM Android | 兼容老设备 |
| `ZYSend-<ver>-android-x86_64.apk` | 模拟器 / x86_64 平板 | 适用于模拟器与 x86_64 设备 |

## 本地开发与构建

环境要求：Flutter stable（Dart `^3.13.5`）、JDK 17 + Android SDK、Visual Studio C++（Windows）、Xcode（macOS）、GTK 3 + CMake + Ninja（Linux）。

```bash
flutter pub get
flutter analyze
flutter test

# Android 分架构 APK
flutter build apk --release --split-per-abi

# Windows
flutter build windows --release

# macOS
flutter build macos --release

# Linux
flutter build linux --release
```

本地生成 Windows NSIS 安装包（需要 NSIS 3.x）：

```powershell
makensis /INPUTCHARSET UTF8 /DAPP_VERSION=0.0.1 installer\zysend.nsi
```

## 自动发版（GitHub Actions）

- `.github/workflows/ci.yml`：推送与 PR 时自动执行 `flutter analyze` 和 `flutter test`。
- `.github/workflows/release.yml`：推送 `v*` 标签（或手动触发 `workflow_dispatch`）时自动打包 Android 分架构 APK、Windows 安装包与便携 ZIP、Linux `.deb` 与 `.tar.gz`、macOS `.dmg`，连同 `SHA256SUMS.txt` 发布到 GitHub Releases。

```bash
git tag v0.0.1
git push origin v0.0.1
```

## 开源许可

Copyright (c) 2026 **heiyehk**（`heiyehk@foxmail.com`）。

本项目采用自定义非商用署名通知协议 **[ZYSend Non-Commercial Attribution and Notification License](LICENSE)**：
- 允许**非商业**用途的使用、复制、修改与再分发。
- 未经作者书面授权，**禁止任何商业用途**。
- **必须**保留作者署名 `heiyehk` 与原仓库地址 [https://github.com/heiyehk/ZYSend](https://github.com/heiyehk/ZYSend)。
- 分发副本或发布修改版本前/时，**必须发送邮件告知作者**：`heiyehk@foxmail.com`。
