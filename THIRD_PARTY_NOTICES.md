# 囧魂画面补丁 · 第三方组件

补丁从玩家本机读取《囧魂》的美术、地图、脚本和音频。原作资源归各自的权利人所有，补丁的开源许可不适用于这些资源。分享时请使用发布页上的原始压缩包。

## 发行附件

普通玩家只需下载 `-win64.zip`。想核对源码时，发布页上还有这两份。

- `Source code (zip)` 是 GitHub 按版本标签自动打包的补丁源码，对应的提交号见玩家包里的 `app/build.json`。
- `-win64-runtime-sources.zip` 收录 mkxp-z、Ruby 和运行时依赖的上游源码与构建脚本。运行时文件的哈希和来源见 `app/Runtime/SOURCES.txt`，上游归档及 SHA-256 见 `app/licenses/dependencies.json`。

## 组件与许可

- [mkxp-z 2.4.2](https://github.com/mkxp-z/mkxp-z/tree/826929eeb3ebc4b887c011604919217a790770f4) 使用启用 HTTPS 的 Windows 构建，随包附 GPL 第 3 版及版权说明，见 `app/Runtime/LICENSE.mkxp-z-with-https.txt`。预加载包装脚本保留作者的 CC0 声明。构建依据见上游 `windows/Makefile` 和 `.github/workflows/autobuild.yml`。
- 玩家包使用本地留存的 mkxp-z，内嵌版本号为 `2.4.2/826929e`。[上游构建记录](https://github.com/mkxp-z/mkxp-z/actions/runs/28475006907)仍可查阅，但当时的构建产物已无法下载，未能逐字节比对。源码包按 Makefile 指定的版本收集依赖。只指定分支的依赖采用构建日前的快照，可能和当时构建服务器的缓存有差异。
- [Ruby 3.1.3](https://github.com/mkxp-z/ruby/tree/4d85560cf65938d7883a323bf553acad1faf5eae) 及其标准库遵循随附的 Ruby 授权或 BSD 双条款。详见 `app/licenses/ruby-COPYING`、`ruby-BSDL` 和 `ruby-LEGAL`。
- SDL、SDL_image、SDL_ttf、SDL_sound、FreeType、OpenAL Soft、FluidSynth、PhysFS、Ogg、Vorbis、Theora、libpng、pixman、uchardet、OpenSSL 和 zlib 的授权声明分别收在 `app/licenses/`，各自的作者、版本及条款以对应文件为准。
- [GeneralUser GS 2.0.3](https://www.schristiancollins.com/generaluser.php) 由 S. Christian Collins 制作，按其 License v2.0 随软件提供。音色库未改动。授权全文及作者关于采样来源的说明见 `app/licenses/GeneralUser-GS-documentation-LICENSE.txt`。原版 MIDI 文件不随补丁提供。
- [Godot 4.7.1](https://godotengine.org/license/) 的 MIT 许可及组件声明见 `app/godot/LICENSE.Godot.txt`。[Noto Sans SC](https://github.com/notofonts/noto-cjk) 的 SIL OFL 1.1 见 `app/Fonts/LICENSE-OFL-1.1.txt`。
- CPython 3.12 与随附组件见 `app/python/LICENSE.txt`。NumPy、Pillow、pypinyin 和 rubymarshal 的版本、许可及版权信息位于 `app/python/packages/` 内各自的 `.dist-info` 目录。运行时所用 Microsoft Visual C++ 组件归 Microsoft 所有。
