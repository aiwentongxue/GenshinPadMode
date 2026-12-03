# 第三方来源和许可

GenshinPadMode 的 iPadOS 适配代码由 aiwentongxue 及贡献者维护。v0.1.0（构建 35，2026-12-02）将桌面输入和图像控制思路改编到 arm64 iPadOS，增加了设备输入切换、指针处理、图像设置和本地签名打包脚本。项目整体按 GPL-3.0-only 分发，完整文本见 [LICENSE](LICENSE)。

| 来源 | 用途及许可 |
| --- | --- |
| [Paimonia](https://github.com/aiwentongxue/Paimonia) | 客户端兼容、输入和图像适配参考。上游采用 GPL-3.0。 |
| [GenshinDesktopMode R46-iven.4](https://github.com/aiwentongxue/GenshinDesktopMode/tree/R46-iven.4) | 参考地图拖动、交互滚轮、指针和素材选择等输入处理。地图触点状态由上游 `genshin/map_touch_state.h` 改编。该版本采用 GPL-3.0。 |
| [GenshinDesktopMode 原项目](https://github.com/cnSniperMike/GenshinDesktopMode) | 上游保留了早期 MIT 代码的版权和许可声明。该声明继续适用于源于这些 MIT 版本的部分，完整文本见 [GenshinDesktopMode.LICENSE](GenshinDesktopMode.LICENSE)。 |

对应源码和独立 Framework 可从同一个发布页获取。[GitHub Releases](https://github.com/aiwentongxue/GenshinPadMode/releases)

v0.2.0 增加了针对国服和国际服的 iOS 布局配置，并修复游戏内控制设备选择。Paimonia 双区服图像配置和 GenshinDesktopMode 托管布局用于对照，入口、回调和数据区在两份原始 iOS 客户端上核对。
