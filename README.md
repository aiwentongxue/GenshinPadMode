# GenshinPadMode

GenshinPadMode 为原神国服 iPad 版提供桌面式键鼠操作、手柄布局和独立图像设置。

[下载 Release](https://github.com/aiwentongxue/GenshinPadMode/releases/latest) · [真机验收记录](VERIFICATION.md)

## 兼容范围

| 项目 | 支持范围 |
| --- | --- |
| 游戏客户端 | 原神国服 **7.2.0（1257）**，可执行文件 UUID 为 `2A90763F-BD0E-3A09-954D-931A5815A5B2` |
| 插件 | **v0.1.0（第 35 轮）**，arm64，最低 iPadOS 16.0 |
| 真机验证 | 2018 款 12.9 英寸 iPad Pro（A12X），iPadOS 18.7.8 |
| 安装工具 | Mac、带 iPhoneOS SDK 和 `devicectl` 的 Xcode、Python 3.9 或更新版本 |

打包脚本会核对游戏版本和可执行文件指纹。游戏更新或构建号改变后，需要对应版本的插件。

## 功能

- 触屏、键鼠和手柄按实际输入切换，分别使用对应的游戏布局。
- 鼠标转视角，按住 Option 从画面中央呼出游戏光标，按住 Tab 操作快捷轮盘。支持地图拖动、多项交互和对话选项的滚轮切换。
- 支持尘歌壶家具点选与镜头拖动，也可在还圣奥迹、武器强化和圣遗物强化的素材列表中按住左键拖动多选。
- 右下角可拖动齿轮提供渲染精度、60／120 帧目标、MetalFX Spatial 和隐藏 UID。隐藏 UID 可覆盖画面水印和派蒙资料卡。

## 打包与安装

Release 提供插件 Framework 和对应源码。打包需要自行准备可合法使用、符合上表版本的原神 IPA，以及自己的 Apple 签名资料。

签名目录需要 `证书文件.p12`、`描述文件.mobileprovision` 和 `密码.txt`。描述文件应包含目标 iPad 的 UDID，并使用独立于 App Store 版原神的明确 App ID。签名更新时沿用这个 App ID，可原位更新测试副本。可通过 Xcode 或 Finder 查看 UDID。[Apple 的设备标识查看说明](https://developer.apple.com/documentation/xcode/locating-device-identifiers)

### 1. 获取 Framework 和对应源码

下载 `GenshinPadMode-0.1.0-r35-Framework.zip`，用 `shasum -a 256` 核对 Release 中的 `SHA256SUMS`。源码可下载同页的 `GenshinPadMode-0.1.0-r35-Source.zip`，也可获取发布标签。[v0.1.0 Release](https://github.com/aiwentongxue/GenshinPadMode/releases/tag/v0.1.0)

```zsh
git clone --branch v0.1.0 --depth 1 https://github.com/aiwentongxue/GenshinPadMode.git
cd GenshinPadMode
gpm_work="$(mktemp -d -t genshinpadmode)"
ditto -x -k "$HOME/Downloads/GenshinPadMode-0.1.0-r35-Framework.zip" "$gpm_work"
```

### 2. 生成签名测试 App

将示例中的 IPA 和签名资料路径换成实际路径。

```zsh
gpm_credentials="/path/to/signing-materials"
python3 Scripts/package.py --credentials "$gpm_credentials" prepare \
  --ipa "/path/to/Genshin-CN-7.2.0.ipa" \
  --framework "$gpm_work/GenshinPadMode.framework" \
  --output "$gpm_work/signed"
```

如需同时保存签名 IPA，可在打包命令末尾加上 `--archive "$gpm_work/GenshinPadMode-Test.ipa"`。

### 3. 安装到 iPad

连接并解锁 iPad，完成配对后执行以下命令。设备参数使用签名描述文件里的 iPad UDID。

```zsh
python3 Scripts/package.py --credentials "$gpm_credentials" device \
  --device "<iPad UDID>" \
  --app "$gpm_work/signed/plugin/Payload/Yuanshen.app" \
  --launch
```

主屏幕上的测试副本显示为「原神 iPad 测试」，可与 App Store 版并存。

## 游戏内操作

- **键鼠**　进入大世界后移动鼠标控制视角。按住 Option 从中央呼出游戏箭头，松开回到角色视角。按住 Tab 操作轮盘，按 Esc 打开派蒙菜单。菜单中的箭头跟随当前指针位置，地图和活动从角色视角通过快捷键打开时会把箭头放到中央。
- **系统红圈**　在 iPad「设置 → 辅助功能 → 触控」关闭「辅助触控」。多个 F 交互选项或凯瑟琳对话展开时，滚轮可逐项移动高亮。地图传送进入全屏加载后，游戏光标暂时隐藏。
- **图像**　点右下角齿轮打开「iPad 图像设置」。渲染精度可选游戏默认、0.5、0.6、0.7、0.8、0.9、1.0，数字档以当前全屏窗口的原生像素为基准。帧率可选游戏默认、60 帧或 120 帧，实际帧率随渲染精度、设备和场景负载变化。
- **MetalFX 与 UID**　MetalFX Spatial 在通过设备探测后可开启，默认关闭。齿轮的「隐藏 UID」会隐藏画面右下角和派蒙资料卡里的 UID，重启会保留此设置。

## 从源码构建

```zsh
zsh Scripts/test.sh
zsh Scripts/build.sh
```

构建脚本输出 arm64 iPadOS Framework 的路径。可传入输出目录，再将生成的 `GenshinPadMode.framework` 作为打包脚本的 `--framework` 参数。

## 许可证

项目源代码和编译后的插件按 **GPL-3.0-only** 分发。Release 同时提供对应源码和构建、打包脚本。保留早期 GenshinDesktopMode 的 MIT 版权和许可文本。[GPL-3.0](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)

感谢 Paimonia、GenshinDesktopMode 及其贡献者。GenshinPadMode 是独立项目。原神及相关游戏素材的权利归各权利人所有。
