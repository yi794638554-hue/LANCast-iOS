# 局域网投屏 · iOS 接收端（LANCast）

把原来那个 Android 的 `局域网投屏.apk`（`com.dsh.cast`）按同一套协议重写成了 iOS 版，
用来在 iPhone / iPad 上接收投屏画面。

- 语言：Swift 5 + SwiftUI
- 网络：`Network.framework`（UDP 5001 发现 + TCP 5000 视频）
- 解码：`AVSampleBufferDisplayLayer`（底层走 VideoToolbox 硬解 H.264）
- 最低系统：iOS 16.0

## 一、打 IPA

IPA 不是压缩包，而是「Xcode 编译出来的 arm64 可执行文件 + Info.plist + 签名」的 Payload。
所以**手机上（Android / Linux）打不出 IPA**：这里没有 Swift 编译器，也没有 iPhoneOS SDK。
必须在 macOS 上编译。

下面三条路，按有没有 Mac 选一条：

### A. 有 Mac（最直接）

```bash
cd LANCast-iOS
./tools/build_ipa.sh              # 自动签名导出，装自己手机
./tools/build_ipa.sh --unsigned   # 未签名 ipa，交给重签工具
```

脚本会自动找本机第一张开发证书，也可以 `TEAM_ID=XXXXXXXXXX ./tools/build_ipa.sh` 指定团队。
Xcode 里还没登录 Apple ID 的话，先打开 Xcode → Settings → Accounts 登录一次。

### B. 没有 Mac：GitHub Actions 自动编译（推荐）

`.github/workflows/build-ipa.yml` 已经配好，用 GitHub 的 macOS runner 免费编译：

1. GitHub 新建一个空仓库（Public 即可，公开仓库不花 Actions 额度）
2. 把 **`LANCast-iOS` 文件夹里的内容**上传进仓库根目录（`.github`、`LANCast`、`tools` 三个文件夹 + 工程文件），推到 `main`
3. 仓库 → **Actions** → `Build unsigned IPA` → `Run workflow`，等 1~2 分钟
4. 仓库 → **Releases** 里直接下载 `LANCast-*.ipa`（手机浏览器也能下载，不用登录）
   或者 Actions 这次运行的 Artifacts 里下载 `LANCast-unsigned-ipa.zip`
5. 未签名包不能直接装：用 **Sideloadly / AltStore / 爱思助手** 用自己的 Apple ID 重签后安装；
   装了 **TrollStore** 的设备可以直接装

### C. 有付费/免费开发者账号

把证书和描述文件配到工程里，`build_ipa.sh` 会走 `archive + exportArchive`，产出可直接装的 ipa。
给别人装要注意：`development` 包只能装到描述文件里的设备；要给别人装得用 `ad-hoc` 并把对方 UDID 加进去。

> 免费 Apple ID 签的 App **7 天过期**，到期重签一次即可；付费账号一年。

## 一·五、这次改动（相对原始压缩包）

原工程直接丢给 Xcode 会被这几处卡住，已修：

- `H264Player.swift`：`CMBlockBufferReplaceDataBytes` 的参数名写错（不存在 `flags:` 重载），
  改成 `(with:blockBuffer:offsetIntoDestination:dataLength:)`，并补了 `CMBlockBufferAssureBlockMemory`
- `ContentView.swift`：`#Preview` 需要 iOS 17 SDK，部署目标是 16 会报可用性错误，换成 `PreviewProvider`
- `CastServer.swift`：`String(format:)` 里用 `%d` 传 `Int`，在 64 位上参数错位，改成字符串插值
- `project.pbxproj`：`Foundation.framework` 写死了 `iPhoneOS26.0.sdk` 路径，换台 Xcode 就找不到文件，
  已移除（Swift 会自动链接 Foundation / UIKit / SwiftUI）

## 二、装到 iPhone

1. 数据线连电脑，手机弹「信任此电脑」→ 信任，输入锁屏密码
2. Xcode 顶部设备选你的 iPhone → ⌘R
3. 首次运行：设置 → 通用 → VPN 与设备管理 → 点开发者描述文件 → 信任
4. App 第一次点「开始接收」时会要**本地网络**权限，必须允许

> 免费 Apple ID 签的 App **7 天过期**，到期重新 Run 一次即可；付费开发者账号一年。

## 三、给别人装要注意

- `development` 方式的 IPA **只能装到描述文件里的设备**，直接发给别人会提示「无法安装」
- 想给指定人装：把对方设备 UDID 加进开发者后台，再用 `method=ad-hoc` 重新导出
- 想公开分发：走 TestFlight / App Store，或让对方用 Sideloadly 用自己的 Apple ID 重签

## 四、用法

1. iPhone 打开 App →「开始接收」，界面会显示本机 IP、监听 `TCP 5000 / UDP 5001`
2. 发送端和 iPhone 在**同一个 Wi-Fi** 下（很多路由器开了「AP 隔离」会连不上）
3. 发送端发起投屏，App 日志里能看到「设备接入」和帧率

## 五、协议（和 Android 版完全一致）

| 阶段 | 端口 | 内容 |
| --- | --- | --- |
| 发现 | UDP 5001 | 发 `DSHC/1 ...` → 回 `DSHC/1 5000` |
| 握手 | TCP 5000 | 客户端先发一行 `DSHC/1 ...\n` → 服务端回 `OK 1\n` |
| 数据 | TCP 5000 | `[UInt32 大端长度][UInt8 类型][长度-1 字节负载]` |

类型：

- `0` 配置：`w=720;h=1280;fps=30`
- `1` 编码参数：`[UInt16 spsLen][sps][UInt16 ppsLen][pps]`
- `2` 视频帧：`[UInt8 flags，bit0=关键帧][Annex-B H.264]`

## 六、目录

```
LANCast/
  LANCastApp.swift    入口
  ContentView.swift   界面：状态、画面、按钮
  CastServer.swift    UDP 发现 + TCP 接收 + 帧解析
  H264Player.swift    Annex-B → CMSampleBuffer，喂给显示层解码
  VideoView.swift     承载 AVSampleBufferDisplayLayer 的视图
  Info.plist          本地网络权限、启动屏、方向
tools/
  build_ipa.sh        一键打包 IPA
  make_project.rb     重新生成 .xcodeproj（改了文件列表时用）
```

## 七、已知限制

- iOS 不允许长时间后台跑网络，**锁屏或切到后台会断开**，需要保持 App 在前台
- 端口被占用会启动失败，日志里会写「监听失败」
- 第一次连接可能会被本地网络权限拦住，允许后重试即可
