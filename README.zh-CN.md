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

ZYSend 是一款轻量级局域网传输工具，覆盖 Windows、macOS、Linux 与 Android，安装包小巧、内存占用低，无需登录或经过云端，局域网内全程 TLS 加密直连。你可以像聊天一样在对话界面直接收发文字、截图与文件，支持跨网段自动发现与直连、消息组分类收发、对方离线时等待上线自动发送、5 分钟内撤回、断连一键重发、PC 托盘后台常驻以及 11 种界面语言。

## 功能

- **跨网段发现与直连**：除 UDP 组播/广播（`224.0.0.168:53318`）外，自动扫描相邻 `/24` 网段，支持自定义 CIDR、IP 段与直连 IP。
- **双层路由与传输兜底**：仅单向可达时复用同一条加密 WebSocket 双向收发消息与文件；HTTP 副连接被代理或防火墙拦截时自动回落至 WebSocket 分块传输。
- **端到端本地加密**：首次启动在本地生成自签名 ECDSA P-256 证书，通信全程走 HTTPS/WSS，并按 SHA-256 指纹校验设备。
- **聊天式传输体验**：消息带发送时间、链接一键打开、多文件暂存与文字组合发送、拖放、`Ctrl+V` / 输入框右键粘贴文字截图文件、空内容禁用发送、5 分钟内撤回，以及断连或失败后一键重发。
- **消息组与分页加载**：按设备会话独立创建消息组（组名限 24 字），顶部支持「所有消息 / 消息组」切换与历史分组快捷跳转；默认发送不带组，点进消息组后双方消息和文件自动归入该组，支持本地重命名（仅自己可见）与删除整组及组内消息；长会话按页加载，消息多时依然流畅。
- **离线等待发送队列**：对方暂时离线时仍可先发文字和文件，内容自动进入等待队列（支持单条或全部取消），对方重新上线后自动发出。
- **设备管理与安全策略**：支持本地设备备注名（仅自己可见）、桌面右键 / 手机长按快捷菜单、图片与文件右键复制/打开/定位目录；提供**仅白名单（默认）**与**全部接收**两种接收模式。
- **PC 系统托盘与原生通知**：Windows、macOS、Linux 均提供原生系统托盘，默认开启「关闭窗口时缩小到托盘」保持后台连接（可在设置中关闭）；支持 Android 通知栏进度与操作按钮、Windows Toast 通知与任务栏进度条、macOS 通知中心与 Dock 进度条、Linux D-Bus 通知。
- **各平台原生适配**：Android 支持系统分享面板（`SEND` / `SEND_MULTIPLE`）、保存到 `Download/ZYSend`、APK 安装权限引导；Windows 支持右键「发送到 → ZYSend」、防火墙状态检测与一键放行、无管理员弹窗的用户级安装包；桌面默认紧凑窗口 `920×640`，设置页支持 `Esc` 逐级返回。
- **多语言与纯 Dart 架构**：支持 11 种界面语言（跟随系统、简中、繁中、英、日、韩、西、法、德、葡、俄、阿拉伯语）及对应随机昵称；内置 GitHub Releases 更新检查；仅依赖纯 Dart 包，无第三方原生 Flutter 插件。

## 下载

ZYSend **非商用免费且开放源码，暂未上架任何应用市场**，[GitHub Releases](https://github.com/heiyehk/ZYSend/releases) 是唯一官方下载渠道，全平台统一包名为 `io.github.heiyehk.zysend`。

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
makensis /INPUTCHARSET UTF8 /DAPP_VERSION=0.0.10 installer\zysend.nsi
```

## 许可协议

Copyright (c) 2026 **heiyehk**（`heiyehk@foxmail.com`）。

采用 [ZYSend Non-Commercial Attribution and Notification License](LICENSE)：允许非商用复制、修改和分发，前提是保留 `heiyehk` 署名和原仓库地址 [github.com/heiyehk/ZYSend](https://github.com/heiyehk/ZYSend)，并在分发或发布修改版前/时发邮件告知 `heiyehk@foxmail.com`。商用需先获得书面授权。
