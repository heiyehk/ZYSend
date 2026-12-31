<div align="center">
  <img src="assets/images/zysend_logo.png" width="88" height="88" alt="ZYSend" />
  <h1>ZYSend</h1>
  <p>跨网段加密局域网文件与对话传输工具<br/>Cross-subnet encrypted LAN file and chat transfer tool.</p>
  <p><a href="README.md">English</a> | <a href="README.zh-CN.md">简体中文</a></p>
  <p>
    <img src="https://img.shields.io/badge/Flutter-3.x-02569B?logo=flutter&logoColor=white" alt="Flutter" />
    <img src="https://img.shields.io/badge/Platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android-2563EB" alt="Platforms" />
    <img src="https://img.shields.io/badge/TLS-ECDSA%20P--256-16A34A" alt="TLS" />
    <img src="https://img.shields.io/badge/License-Non--Commercial-orange" alt="License" />
  </p>
</div>

<p align="center">
  <img src="docs/screenshots/desktop-zh.png" width="68%" alt="ZYSend 桌面端（浅色）" />
  &nbsp;
  <img src="docs/screenshots/mobile-zh.png" width="23.5%" alt="ZYSend 移动端（深色）" />
</p>

ZYSend 是一款轻量级局域网传输工具，覆盖 Windows、macOS、Linux 与 Android，安装包小巧、内存占用低，无需登录或经过云端，局域网内全程 TLS 加密直连。你可以像聊天一样在对话界面直接收发文字、截图与文件，支持跨网段自动发现与直连、对方离线时加入等待发送队列（上线后自动发出）、5 分钟内撤回、断连一键重发以及 11 种界面语言。

## 功能

- UDP 组播/广播（`224.0.0.168:53318`）之外，会自动扫描相邻 `/24` 网段，也支持自定义 CIDR、IP 段和直连 IP。
- 双层路由只有单向能连通时，复用同一条加密 WebSocket 双向发消息和文件；HTTP 副连接被代理或防火墙拦住时自动走 WebSocket 分块传输。
- 首次启动在本地生成自签名 ECDSA P-256 证书，通信走 HTTPS/WSS，按 SHA-256 指纹校验设备。
- 对话式消息，显示发送时间，支持链接点击、多文件暂存与文字组合发送、拖放、`Ctrl+V` 和输入框右键粘贴、5 分钟内撤回，以及断连/失败后一键重发。
- 设备本地备注名（仅自己可见），对话列表桌面右键 / 手机长按呼出更多菜单，图片和文件支持右键复制、打开和定位目录。
- 两种接收方式：**仅白名单（默认）**（白名单设备自动接收，其他设备确认后接收）与 **全部接收**。
- 原生系统通知与进度适配：Android 通知栏进度条与接收/信任/拒绝按钮，Windows 原生 Toast 通知按钮与任务栏进度条，macOS 通知中心与 Dock 进度条，Linux D-Bus 通知。
- Android 支持系统分享面板（`SEND` / `SEND_MULTIPLE`）、保存到 `Download/ZYSend`、APK 安装权限引导。
- Windows 支持右键「发送到 → ZYSend」、防火墙状态检测与一键放行，用户级安装包无需管理员权限；桌面默认紧凑窗口 `920×640`，设置二级/三级页支持 `Esc` 返回上一页。
- 支持 11 种语言（跟随系统、简中、繁中、英、日、韩、西、法、德、葡、俄、阿拉伯语），随机昵称随语言切换。
- 设置底部可直接检查 GitHub Releases 更新。只依赖纯 Dart 包，没有第三方原生 Flutter 插件。

## 下载

ZYSend **完全免费且开源，暂未上架任何应用市场**，[GitHub Releases](https://github.com/heiyehk/ZYSend/releases) 是唯一官方下载渠道。

全平台统一包名为 `io.github.heiyehk.zysend`。Android 用户如从 `0.0.5` 及更早版本升级，请先卸载旧的 `com.zy.zysend` 安装包。

| 文件 | 平台 | 说明 |
| --- | --- | --- |
| `ZYSend-Setup-<ver>-windows-x64.exe` | Windows 10/11 (x64) | 用户级安装，无管理员弹窗 |
| `ZYSend-<ver>-windows-x64-portable.zip` | Windows 10/11 (x64) | 解压运行 `zysend.exe` |
| `ZYSend-<ver>-macos.dmg` | macOS | 拖入 Applications 使用 |
| `ZYSend-<ver>-linux-x64.deb` | Debian / Ubuntu (x64) | `sudo dpkg -i <文件>` |
| `ZYSend-<ver>-linux-x64.tar.gz` | Linux (x64) | 解压运行 `./zysend` |
| `ZYSend-<ver>-android-arm64-v8a.apk` | Android (64 位 ARM) | 主流手机推荐 |
| `ZYSend-<ver>-android-armeabi-v7a.apk` | Android (32 位 ARM) | 旧款 32 位设备 |
| `ZYSend-<ver>-android-x86_64.apk` | Android (x86_64) | 模拟器或 x86_64 平板 |

macOS 未签名包可用右键「打开」或执行 `xattr -cr /Applications/ZYSend.app`。默认端口为 TCP/UDP `53318`。

## 本地构建

需要 Flutter stable（Dart `^3.13.5`）及对应平台的构建工具。

```bash
flutter pub get
flutter analyze --no-fatal-infos
flutter test

flutter build apk --release --split-per-abi
flutter build windows --release
flutter build macos --release
flutter build linux --release
```

Windows NSIS 安装包（需要 NSIS 3.x）：

```powershell
makensis /INPUTCHARSET UTF8 /DAPP_VERSION=0.0.7 installer\zysend.nsi
```

## 许可协议

Copyright (c) 2026 **heiyehk**（`heiyehk@foxmail.com`）。

采用 [ZYSend Non-Commercial Attribution and Notification License](LICENSE)：允许非商用复制、修改和分发，前提是保留 `heiyehk` 署名和原仓库地址 [github.com/heiyehk/ZYSend](https://github.com/heiyehk/ZYSend)，并在分发或发布修改版前/时发邮件告知 `heiyehk@foxmail.com`。商用需先获得书面授权。
