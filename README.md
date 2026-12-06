# 手标 ThumbPad（macOS 配套端）

将 iPhone 变成一块 120Hz 原生无线 Mac 触控板与快捷键控制台。本仓库为 **手标（ThumbPad）macOS 菜单栏配套端** 源码与构建脚本，零第三方依赖、零云端服务器，所有输入事件仅在局域网内点对点直连传输。

- 官网与在线互动体验：[https://shoubiao.xiaoyuboi.com](https://shoubiao.xiaoyuboi.com)
- 安装与排查指南：[https://shoubiao.xiaoyuboi.com/support/](https://shoubiao.xiaoyuboi.com/support/)
- 隐私政策：[https://shoubiao.xiaoyuboi.com/privacy/](https://shoubiao.xiaoyuboi.com/privacy/)

---

## 核心特性

- **极简菜单栏常驻**：原生 Swift / SwiftUI / AppKit 构建，无 Dock 占位，不依赖外部运行库。
- **局域网零云端直连**：基于 Bonjour（`_thumbpad._tcp`）自动发现 + 局域网 WebSocket 直连，支持 4 位配对码确认或二维码配对。
- **原生事件注入**：通过 macOS CoreGraphics（`CGEvent`）低延迟注入光标移动、左右键点击、自然滚动、拖拽、媒体/音量控制与自定义组合快捷键，并向手机端实时回传辅助功能权限状态。
- **屏幕微反馈与安全保护**：触发快捷键时显示克制 HUD / 找光标光环；Mac 息屏、锁屏或断线时自动释放按下状态，避免卡死鼠标。
- **内置 Safari 应急触控板**：除原生 iOS App 外，手机扫码后也可直接在 Safari 中作为应急无线触控板使用（120Hz 原生触控与控制台 Pro 功能在 iPhone 原生 App 内提供）。

---

## 安装使用（推荐直接下载 Release）

要求 **macOS 14.0（Sonoma）或更高版本**（支持 Apple Silicon 与 Intel）。

1. 前往本仓库右侧 **[Releases](https://github.com/xiaoyuboi/thumbpad-mac/releases/latest)** 下载 `ThumbPad-macOS.zip` 并解压。
2. 将 `ThumbPad.app`（显示名「手标」）拖入「应用程序」文件夹并打开。
   - 若首次打开提示「无法验证开发者」，请前往 **系统设置 → 隐私与安全性** 底部点击「仍要打开」，或在终端执行：
     ```bash
     xattr -cr /Applications/ThumbPad.app
     ```
3. 点击右上角菜单栏中的「手标」图标，按提示在 **系统设置 → 隐私与安全性 → 辅助功能** 中勾选「手标」。
4. 确保 iPhone 与 Mac 连在同一个 Wi-Fi，打开 iOS 端「手标」配对即可使用。

---

## 从源码构建

需要 macOS 14+ 与 Xcode 15+（Swift 5.10 / 6）。

```bash
# 运行核心协议与状态机单元测试
swift test

# 编译打包为 dist/ThumbPad.app（默认使用本机可用签名，便于保留辅助功能权限）
./scripts/build-app.sh

# 编译通用二进制（Apple Silicon + Intel）并直接安装到 /Applications/ThumbPad.app
./scripts/build-app.sh --universal --install
```

如需指定签名证书或使用临时签名（ad-hoc）：

```bash
THUMBPAD_SIGN_IDENTITY="-" ./scripts/build-app.sh --universal
```

---

## 目录结构

```text
├── Package.swift                 # SwiftPM 工程定义（零外部依赖）
├── Sources/
│   ├── ThumbPadCore/             # 纯核心逻辑：协议编解码、WebSocket、安全校验、会话状态机
│   └── ThumbPadApp/              # macOS 菜单栏 UI、Bonjour/HTTP 服务、CGEvent 注入、HUD 与内置网页端
├── Tests/
│   └── ThumbPadCoreTests/        # 核心层单元测试
├── assets/AppIcon-1024.png       # 单源应用图标
└── scripts/build-app.sh          # 一键构建 .app 包与 .icns 图标脚本
```
