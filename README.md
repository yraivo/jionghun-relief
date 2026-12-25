# 《囧魂》非官方立体画面补丁

**v0.1.2 测试版 · Windows 10 / 11 (x64)**

把《囧魂》的 2D 地图实时渲染成带光影、景深和自由镜头的三维场景。剧情、玩法和像素贴图都来自你本机的原版游戏，无 AI 重绘。

![木屋外实机对比，左为原版 2D，右为立体画面](https://raw.githubusercontent.com/yraivo/jionghun-relief/main/docs/preview.jpg)

## 使用方法

补丁不含游戏本体，请自备原版《囧魂》（见 [66RPG 原发布帖](https://rpg.blue/thread-165831-1-1.html)）。

1. 在 [Releases](https://github.com/yraivo/jionghun-relief/releases/latest) 下载 `-win64.zip`，解压到独立目录，**不要覆盖原版游戏**。
2. 双击 **`囧魂.exe`** 玩剧情，或双击 **`漫游.cmd`** 逛地图。
3. 首次启动时选择原版的 `Game.rgssad`（同目录要有完整的 `Audio` 文件夹），等材质生成完即可。

显卡需支持 Vulkan 或 DX12。程序未签名，Windows 可能会弹出安全提示。

## 快捷键

| 功能 | 键鼠 | 手柄（Xbox） |
| --- | --- | --- |
| 移动 / 确认 / 菜单 | `WASD` / `Z` / `X` | 左摇杆 / `A` / `B` |
| **切换原版 2D 画面** | `F3` | `Back` |
| 旋转 / 缩放镜头 | `Q` `E` / 滚轮 | 右摇杆 |
| 预设视角 / 镜头回正 | `C` / `R` | `LT` / `RT` |
| 白天 / 黄昏 / 夜晚 | `N` | `L3` |
| 倍速 | `F4` | `R3` |
| 相邻房间 / 拾取提示 | `H` / `V` | — |
| **地图跳转** | `F6` | `Back + Start` |

> **跳图前请先存档。** 跳图、穿墙、漫游，或按 `F7` 中止卡住的事件后，本次运行会改用漫游档。想继续主线，请重启后读档。

存档在 `%APPDATA%\JionghunRelief`，不会读取原版旧档。

## 反馈

目前尚未验证完整通关，部分场景会有遮挡或穿模，**找不到路时按 `F3` 对照原版画面**。

[提交 Issue](https://github.com/yraivo/jionghun-relief/issues) 请附地图编号和同一位置按 `F3` 前后的截图。启动崩溃请附 `app/` 和 `app/out/runtime/` 下的 `.log`，记得隐去个人路径。

**请勿转发运行过的补丁目录**，里面有原作素材的缓存。分享请用 Releases 的原始压缩包。

## 许可

感谢[四块二茶会](https://store.steampowered.com/developer/42teaparty?l=schinese)及所有《囧魂》创作者，原作版权归原作者所有。补丁代码采用 [GPL-3.0-only](LICENSE)，第三方组件见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，构建方法见 [DEVELOPMENT.md](https://github.com/yraivo/jionghun-relief/blob/main/DEVELOPMENT.md)。
