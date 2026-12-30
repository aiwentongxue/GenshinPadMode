# 第三方来源和许可

GenshinPadMode 的 iPadOS 适配代码由 aiwentongxue 及贡献者维护。v0.1.0（构建 35，2026-12-02）将桌面输入和图像控制思路改编到 arm64 iPadOS，增加了设备输入切换、指针处理、图像设置和本地签名打包脚本。项目整体按 GPL-3.0-only 分发，完整文本见 [LICENSE](LICENSE)。

| 来源 | 用途及许可 |
| --- | --- |
| [Paimonia](https://github.com/aiwentongxue/Paimonia) | 客户端兼容、输入和图像适配参考。上游采用 GPL-3.0。 |
| [GenshinDesktopMode R46-iven.4](https://github.com/aiwentongxue/GenshinDesktopMode/tree/R46-iven.4) | 参考地图拖动、交互滚轮、指针和素材选择等输入处理。地图触点状态由上游 `genshin/map_touch_state.h` 改编。该版本采用 GPL-3.0。 |
| [GenshinDesktopMode 原项目](https://github.com/cnSniperMike/GenshinDesktopMode) | 上游保留了早期 MIT 代码的版权和许可声明。该声明继续适用于源于这些 MIT 版本的部分，完整文本见 [GenshinDesktopMode.LICENSE](GenshinDesktopMode.LICENSE)。 |

对应源码和独立 Framework 可从同一个发布页获取。[GitHub Releases](https://github.com/aiwentongxue/GenshinPadMode/releases)

v0.2.0 增加了针对国服和国际服的 iOS 布局配置，并修复游戏内控制设备选择。Paimonia 双区服图像配置和 GenshinDesktopMode 托管布局用于对照，入口、回调和数据区在两份原始 iOS 客户端上核对。

移动端适配参照 [Paimonia f75e3c2](https://github.com/aiwentongxue/Paimonia/tree/f75e3c24e08aa2696da1f8c68150d33745d54dc2) 的国服 1277 配置、帧率、画质和游玩功能。ANR 主机代码来自 [OmniScale](https://github.com/mfxswitch/omniscale/tree/c7c59cba9e4719bd22601ed878ebd643afd8042b)，保留 [MIT 声明](ThirdParty/OmniScaleANR/NOTICE.md)，移除了 iOS 不支持的 Intel Mac 深度格式。

[Apex Compute 的 FG-V.B20](https://github.com/apex-compute/ANR/releases/tag/FG-V.B20) 是可选的本地输入。公开的 Framework 和源码均不包含模型权重、转换后的程序及模型内核。使用 `prepare-anr.py --download` 时，脚本直接向上游请求指定版本的工具与附加包，先校验内容，再在本机转换。各上游材料适用各自的使用条件。

v0.3.0 国服 1277 分支还移植了上述 Paimonia 版本的画质处理、世界相机、植被、快捷操作及界面逻辑。对应目录包括 `Sources/Lighting`、`Sources/Features`、`Sources/ANR`，并使用本项目的 iOS 生命周期、Metal 编码、客户端版本校验和设置持久化。代码遵循 GPL-3.0。游戏文件、测试证书与用户提供的测试图标均不属于源码包。

手柄提示的系列识别、样式和名称映射参考 [GenshinDesktopMode](https://github.com/aiwentongxue/GenshinDesktopMode/tree/main/genshin) 的 `controller_ui_policy.h`、`controller_sprite_policy.h` 与 `native_controller_sprites.h`。在 iOS 端通过 GameController 选择样式，按键图像取自运行中的客户端。插件源码不含游戏的图集。
