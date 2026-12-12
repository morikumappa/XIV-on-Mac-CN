# 致谢 / Acknowledgements

XIV on Mac CN 站在下列开源项目的肩膀上。各项目许可以其仓库或随附文本为准。

## 上游外壳 · GPL-3.0

- **[marzent/XIV-on-Mac](https://github.com/marzent/XIV-on-Mac)** —— 本应用的直接上游：SwiftUI 外壳、wine 运行时打包、DXMT 图形栈集成、XIVLauncher.NativeAOT 源码子模块。

## 登录内核 · GPL-3.0

- **[goatcorp/FFXIVQuickLauncher](https://github.com/goatcorp/FFXIVQuickLauncher)**（XIVLauncher / XIVLauncher.Core）—— 登录与补丁框架上游（`XIVLauncher-CN/source`、`XIVLauncher.NativeAOT/source` 两个子模块的上游）。
- **[AtmoOmen/FFXIVQuickLauncher](https://github.com/AtmoOmen/FFXIVQuickLauncher)**（CN 分支）—— 国服登录协议（2026-12 合服后无大区形态）、设备指纹、V3 CDN 签名与全量下载机制的移植来源。
- **[ottercorp](https://github.com/ottercorp)** —— 国服协议先行者与长年维护者，本项目演进全程的对照系。
- **[bluefissure/XIVLauncherCN](https://github.com/bluefissure/XIVLauncherCN)** —— mac 版国服启动器参考。

## 卫月 Dalamud · AGPL-3.0

- **[goatcorp/Dalamud](https://github.com/goatcorp/Dalamud)** —— 插件框架上游。
- **[ottercorp/Dalamud](https://github.com/ottercorp/Dalamud)**（[aonyx.ffxiv.wang](https://aonyx.ffxiv.wang) 分发）—— 国服 Dalamud 与 .NET 运行时的实际分发源。

## 图形栈与运行时

- **[3Shain/dxmt](https://github.com/3Shain/dxmt)**（DXMT）—— D3D11→Metal 转换层，随 xom wine 运行时打包（许可证随版本演变，以随附文本为准）。
- **[WineHQ](https://www.winehq.org)** —— Wine 运行时（LGPL-2.1），随 xom 包分发。

## 其他第三方库

Serilog、SharpCompress、xdelta3 等，以各包随附许可为准。

---

FINAL FANTASY XIV © SQUARE ENIX CO., LTD. 本应用为第三方启动器，与 Square Enix 及国服运营方（盛趣游戏）无隶属关系；游戏内容、商标归其权利人所有。仅供连接国服使用。
