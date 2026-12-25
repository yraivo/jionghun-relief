# 《囧魂》非官方立体画面补丁

**v0.1.2 测试版 · Windows 10 / 11 (x64)**

基于 `mkxp-z` 和 `Godot` 的《囧魂》立体画面补丁。沿用原作剧情和游戏逻辑，直接读取本机原版资源，将 RMXP 的 2D 地图实时渲染为带光影、景深和自由镜头的三维场景，菜单和战斗界面也做了相应适配。场景和角色沿用原版像素贴图，无 AI 重绘。

![木屋外实机对比，左为原版 2D，右为立体画面](https://raw.githubusercontent.com/yraivo/jionghun-relief/main/docs/preview.jpg)

## 使用方法

补丁不含游戏本体，请自行准备原版《囧魂》（可参考 [66RPG 原发布帖](https://rpg.blue/thread-165831-1-1.html)）。请保留 `Game.rgssad` 同目录下完整的 `Audio` 文件夹。

1. 在 [Releases](https://github.com/yraivo/jionghun-relief/releases) 下载以 `-win64.zip` 结尾的玩家包，解压到独立目录，**不要覆盖原版游戏目录**。
2. 双击下列入口之一，首次运行时按提示选择原版目录下的 `Game.rgssad`。
   - **`囧魂.exe`** 进入标题画面，玩剧情、读档。
   - **`漫游.cmd`** 直接到木屋外看风景，可自由切换地图。

> `囧魂.exe` 未签名，[Windows SmartScreen](https://learn.microsoft.com/windows/apps/package-and-deploy/smartscreen-reputation) 可能会提示风险。请先核对下载来源和发布页上的 SHA-256。
>
> 首次启动会在本地生成材质，后续直接读取缓存。显卡需支持 Vulkan 或 DX12（Godot Forward+）。

## 常用快捷键

| 功能 | 键鼠 | 手柄（Xbox 布局） |
| --- | --- | --- |
| 移动 / 确认 / 菜单 | `WASD` 或方向键 / `Z` 或 `Enter` / `X` 或 `Esc` | 左摇杆 / `A` / `B` 或 `Start` |
| **切换 2D 原版 / 3D 立体画面** | `F3` | `Back` |
| 旋转镜头 / 缩放距离 | `Q` `E` 或按住右键拖动 / 滚轮 | 右摇杆左右 / 上下 |
| 切换预设视角 / 镜头回正 | `C` 或中键 / `R` | `LT` / `RT` |
| **切换白昼 / 黄昏 / 夜晚** | `N` 或 `Tab` | 按下左摇杆（`L3`） |
| 倍速切换（1× 至 2.5×） | `F4` 循环，`[` `]` 微调，按住 `\` 临时加速 | 按下右摇杆（`R3`） |
| 显示相邻房间 / 拾取提示 | `H` / `V` | — |
| **地图跳转面板** | `F6` | `Back + Start` |
| 漫游时切换上一张 / 下一张地图 | 在 `F6` 面板选图 | `LB` / `RB` |

> ⚠️ **跳图前请先存档。** 剧情档与漫游档分开保存在 `%APPDATA%\JionghunRelief`，不会自动读取原版旧档。只打开 `F6` 面板不影响存档。**一旦跳图、开启穿墙或漫游，或按 `F7` 中止卡住的事件，本次运行就会切到漫游档。** 想继续主线，请重启 `囧魂.exe` 读档。

## 已知问题与反馈

目前为早期测试版，尚未验证完整通关。骰子棋等小游戏保留 2D 画面。部分场景可能有遮挡、穿模或比例问题，**找不到门或楼梯时按 `F3` 切回 2D 画面对照即可**。

如果启动时提示部分音频无法播放，补丁会在下次启动时自动重试。Windows N 版用户可安装[媒体功能包](https://support.microsoft.com/windows/experience/platform-variants/media-feature-pack-for-windows-n)后重启电脑。

[提交 Issue](https://github.com/yraivo/jionghun-relief/issues) 时请附上**地图编号**和**同一位置按 `F3` 前后的对比截图**。若启动崩溃，可附上 `app/` 及 `app/out/runtime/` 下的 `.log` 日志，记得隐去个人路径。

> **请勿转发运行后的补丁目录。** 首次运行后，`app/cache/` 等目录会生成包含原作素材的本地缓存。分享补丁请使用 Release 的原始压缩包。

## 致谢与许可

感谢 [四块二茶会](https://store.steampowered.com/developer/42teaparty?l=schinese) 及所有《囧魂》创作者。

补丁自写代码采用 [GPL-3.0-only](LICENSE) 开源。原作脚本、美术与音乐版权归原作者所有。第三方运行时、字体及音色库声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

[开发与构建说明](https://github.com/yraivo/jionghun-relief/blob/main/DEVELOPMENT.md)
