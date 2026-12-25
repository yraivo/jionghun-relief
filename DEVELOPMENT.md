# 《囧魂》补丁开发与复现

项目大致分工：原版 Ruby 脚本仍由 `mkxp-z` 执行，`bridge/` 负责把人物、事件和战斗状态实时同步给 Godot，`godot/` 负责立体场景搭建与 UI 渲染，`packs/jionghun/` 存放针对《囧魂》地图与图块的立体化规则，`tools/` 则是资源预处理、启动器与打包脚本。

过图优化方面，当玩家靠近地图出口时，补丁会根据当前事件页预测下一张图并提前预载（最多预载 1 张）；至于实际进哪张图、落点坐标在哪，依然完全由 `mkxp-z` 跑出来的原版逻辑说了算。

## 从源码运行开发环境

1. 本地装好 **Godot 4.7.1**、`uv` 和 **Python 3.12 (x64)**，并把 `godot_console.exe` 加进系统 `PATH`。
2. 在仓库目录外准备一份已解包的原版游戏目录，确保里面有 `Game.ini`、`Data`、`Graphics`、`Audio` 以及 `Fonts/NotoSansSC-VF.ttf`。开发用的 `Runtime/` 目录需放好 `mkxp-z.exe`、`mkxp.json`、`x64-msvcrt-ruby310.dll`、`zlib1.dll`、`GMGSx.sf2`、`scripts` 和 `stdlib`。
3. 把这套游戏目录的绝对路径写进 `local/game_dir.txt`（UTF-8 编码）；也可以通过环境变量 `JIONGHUN_DIR` 或启动参数 `--game-dir` 临时指定。
4. 先跑一遍材质生成（共 276 对 PBR 材质），再启动游戏：

```powershell
uv run tools/build_pbr_materials.py --workers 2
```

跑完后双击 `play.cmd` 走正常标题流程，或者双击 `demo.cmd` 直接进漫游调试。开发入口会优先读取 `Data/Scripts.rxdata.original`（没有则回退到 `Game.ini` 配置）；正式发行入口则只认校验通过的原版 `Game.rgssad`，打包发行版时也不需要提前生成材质。

## 手柄与过图预载耗时测试

```powershell
uv run tests/demo_controls.py
uv run tests/demo_controls.py --portal-timing
uv run tests/demo_controls.py --portal-cold
```

- 第一条用来测手柄输入映射，输出报告在 `out/renders/demo/`。
- 后两条用来测过图加载耗时：测试会自动把角色放在木屋北出口前一格，等 1.6 秒后往上走触发原版事件切进“树林南”。其中 `--portal-cold` 仅关闭出口预测预载（地图导出、材质和系统文件缓存仍保留）。
- 跑完后对比 `out/renders/portal/` 和 `out/renders/portal-cold/` 下的 `portal_timing.json`，就能看到预载命中率、主线程挂载耗时、最大帧间隔和黑幕时长（从第一帧黑幕绘制完成算到新场景完全淡入完毕，不含走到触发格的时间；横向对比时请确保用的是同一个 Godot 构建版本）。

## 全量画面验收

改过地形、光影或镜头后，把每个能站的位置都拍一遍，再和上一版逐张比：

```powershell
uv run tools/coverage.py shoot --out out/coverage/new --workers 4
uv run tools/coverage.py shoot --exits --out out/coverage/new_exits --workers 4
uv run tools/coverage.py compare out/coverage/old out/coverage/new --out out/coverage/cmp
```

- 第一条拍 274 张立体地图上的 2394 个站位，第二条拍 478 个出口。`--state dusk` 或 `--state night` 换时段，`--maps 14 58` 只拍指定地图。默认存 JPEG，要逐像素比较时加 `--png`。
- `compare` 会列出主角或道路比以前更难看见的站位。数字只用来指路，好不好看还得打开图看。树叶、水面和云影每次都在动，改了光影后几乎每张都会算作“有变化”。
- `uv run tools/event_states.py --out out/states` 不启动游戏就能翻事件页，检查机关、门和桥切换后的样子。先加 `--scan` 列清单，再用 `--maps` 指定地图。每次要换一个新的输出目录。

照片只能证明静态画面，还要在真游戏里过一遍：

```powershell
uv run tests/live_tour.py
uv run tests/demo_controls.py --resume
uv run tests/robust.py
```

- `live_tour.py` 让原版游戏依次传送到每张立体地图，记录换图时间，以及有没有掉回 2D。
- `--resume` 检查最小化、切走再切回来后按键和帧率是否恢复。
- `robust.py` 检查断线、坏数据和存档写到一半时的处理。

这些检查会开游戏窗口。边干活边测时在前面加 `python tests/quiet.py 日志文件`，窗口会开在一个看不见的独立桌面上，不弹出来，也不抢焦点，例如：

```powershell
python tests/quiet.py out/tour.log uv run tests/live_tour.py
```

## 打包 Windows 发行版与自动化冒烟验证

构建发行包需要本机装有 Windows .NET Framework 4.x 的 C# 编译器、Windows 10 SDK、运行时配套许可文件，以及 Godot 4.7.1 官方导出模板（把模板包里的 `templates/windows_release_x86_64.exe` 提取保存为 `local/build/godot.exe`）。

```powershell
uv run --python 3.12 tools/third_party.py
uv run --python 3.12 tools/build_release.py
```

`third_party.py` 会按 [依赖清单](tools/dependencies.json) 拉取并校验还没缓存的上游依赖；`build_release.py` 会校验 Godot 导出模板与本地运行时的哈希，换上发行版用的 GeneralUser GS 音色库并打包（每次构建名不能重名）：
- `out/builds/`：中间构建目录
- `out/release/`：最终给玩家的 ZIP 包及 `.sha256` 校验文件
- `out/sources/`：按开源协议要求配套打包的运行时源码附件及校验文件（发 Release 时和玩家包一起上传，补丁源码由 GitHub 按标签自动附带，标签要打在 `app/build.json` 记录的提交上）

**发包前冒烟自检：** 把打出来的干净玩家包解压到一个空目录，在解压目录里跑下面的命令（把原版路径换成你本机的实际路径）：

```powershell
$p = Start-Process -FilePath '.\囧魂.exe' -ArgumentList '--verify "D:\Games\Original\Game.rgssad"' -PassThru -Wait
$p.ExitCode
```

返回码为 `0` 即通过。也可以把 `--verify` 依次换成 `--verify-opening`、`--verify-menu`、`--verify-battle`（固定开局）和 `--verify-warp` 跑专项检查；自检走独立测试档，不会污染正常存档，截图和报告输出在 `app/out/renders/`。

跑完首次自检后，回到仓库根目录再跑一遍探针脚本，确认存档隔离、重启读档和 MIDI 音频输出一切正常（注意：最终对外发布时，只分发 `out/release/` 里刚打出来的干净 ZIP，别把跑过自检的目录发出去）：

```powershell
uv run --python 3.12 tests/release_probe.py "解压后的补丁目录"
```

## 原版文件校验

启动器会检查原版目录中的 `Game.rgssad` 及同级的 `Audio` 文件夹。当前支持的归档大小为 73,386,283 字节，SHA-256 为 `1cd17def930e199d27b7c513aa7f9b5e4c3f8888a7813cb9013f868e6a28e0b6`。

在原版目录中运行以下命令即可核对。

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath .\Game.rgssad
```
