# LanAdmin iOS 15 使用与云端打包 `.ipa` 指南

本工程提供**两种**在 iOS 15（iPhone / iPad）上运行 LanAdmin 远程控制 Windows 电脑的方式：

---

## 方式一：内置全屏 Web App (PWA) — 无需 Mac、零签名、永不过期（立即可用）

1. 确保 Windows 电脑已启动最新 `D:\LanAdmin\Windows\LanAdmin.exe`（自动开启 `4897` 双栈端口）。
2. 在 iOS 15 的 **Safari** 浏览器中打开：
   - 局域网：`http://<电脑局域网IP>:4897`（例如 `http://192.168.2.109:4897`）
   - 外网 4G/5G：`http://[<电脑公网IPv6>]:4897`
3. 点 Safari 底部 **分享按钮 ⬆️ → 添加到主屏幕**。
4. 从桌面小火箭图标打开即可全屏运行（支持双屏切换、Windows 原生触控滑动/拖动、悬浮条一键开关电脑触摸键盘、文件互传）。

---

## 方式二：原生 Swift iOS 15 安装包（`LanAdmin-iOS15.ipa`）— 免费 GitHub 云端编译

`LanAdmin.iOS/` 为纯原生 SwiftUI + Network + CryptoKit + Compression 工程（**零第三方依赖**，原生支持 `iOS 15.0+`、AES-256-GCM 加密、IPv4/IPv6、64×64 4:4:4 增量无损渲染、Windows 原生触控）。

### 3 步获取 `.ipa` 安装包（无需 Mac）
1. 在 GitHub 上新建一个免费仓库（公开或私有均可）。
2. 把压缩包内的 **`LanAdmin.iOS/`** 和 **`.github/workflows/build-ios.yml`** 一起上传/推送到该仓库根目录。
3. 打开 GitHub 仓库顶部的 **Actions → Build LanAdmin iOS 15 IPA → Run workflow**，等待约 2 分钟编译完成后，在页面底部的 **Artifacts** 下载 **`LanAdmin-iOS15-IPA`** 解压即得 `LanAdmin-iOS15.ipa`。

### 安装到 iOS 15 设备
- **巨魔商店（TrollStore，iOS 15.0–15.6.1 强烈推荐）**：直接用巨魔商店打开 `LanAdmin-iOS15.ipa` 安装，**永久有效不掉签**。
- **未装巨魔商店**：电脑下载免费工具 **Sideloadly** 或 **爱思助手（IPA 签名）**，用普通 Apple ID 签名并安装到手机。
