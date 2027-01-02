<div align="center">

<img src="xom_logo.png" alt="XIV on Mac CN" width="400">

<br>

<img src="xom_animated.gif" alt="XIV on Mac CN Preview" width="600">

### XIV on Mac 国服版（XIV on Mac CN）

**macOS 上的最终幻想 XIV 国服启动器**

基于 [marzent/XIV-on-Mac](https://github.com/marzent/XIV-on-Mac) 改造的社区开源项目：
SwiftUI 外壳 + .NET NativeAOT 登录内核，Wine启动游戏。

[![macOS](https://img.shields.io/badge/macOS-Apple%20Silicon-black?style=for-the-badge&logo=apple&logoColor=white)](#系统要求)
[![开源](https://img.shields.io/badge/%E5%BC%80%E6%BA%90-100%25-brightgreen?style=for-the-badge&logo=github&logoColor=white)](#致谢--acknowledgements)
[![国服](https://img.shields.io/badge/%E5%9B%BD%E6%9C%8D-%E4%B8%89%E6%A8%A1%E5%BC%8F%E7%99%BB%E5%BD%95-blue?style=for-the-badge&labelColor=000000)](#主要特性)

</div>

---

## ⚠️ 免责声明

- 本项目为**社区非官方工具**，与 Square Enix、盛趣游戏（SDO）无任何关联。
- 登录与游玩需要**已激活的国服账号**；游戏本体为国服官方游戏客户端，本工具不修改游戏数据。
- 非官方启动器。使用第三方启动器产生的账号风险自负。
- 当前处于**内测阶段**，暂未做 Developer ID 签名与公证，见[已知问题](https://github.com/morikumappa/XIV-on-Mac-CN/issues/1)。

---

## 主要特性

| 特性 | 说明 |
|---------|-------------|
| **国服三模式登录** | 账密登录（含静密锁动态密码）、手机扫码登录、一键登录，全部走国服协议 |
| **国服资讯源** | 启动器新闻/横幅/专题直接取自盛趣 API，链接指向国服官网 |
| **卫月（Dalamud）支持** | 国服 .NET 运行时与插件框架（aonyx 分发），`/xlplugins` 真机验证可用 |
| **原生性能** | DXMT（D3D11→Metal）、MSync、MetalFX Upscaling，帧率优于官方 Mac 启动器与 CrossOver* |
| **V3 增量更新** | 官方清单逐文件校验、差分增量下载、按清单修复，弱网可取消/续传/动态限速 |
| **全新安装导引** | 首次安装全程中文导引，自动补齐国服登录组件与 FFXIV.cfg 预置 |
| **8.0 bench 国服兼容** | 银海之天舟 benchmark 兼容国服测试程序，中文界面 |


> *帧率提升幅度因硬件配置而异

**wine 基底：** [marzent/winecx](https://github.com/marzent/winecx) wine 12 线（与上游 XIV on Mac 5.7.1 同款，DXMT 0.81）

---

## 系统要求

- **Apple Silicon Mac**（M1 及以后，不支持 Intel）
- 较新的 macOS（开发与测试基于 macOS 26/27）
- 国服客户端本体：首次启动时通过安装导引自动下载，或手动指定已安装的目录

---

## 安装

1. 从Release获取 `XIV on Mac CN.app`（当前未公证）。
2. 首次打开若被 Gatekeeper 拦截：**右键 → 打开**，或在「系统设置 → 隐私与安全性」中点「仍要打开」。
3. 首次启动会进入安装导引：选择安装方式 → 自动下载国服客户端 → 登录进游戏。
4. 数据目录独立于国际服工具（`~/Library/Application Support/XIV on Mac CN/`），两者可共存。
5. v5.7.1.beta7 起支持应用内自动更新（菜单「检查更新」）；beta6 及更早版本升级需手动下载新包替换。
6. 应用为 ad-hoc 签名，每次更新后第一次读取登录状态会弹钥匙串授权窗——请点「**始终允许**」，之后到下次更新前都不再弹（实测跨启动持久；若点单次「允许」，之后的每次读操作都会重新弹窗）。这是 ad-hoc 签名的限制：条目授权钉死创建它的那个版本的签名，更新换了签名就必须重新授权一次。所有会话已合并在单条 Keychain 条目里（服务 `com.morikumappa.XIVonMacCN.sdo`，账户 `sdo-session`）；从旧版升级到本版需重新登录一次（旧版 `cas.sdo.com` 下的条目不再使用，可自行在「钥匙串访问」里删除——只删本应用创建的 `account`/`session-…` 条目，不要动盛趣官方客户端自己的条目）。

升级说明：从旧版本升级后首次启动会重建 wine prefix（一次性，几十秒），已安装的游戏路径不受影响。详见[已知问题](https://github.com/morikumappa/XIV-on-Mac-CN/issues/1)。

---

## 已知问题

见 [已知问题](https://github.com/morikumappa/XIV-on-Mac-CN/issues/1)。反馈新问题时请附上启动器日志（`~/Library/Application Support/XIV on Mac CN/logs/`）。

---

## 从源码构建（开发者）

```bash
git clone --recurse-submodules <本仓库地址>
cd XIV-on-Mac
xcodebuild -project "XIV on Mac.xcodeproj" -scheme "XIV on Mac" -configuration Debug build
```

- 依赖 Xcode 与 .NET 10 SDK（`~/.dotnet`，构建阶段会自动 `dotnet publish` NativeAOT 登录内核，工程 TFM 为 `net10.0`）。
- 依赖 Rust 工具链（cargo）：`Ensure xdelta shim dylib` 构建阶段会无条件 `cargo build --release`（自判增量，产物未变时秒级空跑）；未安装 cargo 且 dylib 已在时降级为告警沿用现有产物，缺失才硬失败。手工构建/排障入口：`XIV on Mac/XIVLauncher-CN/source/src/XIVLauncher.XdeltaShim/build-release.sh`。
- wine 运行时（392 MB）不随仓库分发，需从 xom 包获取后放入 `XIV on Mac/wine/`。

---

## 致谢 / Acknowledgements

XIV on Mac CN 站在下列开源项目的肩膀上。各项目许可以其仓库或随附文本为准。

- **[marzent/XIV-on-Mac](https://github.com/marzent/XIV-on-Mac)**（GPL-3.0）—— 本应用的直接上游：SwiftUI 外壳、wine 运行时打包、DXMT 图形栈集成、XIVLauncher.NativeAOT 源码子模块。感谢 Marzent 与 XoM 团队多年的工作。
- **[AtmoOmen/FFXIVQuickLauncher](https://github.com/AtmoOmen/FFXIVQuickLauncher)**（CN 分支，即「Soil」）—— 登录内核国服化的核心基础，也是本项目 `XIVLauncher-CN/source` 子模块的直接代码基线（Soil 6.8.1）：国服登录协议（合服后无大区形态）、设备指纹、V3 CDN 签名与全量下载机制的移植来源。
- **[ottercorp/XIVLauncher.Core](https://github.com/ottercorp/XIVLauncher.Core)** (cn 分支) 本项目的国服启动器参考，**[ottercorp/Dalamud](https://github.com/ottercorp/Dalamud)** —— 卫月插件框架及其国服分支，经 [aonyx.ffxiv.wang](https://aonyx.ffxiv.wang) 分发。
- **[goatcorp/FFXIVQuickLauncher](https://github.com/goatcorp/FFXIVQuickLauncher)**（GPL-3.0）—— XIVLauncher 登录内核的根上游，**[goatcorp/Dalamud](https://github.com/goatcorp/Dalamud)**（AGPL-3.0）—— 卫月插件框架的根上游。
- **[3Shain/dxmt](https://github.com/3Shain/dxmt)**（DXMT）—— D3D11→Metal 转换层，游戏在本项目下的图形渲染全部经由它完成。
- **[WineHQ](https://www.winehq.org)** —— Wine 运行时（LGPL-2.1），经由 marzent/winecx 打包随应用分发。
- **xdelta3**、**Serilog**、**SharpCompress** 等第三方库以各包随附许可为准。

---

<div align="center">

**Made with ❤️ for the FFXIV CN Mac Community**

[![Stars](https://img.shields.io/github/stars/morikumappa/XIV-on-Mac-CN?style=social)](https://github.com/morikumappa/XIV-on-Mac-CN)

</div>
