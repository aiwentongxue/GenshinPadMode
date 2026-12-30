# GenshinPadMode

GenshinPadMode 为原神 iPhone 和 iPad 客户端提供桌面式键鼠操作、手柄布局和独立图像设置。

[下载 v0.3.0](https://github.com/aiwentongxue/GenshinPadMode/releases/tag/v0.3.0) · [打包与安装](#打包与安装) · [iPhone Air 实测](IPHONE_AIR.md) · [iPad 测试记录](VERIFICATION.md)

## v0.3.0 兼容范围

插件构建 57，arm64，最低 iOS / iPadOS 16.0。打包需要一台 Mac、带 iPhoneOS SDK 的 Xcode 和 Python 3.9 或更新版本。

| 原神 iOS 客户端 | 验证范围 |
| --- | --- |
| 国服 7.3.0（1277） | 本次新增。iPhone Air 实测进入大世界、触屏、键鼠、USB DualSense、图像设置及可选帧生成。逐项结果和限制见[测试记录](IPHONE_AIR.md)。 |
| 国服 7.2.0（1257） | 保留 v0.2.0 配置。此前在 2018 款 12.9 英寸 iPad Pro 验证了三种控制设备的切换。 |
| 国际服 7.2.0（1258） | 保留原有打包配置。此前完成 Mac 端签名和静态检查，尚未在设备中验证操作。 |

本轮新增的增强功能与 `120*` 适用于国服 1277。国际服 7.3.0 尚未适配。客户端更新后请先运行 `inspect`，未知布局会在写入前停止。

## 国服 7.3.0 的新功能

- **切换操作方式**　在「设置 → 控制 → 控制设备」选触屏、键鼠或手柄。小齿轮可拖动，用手指点按或鼠标点击打开。USB DualSense 显示白色 PlayStation 键标，连接方式不明确时可在「手柄」中切换样式。
- **快捷操作**　外接键盘和齿轮都能用 F9 切换自动交互、F10 打开远程派遣、F12 打开远程合成。触屏和手柄布局下按快捷键仍保留原布局。派遣与合成需先启用，提交由玩家确认。
- **画质与镜头**　提供场景细节、全局光照、实验性体积雾、反射、次表面散射、各向异性采样、广角、镜头距离、关闭雾气和关闭角色虚化。
- **游玩优化**　提供远程合成、远程派遣、派蒙跟随、跳过队伍加载进度条、秘境内跳转地图、跳过传送动画和后摇。秘境地图支持可定位的天赋书和圣遗物来源。怪物来源沿用游戏原有行为。传送仍需实际加载。
- **恢复默认**　16 项增强首次启动均沿用游戏设置。齿轮里的「恢复增强功能默认值」保留渲染精度和隐藏 UID 偏好。

### 画面与帧率

小齿轮内可设置渲染精度和隐藏 UID。游戏支持普通 120 或 MetalFX 时直接使用原生选项。确认游戏缺少相应功能且设备支持时，插件才会在帧率列表补充普通 120，或在齿轮中提供 MetalFX Spatial。

**可选的 `120*` 需要在签名前[准备 ANR 模型](#可选的-anr-模型)。** 发布的 Framework 已编入帧生成代码，模型单独在 Mac 上准备。无需插帧时，直接用下载的 Framework 打包即可。

在支持 120 Hz 的兼容设备上使用 iOS 26 或更新系统，关闭低电量模式，在游戏内开启 TAA 和 MetalFX Spatial。进入大世界，完成画面检测后再到「设置 → 图像 → 帧率」选择 `120*`。普通 120 以原生渲染为目标。`120*` 以 60 帧为渲染目标，生成中间帧。实际流畅度取决于原帧率、场景和设备负载。

原帧率持续低于 52 FPS 时，插件保留 `120*` 选中并暂停插帧。设备未过热、原帧率连续约 8 秒达到 56 FPS 后首次恢复。若恢复后 20 秒内再次触发暂停，连续稳定时间依次延长为 30、60、120 秒。热状态进一步下降时回到 8 秒检测。小齿轮会显示当前原因和恢复条件。

## 打包与安装

从同一版 Release 下载 `GenshinPadMode-0.3.0-r57-Framework.zip`、`GenshinPadMode-0.3.0-r57-Source.zip` 和 `SHA256SUMS`。将三个文件放在同一个目录，在该目录运行 `shasum -a 256 -c SHA256SUMS`，两项均为 `OK` 后解压两个 ZIP。使用自己的原神 iOS IPA 和 Apple 签名资料。

签名目录需要 `证书文件.p12`、`描述文件.mobileprovision` 和 `密码.txt`。描述文件须覆盖目标 iPhone 或 iPad 的 UDID，并使用独立于两服 App Store 应用的明确 App ID。两服测试副本要在同一台设备上并存时，分别用两个测试 App ID。签名更新时沿用该区服的测试 App ID，可原位更新。可通过 Xcode 或 Finder 查看 UDID。 [Apple 的设备标识查看说明](https://developer.apple.com/documentation/xcode/locating-device-identifiers)

### 1. 检查 IPA

在解压后的源码目录运行以下命令。将 IPA 路径换成国服或国际服原始 iOS 安装包。检查命令会输出匹配的配置、地址迁移偏移量和包内支持的设备类型。偏移量为 0 表示匹配原位置。

```zsh
gpm_work="$(mktemp -d -t genshinpadmode)"
gpm_ipa="/path/to/Genshin.ipa"
gpm_framework="/path/to/GenshinPadMode.framework"
python3 Scripts/package.py inspect --ipa "$gpm_ipa"
```

### 可选的 ANR 模型

要使用 `120*`，先在 Mac 上装好 Xcode 的 Metal 工具链和 `spirv-cross`（可用 `brew install spirv-cross`）。在上一步的同一终端运行以下命令，输出到新目录，保留下载的原始 Framework。

```zsh
python3 Scripts/prepare-anr.py --download \
  --framework "$gpm_framework" --output "$gpm_work/with-anr" &&
  gpm_framework="$gpm_work/with-anr/GenshinPadMode.framework"
```

仅显式指定 `--download` 才会从 GitHub 获取固定版本的 [OmniScale 工具](https://github.com/mfxswitch/omniscale/tree/c7c59cba9e4719bd22601ed878ebd643afd8042b/tools/anr)和 [Apex Compute FG-V.B20 附加包](https://github.com/apex-compute/ANR/releases/tag/FG-V.B20)。脚本校验输入文件的 SHA-256，在本地转换模型并检查 iOS Metal 库。已有这些文件时可将 `--download` 换成 `--tools "/path/to/tools/anr" --addon "/path/to/anr-fg-V.B20-addon.zip"`。请按各上游项目的使用条件使用。

### 2. 生成签名测试 App

将示例中的 IPA 和签名资料路径换成实际路径。

```zsh
gpm_credentials="/path/to/signing-materials"
python3 Scripts/package.py --credentials "$gpm_credentials" prepare \
  --ipa "$gpm_ipa" \
  --framework "$gpm_framework" \
  --output "$gpm_work/signed"
```

如需同时保存签名 IPA，可在打包命令末尾加上 `--archive "$gpm_work/GenshinPadMode-Test.ipa"`。

### 3. 安装到 iPhone 或 iPad

连接并解锁设备，完成配对后执行。国服输出 `Yuanshen.app`，国际服输出 `GenshinImpact.app`。把示例中的文件名换成打包命令显示的 App 路径。

```zsh
python3 Scripts/package.py --credentials "$gpm_credentials" device \
  --device "<测试设备 UDID>" \
  --app "$gpm_work/signed/plugin/Payload/Yuanshen.app" \
  --launch
```

按以上默认流程生成的测试副本显示为「原神国服测试」或「原神国际服测试」，使用独立标识，可与 App Store 版并存。

单独的同标识测试可参考 [iPhone Air 本地构建](IPHONE_AIR.md#本地构建)。`--keep-bundle-id` 会保留游戏原标识，同一设备无法同时安装同标识副本和商店版。请勿在已有商店版或来源不明的安装上直接覆盖。上面的 `device` 命令用于独立测试 ID。

### 后续更新

- **插件更新**　用新 Release 的 Framework 和打包脚本重新生成测试 App。更新同一区服时沿用原来的签名团队和测试 App ID，可以直接覆盖安装并保留该副本的数据。
- **游戏更新**　先对新版原始 iOS IPA 运行 `inspect`。匹配成功后按以上步骤打包和覆盖安装。遇到未知布局时，等支持该客户端的配置发布。

## 游戏内操作

- **控制设备**　先在系统里连接键鼠或手柄，进入游戏「设置 → 控制 → 控制设备」选择触屏、键盘鼠标或手柄。大世界也支持按实际输入热切换。
- **键鼠**　进入大世界后移动鼠标控制视角。按住 Option 从中央呼出游戏箭头，松开回到角色视角。按住 Tab 操作轮盘，按 Esc 打开派蒙菜单。菜单中的箭头跟随当前指针位置，地图和活动从角色视角通过快捷键打开时会把箭头放到中央。
- **系统红圈**　在 iPad「设置 → 辅助功能 → 触控」关闭「辅助触控」。多个 F 交互选项或凯瑟琳对话展开时，滚轮可逐项移动高亮。地图传送进入全屏加载后，游戏光标暂时隐藏。
- **图像**　点击可拖动的小齿轮打开图像设置。渲染精度可选游戏默认、0.5、0.6、0.7、0.8、0.9、1.0，数字档以当前全屏窗口的原生像素为基准。帧率选项以当前设备和客户端实际显示为准。
- **MetalFX 与 UID**　支持原生 MetalFX 的设备请使用游戏内开关。齿轮的「隐藏 UID」会隐藏画面右下角和派蒙资料卡里的 UID，重启会保留此设置。

## 从源码构建

```zsh
zsh Scripts/test.sh
GPM_ANR_HOST_ONLY=1 zsh Scripts/build.sh
```

此命令生成与发布版相同配置的插件，含 ANR 支持代码，不带独立模型。省略 `GPM_ANR_HOST_ONLY` 可构建不含 ANR 代码的版本。要在编译时直接加入本地模型，请改用 `GPM_ANR_MODEL`，详见[本地构建说明](IPHONE_AIR.md#本地构建)。

构建脚本输出 arm64 iOS Framework 的路径。Framework 与打包脚本应来自同一份源码，源码里的 `Profiles/Layouts.json` 同时用于生成运行时配置和检查原始客户端。

## 许可证

项目源代码和编译后的插件按 **GPL-3.0-only** 分发。Release 同时提供对应源码和构建、打包脚本。保留早期 GenshinDesktopMode 的 MIT 版权和许可文本。[GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)

感谢 Paimonia、GenshinDesktopMode 及其贡献者。GenshinPadMode 是独立项目。原神及相关游戏素材的权利归各权利人所有。
