# VideoDownloaderIOS（纯 iOS 本地视频下载器）

无需后端服务器，完全在 iPhone 本地运行的 SwiftUI 视频下载工具：
- **支持平台**：抖音（无水印）、YouTube（自动合并高清音视频）、X / Twitter、通用直链 / HLS (`.m3u8`)
- **智能文本提取**：可直接粘贴 URL，或直接粘贴整段抖音分享口令 / X / YouTube 分享文案（支持多行批量粘贴）
- **原生无损合并**：使用 Apple 原生 `AVMutableComposition` 无损合并 YouTube 分离音视频，零第三方二进制依赖
- **直存系统相册**：支持下载完成后自动写入 iPhone「照片」App（`PHPhotoLibrary`），并支持 App 内 `AVPlayer` 预览
- **内置浏览器登录**：遇到风控、验证码或需登录视频时，点击右上角「账号登录」即可在内置 `WKWebView` 登录并共享 Cookie

## 在自己 iPhone 上运行

1. 用 Xcode 打开 `VideoDownloaderIOS.xcodeproj`。
2. 选中左侧根目录 `VideoDownloaderIOS` → Target `VideoDownloaderIOS` → **Signing & Capabilities**：
   - 勾选 **Automatically manage signing**
   - 在 **Team** 中选择你的 Apple ID（免费个人账号即可，每 7 天续签一次；付费开发者账号 1 年有效）
   - 将 **Bundle Identifier** 改成唯一值（如 `com.yourname.videodownloader`）
3. 数据线连接 iPhone，顶部设备选你的 iPhone，按 `Cmd + R` 运行。
4. 首次安装如果提示“未受信任的开发者”，在 iPhone 打开 **设置 → 通用 → VPN 与设备管理** 信任即可。
