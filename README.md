# BiliDown · iOS 版 B 站下载器

原生 SwiftUI 应用。下载 B 站视频 → 自动合并音视频 → 存入相册。
**全程 passthrough 合并，不重编码、不裁剪，作者水印原样保留**；UP 主名字写入文件名和媒体元数据。

---

## 一、环境

| 项目 | 要求 |
|---|---|
| 虚拟机 | macOS 15.6+（你的黑苹果满足） |
| Xcode | **26.3 或更早**（26.4.1 起要求 macOS 26，装不上） |
| 部署目标 | iOS 16.0 |
| 手机 | iPhone 16e · **iOS 27.2**（已从设备备份确认） |

### 为什么不用 Xcode 27

Apple 官方系统要求：

| Xcode 版本 | 要求 macOS |
|---|---|
| 26.0 – 26.3 | Sequoia 15.6+ |
| 26.4.1 – 26.6 | Tahoe 26.2+ |
| 27.x | Tahoe 26.6+ |

手机是 iOS 27.2，而 Xcode 26.3 的设备支持只到 iOS 26.2 —— 所以 **Xcode 不能直接把 App 装进手机**。

但那条限制只管「安装和调试」，**不影响编译**。所以把两件事拆开：

> Xcode 26.3 只负责编译出未签名包 → Windows 上用 Sideloadly 签名安装

Tahoe 只支持三款 Intel 机型（2019 Mac Pro、2020 iMac、2019 16" MBP），
VMware 虚拟硬件对不上，黑苹果升级 macOS 26 这条路不用考虑。

---

## 二、编译出 IPA

1. 虚拟机里装 **Xcode 26.3**（`developer.apple.com/download/all` 用付费账号取旧版本）
2. 把 `BiliDown` 文件夹放到桌面
3. 终端执行：

```bash
cd ~/Desktop/BiliDown
chmod +x build_ipa.sh
./build_ipa.sh
```

脚本会关闭签名、编译、把 `.app` 打成 `BiliDown.ipa`，最后打印路径。

---

## 三、装到手机

1. 把 `BiliDown.ipa` 拷回 Windows
2. 装 **Sideloadly**（sideloadly.io），USB 连上 iPhone
3. IPA 拖进 Sideloadly，Apple ID 填**付费开发者账号**，点 Start
4. 手机上 **设置 → 通用 → VPN与设备管理** 信任证书

付费账号签的包 **1 年有效**，不用 7 天一签。

---

## 四、功能

- 支持完整链接、`b23.tv` 短链、裸 `BV` 号
- 自动解析标题、UP 主、封面、时长、播放量
- 多 P 视频可切换分 P
- 画质切换（未登录最高 1080P）
- 下载进度实时显示
- 一键存入相册，或走系统分享
- 文件名格式：`UP主 - 标题.mp4`
- 内嵌元数据：`title` / `artist` / `author` 全部写入 UP 主信息

---

## 五、水印为什么不会掉

B 站视频的作者水印是**烧录在画面像素里**的，只要不动画面就永远在。
本应用的做法：

1. 用 `fnval=4048` 拉 DASH 流，拿到**原始**视频轨和音频轨
2. `AVMutableComposition` 把两条轨拼进一个时间线
3. `AVAssetExportPresetPassthrough` 导出 —— 这个预设的含义是
   **只重新封装容器，不碰编码数据**
4. 不做裁剪、不缩放、不加水印、不压缩

所以出来的 MP4 画面与 B 站服务器上的原始码流一致。

---

## 六、接口说明（已在 Windows 侧实测验证）

| 接口 | 用途 | 是否需签名 |
|---|---|---|
| `/x/web-interface/view?bvid=` | 标题 / 作者 / 封面 / cid / 分P | 否 |
| `/x/player/playurl` | DASH 音视频流地址 | 否 |

关键参数 `try_look=1`：让**未登录**状态也能拿到 1080P
（实测同一视频，不加该参数最高 852px，加了之后到 1920px）。

请求必须带 `Referer: https://www.bilibili.com`，否则 403。

---

## 七、已知限制

- **番剧 / 课程** 走的是 `pgc` 那套接口，当前版本未实现，只支持普通投稿视频
- **4K / 1080P 高码率** 需要登录 Cookie，当前版本未做登录，最高 1080P
- 合并依赖 AVFoundation 解析 B 站的 `.m4s`。绝大多数视频没问题，
  若某个视频提示「读不到视频轨」，把视频 BV 号和报错发我，我加 ffmpeg-kit 兜底

---

## 八、文件结构

```
BiliDown/
├── BiliDown.xcodeproj/
├── BiliDown/
│   ├── BiliDownApp.swift     入口
│   ├── BiliAPI.swift         接口 / 模型 / 选流
│   ├── Downloader.swift      下载 / 合并 / 存相册
│   ├── ContentView.swift     界面
│   └── Assets.xcassets/      图标（1024 粉色下载图标）
└── README.md
```
