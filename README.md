# GenshinPadMode

GenshinPadMode 为原神 iPhone 和 iPad 客户端提供桌面式键鼠操作、手柄布局和独立图像设置。

[已发布版本](https://github.com/aiwentongxue/GenshinPadMode/releases/latest) · [测试记录](VERIFICATION.md)

## iPhone Air 国服测试版

本分支为 v0.3.0 本机测试版，新增国服 7.3.0（1277）。范围、签名方式、画质和设备结果见 [iPhone Air 实测记录](IPHONE_AIR.md)。下方第 38 轮说明保留给旧版 7.2。旧版发布页的 Framework 不包含本分支的新功能。

- 齿轮可拖动，点按或鼠标点击打开。触屏、键鼠和手柄布局共享 F9 自动交互、F10 远程派遣、F12 远程合成。派遣、合成需要先开启对应开关，最终确认由玩家操作。
- 手柄提示跟随活动手柄。USB DualSense 显示白色 PlayStation 键标。iOS 未报告连接方式时，DualSense 默认显示白色，可在小齿轮的「手柄」中手动切换键标样式。确认与返回按键沿用游戏设置。
- 图像设置仅扩展游戏的帧率列表。普通 120 和 MetalFX 若已由游戏提供，插件不重复添加。进入大世界，启用 TAA 与 MetalFX Spatial，并通过设备、模型和渲染检查后才提供 `120*`。选中后以 60 为渲染目标生成中间帧，帧率取决于场景、设备温度和系统调度。原帧持续降速时会暂停插帧，保留 `120*` 选中。设备未过热且原帧稳定后自动恢复。若恢复后很快又降速，会延长重试间隔。小齿轮显示暂停原因和恢复条件。
- 齿轮内提供渲染精度和 UID 隐藏。16 项画质、镜头和游玩增强默认均遵循游戏设置。「恢复增强功能默认值」保留渲染精度和 UID 偏好。
- 在地图中关闭「关闭雾气效果」后，回到大世界时恢复该场景原先的雾气。秘境跳转支持能唯一定位到已解锁秘境的掉落来源，例如天赋书和圣遗物。

## v0.2.0 兼容范围

| 项目 | 支持范围 |
| --- | --- |
| 版本 | **v0.2.0（第 38 轮）**，arm64，最低 iOS / iPadOS 16.0 |
| Mac 打包验证 | 国服 **7.2.0（1257）**、国际服 **7.2.0（1258）** |
| 本版实机范围 | 国服在 2018 款 12.9 英寸 iPad Pro（iPadOS 18.7.8）验证三种控制设备的菜单切换。国际服和 iPhone 当前完成打包验证。 |
| 安装工具 | Mac、带 iPhoneOS SDK 和 `devicectl` 的 Xcode、Python 3.9 或更新版本 |

打包按入口指令和数据布局匹配兼容配置。游戏版本号和构建号用于显示。所依赖的代码和数据以同一偏移整体移动时，打包器会重新定位，并校验所有入口指令、数据区和回调槽。函数各自移位、入口指令或数据布局发生变化时，要先验证对应配置。校验未通过时，打包器在改写前停止。国服和国际服分别使用同一个 Framework 里的不同配置。

## 功能

- 触屏、键鼠和手柄按实际输入切换，分别使用对应的游戏布局。
- 鼠标转视角，按住 Option 从画面中央呼出游戏光标，按住 Tab 操作快捷轮盘。支持地图拖动、多项交互和对话选项的滚轮切换。
- 支持尘歌壶家具点选与镜头拖动，也可在还圣奥迹、武器强化和圣遗物强化的素材列表中按住左键拖动多选。
- 右下角可拖动齿轮提供渲染精度、60／120 帧目标、MetalFX Spatial 和隐藏 UID。隐藏 UID 可覆盖画面水印和派蒙资料卡。

## 打包与安装

从同一页 GitHub Release 下载并解压 `Framework.zip` 和 `Source.zip`。Framework 压缩包提供编译好的插件，源码压缩包提供 `Scripts/package.py` 打包脚本。还需准备原神 iOS IPA 和自己的 Apple 签名资料。

签名目录需要 `证书文件.p12`、`描述文件.mobileprovision` 和 `密码.txt`。描述文件须覆盖目标 iPhone 或 iPad 的 UDID，并使用独立于两服 App Store 应用的明确 App ID。两服测试副本要在同一台设备上并存时，分别用两个测试 App ID。签名更新时沿用该区服的测试 App ID，可原位更新。可通过 Xcode 或 Finder 查看 UDID。 [Apple 的设备标识查看说明](https://developer.apple.com/documentation/xcode/locating-device-identifiers)

### 1. 检查 IPA

在解压后的源码目录运行以下命令。将 IPA 路径换成国服或国际服原始 iOS 安装包。检查命令会输出匹配的配置、地址迁移偏移量和包内支持的设备类型。偏移量为 0 表示匹配原位置。

```zsh
gpm_work="$(mktemp -d -t genshinpadmode)"
gpm_ipa="/path/to/Genshin.ipa"
gpm_framework="/path/to/GenshinPadMode.framework"
python3 Scripts/package.py inspect --ipa "$gpm_ipa"
```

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

主屏幕上的测试副本显示为「原神国服测试」或「原神国际服测试」，可与 App Store 版并存。

### 后续更新

- **插件更新**　用新 Release 的 Framework 和打包脚本重新生成测试 App。更新同一区服时沿用原来的签名团队和测试 App ID，可以直接覆盖安装并保留该副本的数据。
- **游戏更新**　先对新版原始 iOS IPA 运行 `inspect`。匹配成功后按以上步骤打包和覆盖安装。遇到未知布局时，等支持该客户端的配置发布。

## 游戏内操作

- **控制设备**　先在系统里连接键鼠或手柄，进入游戏「设置 → 控制 → 控制设备」选择触屏、键盘鼠标或手柄。大世界也支持按实际输入热切换。
- **键鼠**　进入大世界后移动鼠标控制视角。按住 Option 从中央呼出游戏箭头，松开回到角色视角。按住 Tab 操作轮盘，按 Esc 打开派蒙菜单。菜单中的箭头跟随当前指针位置，地图和活动从角色视角通过快捷键打开时会把箭头放到中央。
- **系统红圈**　在 iPad「设置 → 辅助功能 → 触控」关闭「辅助触控」。多个 F 交互选项或凯瑟琳对话展开时，滚轮可逐项移动高亮。地图传送进入全屏加载后，游戏光标暂时隐藏。
- **图像**　点右下角齿轮打开图像设置。渲染精度可选游戏默认、0.5、0.6、0.7、0.8、0.9、1.0，数字档以当前全屏窗口的原生像素为基准。帧率可选游戏默认、60 帧及设备支持时的 120 帧，实际帧率随渲染精度、设备和场景负载变化。
- **MetalFX 与 UID**　MetalFX Spatial 在通过设备探测后可开启，默认关闭。齿轮的「隐藏 UID」会隐藏画面右下角和派蒙资料卡里的 UID，重启会保留此设置。

## 从源码构建

```zsh
zsh Scripts/test.sh
zsh Scripts/build.sh
```

构建脚本输出 arm64 iOS Framework 的路径。Framework 与打包脚本应来自同一份源码，源码里的 `Profiles/Layouts.json` 同时用于生成运行时配置和检查原始客户端。

## 许可证

项目源代码和编译后的插件按 **GPL-3.0-only** 分发。Release 同时提供对应源码和构建、打包脚本。保留早期 GenshinDesktopMode 的 MIT 版权和许可文本。[GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)

感谢 Paimonia、GenshinDesktopMode 及其贡献者。GenshinPadMode 是独立项目。原神及相关游戏素材的权利归各权利人所有。
