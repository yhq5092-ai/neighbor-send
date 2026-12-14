# 邻传 NeighborSend

Windows、macOS 桌面软件与 Android App，通过局域网双向传文件。Flutter/Dart 原生客户端工程，不是网页原型。

## 1.3.0 局域网网页收发

一端打开邻传，点击“网页传输”，另一端同局域网扫码或打开完整链接即可上传/下载，无需安装。仅分享主动选中的文件，上传需邻传端确认；链接一小时过期，可随时结束分享。网页暂不支持续传或可靠后台运行，当前 HTTP 未加密。使用方法和验证边界见 `docs/网页传输说明_1.3.0.txt`。

## 1.2.1 续传修复

停止传输现在保留断点；双方升级后点击“继续上次传输”，经确认和校验只发送剩余字节。分包应用重复导出保持相同字节，避免无故重传。34 项测试通过，包含发送方/接收方取消及双方重启后的已传字节复用验证。

传应用只分享当前手机的安装包，不保证另一台手机能安装。CPU 架构、系统版本、签名冲突或应用自身限制不兼容时，应从接收手机的应用商店安装。详见 `docs/修复说明_1.2.1.txt`。

## 1.2.0 安卓传应用

安卓增加“传应用”入口，搜索和勾选可分享的已安装用户应用，再选择目标设备发送。普通应用导出原始 APK；分包应用发送包含基础及全部已安装附加 APK 的完整 ZIP，并明确需要分包安装工具。无需 QUERY_ALL_PACKAGES，不读取账号或应用数据。继续支持后台传输、进度预估和断点续传。

32项自动测试及原生打包器检查通过，真实手机上的列表、提取和安装兼容性仍待验收。详见 `docs/传应用说明_1.2.0.txt`。

## 1.1.1 剩余时间预估

传输界面显示整批预计剩余时间，使用最近约八秒的实际吞吐量，预热约两秒后开始估算。续传数据不计入测速；断流时暂停估算，最终校验或等待回执时单独提示。保留每批最多200个文件、批内顺序发送和一次一个批次的规则；不设任意GB上限。详细说明见 `docs/剩余时间与批量限制_1.1.1.txt`。

## 1.1.0 后台与续传更新

安卓已增加常驻通知的 dataSync 前台服务，开始传输后可切换应用。新版本间支持持久断点：断开后恢复网络，在发送端点击“继续上次传输”，接收端重新确认即可。界面显示恢复字节数，并验证已收前缀和完整文件的 SHA-256。

支持两端重启后继续最近一个未完成批次、损坏断点重传、完成回执丢失时避免重复保存。源文件需仍存在，断点缓存启动时清理七天前的数据。旧客户端仍可普通互传，续传需双方升级。详细规则与后台限制见 `docs/后台与续传说明_1.1.0.txt`。

静态分析与 25 项测试通过；后台、锁屏及省电模式仍需安卓真机验收。下文旧版记录保留为实现过程，不作为 1.1.0 的验收结果。

## 功能

- UDP 组播、广播自动发现；组播被过滤时自动探测本机私有 IPv4 的 /24 邻域。一次手动连接即可双向识别。
- 每批 1–200 个文件，整批接受或拒绝，双向流式传输。
- 显示进度、速度、当前文件和校验完成数量；支持取消、确认及传输超时。
- SHA-256 校验成功后保存；重名自动编号；损坏数据清理，网络中断保留断点。
- 本地设置和最近 200 条历史；Windows/Mac 接收目录可选；Android 文件可打开、通过系统文件选择器导出。
- 安卓传输期间使用常驻通知的前台服务，可切换应用；断开后手动继续上次传输。

本项目独立实现邻传协议 v1，参考 LocalSend 产品思路，不与 LocalSend 协议兼容。
当前为局域网 HTTP，**未提供传输加密**。1.1.0 增加后台服务和断点续传；不包含文件夹、账号或跨互联网传输。

## 当前验证状态

2026-12-07，在 macOS 配置 Flutter 3.50.2 / Dart 3.14.2。
静态分析无问题，22 项自动网络与布局测试通过；详细记录见 `docs/测试记录.txt`。
本机双实例真实 HTTP 传输 1 GiB 文件并独立核对 SHA-256 成功，耗时 13.042 秒（含传输流程校验，不代表跨设备速度）。
真实 Windows、macOS 与 Android 安装、发现、双向传输、系统文件操作仍需按 `docs/真机验收.csv` 逐项验收。
`docs/previews` 是真实 Flutter 界面渲染，设备列表采用样例数据，不能代替真机截图。

Android 发布 APK 已生成并通过签名、ZIP 完整性检查，详见 `dist/build-info.json`；用户已实测旧版安卓与 Mac 双向手动 IP 传输，新版 1.0.1 待复测。Mac `.app` 已构建、验签并安装启动，本地接收服务已验证；Windows 1.0.1 运行包已由 GitHub Actions 生成，并在 Windows 环境通过原生启动及接收服务检查。

## 本地运行

先安装 Flutter（推荐 3.50.2），执行：

```sh
flutter doctor -v
flutter pub get
flutter analyze
flutter test --reporter expanded
```

Windows 10/11 x64：安装 Visual Studio 的“使用 C++ 的桌面开发”工作负载。

```powershell
flutter run -d windows
powershell -ExecutionPolicy Bypass -File tool/build-windows.ps1
```

构建脚本输出 `dist/neighbor-send-windows-x64.zip`，包括完整运行目录与微软 VC++ 运行库安装程序。
解压后运行 `neighbor_send.exe`，不要单独复制 EXE。首次运行允许专用网络防火墙访问。

Android 10+：安装 Android SDK、JDK 21，开启手机 USB 调试。

```sh
flutter devices
flutter run -d <android-device-id>
bash tool/build-android.sh
```

输出 `dist/neighbor-send-android.apk`。当前 release 构建使用调试密钥签名，仅供实训侧载测试；正式分发应使用自有签名密钥。
未假定当前 Mac 能构建 Windows 二进制。仓库包含可手动触发的 GitHub Actions 三平台构建工作流；已推送私有仓库并运行 Windows 云端构建。

macOS 12+：已使用 Xcode 27.2 成功构建，安装到 `/Applications/NeighborSend.app`，本地接收服务响应正常。构建包支持 arm64 与 x86_64，尚需跨设备验收。

```sh
flutter run -d macos
bash tool/build-macos.sh
```

输出 `dist/neighbor-send-macos.zip`，内含 `NeighborSend.app`。Mac 端采用直接安装的非 App Store 沙盒配置，以便持久使用自选接收目录；设置了本地网络、下载及文稿目录用途说明。首次运行需允许系统要求的本地网络和文件夹访问。课堂构建未进行 Developer ID 公证，公开发行需要另行签名、公证。详见 `docs/Mac运行说明.txt`。

新增三实例六方向的真实回环 HTTP 路由测试；三个实例仅使用 Windows、Mac、Android 的标签，不代表完成了三种系统的真机测试。

## 使用

1. 两端连接允许设备互访的同一 Wi-Fi，启动邻传。
2. 在“设置”中查看或修改设备名称。
3. 选择文件，在“附近设备”选择对方，点击“发送到此设备”。
4. 接收方检查文件列表后“接受文件”；成功后打开文件，Android 可另行导出。
5. 自动发现失败时，在目标设备的“设置”查看 IPv4，在发送端“手动连接”。

发现与接收默认端口为 UDP/TCP `53318`。校园网/访客 Wi-Fi 可能有设备隔离；换用允许互访的路由器或热点测试。
进度达到 100% 仍需等待校验完成；若部分文件已完成后停止，已完成文件保留；1.2.1 接收端保留当前可续传文件的断点，校验损坏的数据会清理重传。

## 架构与协议

- `lib/main.dart`：中文响应式界面、文件选择、手机导出、平台生命周期。
- `lib/core/`：独立于 Flutter UI 的模型、设置记录、发现服务与传输引擎。
- `test/`：真实本地 HTTP 网络测试和桌面/手机布局测试。
- `android/`、`windows/`、`macos/`：平台工程；安卓包含多播锁和流式系统文档导出。
- `tool/`：打包、真实大文件测试、可选界面预览工具。

1.0.1 对每个 IPv4 网卡选择组播出口，增加 UDP 广播、单播回应和 HTTP 双向登记。启动、刷新及每 30 秒会触发私有 /24 邻域探测（最多四个邻域、16 并发，只访问邻传端口），用于过滤组播的网络。此兜底不保证覆盖大型非 /24 网络；完全隔离的设备仍无法互访。

UDP 消息包含 `app=neighbor-send`、`version=1`、设备 ID、名称、类型、端口；来自自身的消息被忽略，16 秒无消息的自动发现设备过期。登记设备每 8 秒探测。

| HTTP 接口 | 方法 | 用途 |
| --- | --- | --- |
| `/neighbor/v1/info` | GET | 查询软件版本、设备名称和端口 |
| `/neighbor/v1/register` | POST | 交换设备信息，一次连接双方可见 |
| `/neighbor/v1/prepare` | POST | 提交发送者及文件元数据，创建待确认会话 |
| `/neighbor/v1/decision` | GET | 查询接收决定 |
| `/neighbor/v1/upload` | POST | 上传单个声明过的文件 |
| `/neighbor/v1/cancel` | POST | 取消会话 |

申请成功返回 `session` 和随机 `token`；查询、上传和取消均需携带它们。上传还需 `file` ID，并验证请求来源 IP。文件元数据包含 ID、名称、大小、SHA-256，不接受未声明的文件、重复 ID 或超过声明大小的内容。
60 秒未确认或连续 30 秒无传输进展会失败；文件不完整或哈希不一致不会成为完成文件。

## 开发验证

```sh
flutter test --reporter expanded
# 生产引擎真实 HTTP 大文件验证（1 GiB，临时文件自动清理）
dart run tool/smoke_transfer.dart 1024
```

可选 macOS 界面预览（加载本机中文字体，不分发系统字体）：

```sh
flutter test tool/render_previews.dart
```

参考来源：[LocalSend](https://localsend.org/)、[LocalSend 协议](https://github.com/localsend/protocol)、[Flutter Windows 开发](https://docs.flutter.dev/platform-integration/windows/setup)。
依赖许可由各依赖维护；软件设置中的 Flutter 许可页展示随应用打包的许可信息。
