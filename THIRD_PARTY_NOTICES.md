# 第三方声明

- Qtube 使用 [YourPipe](https://github.com/Ember5843/YourPipe) 提供的 HarmonyOS arm64 libmpv 构建。构建脚本从固定上游提交获取依赖。上游来源、校验值及许可证见 [NOTICE](entry/src/main/cpp/third_party/mpv/NOTICE) 与 [COPYING](entry/src/main/cpp/third_party/mpv/COPYING)。mpv C API 头文件保留其原有许可声明。
- 设置中的外观、语言和关于图标来自 [Lucide](https://lucide.dev/)，许可见 [Lucide LICENSE](licenses/lucide.txt)。
- YouTube 和 YouTube Premium 字标归各自权利人所有，适用其各自的权利和许可。

## libmpv 来源和源码状态

Qtube 的播放器桥接代码在 [entry/src/main/cpp](entry/src/main/cpp)。HAP 所带的 libmpv 来自 [YourPipe 0.7.2 的固定提交](https://github.com/Ember5843/YourPipe/tree/9316fac18d0797bb4b9159fdfef3dd5fa42e4e28/libmpv_napi)，其中公开了 YourPipe 的桥接代码、头文件、许可证和二进制。

该二进制内嵌版本为 `mpv v0.41.0-dev-g48c985526-dirty` 和 `FFmpeg n8.0-1-g1349506`。[YourPipe 的构建说明](https://github.com/Ember5843/YourPipe/blob/9316fac18d0797bb4b9159fdfef3dd5fa42e4e28/libmpv_napi/AGENTS.md#4-native-binary-pipeline-out-of-tree-in-wsl)记录了 WSL 构建流程和播放器补丁的用途。可查阅 [HarmonyOS 构建脚本](https://github.com/mpv-ohos/libmpv-ohos-build)、[mpv 分支](https://github.com/ErBWs/mpv)和 [FFmpeg 分支](https://code.ffmpeg.org/ErBWs/FFmpeg)。这个发布版本对应的完整源码树和本地补丁目前尚未找到。

### 二进制核对

从 Qtube 0.6.99 GitHub Release 的 HAP 解出 `libs/arm64-v8a/libqtube_mpv.so`，并用鸿蒙 SDK 的 `llvm-strip --strip-all` 处理 YourPipe 0.7.2 所带库。处理后的文件与 HAP 中的库逐字节一致。0.6.114 HAP 中的播放器库也使用相同的 SHA-256。

| 文件 | SHA-256 |
| --- | --- |
| YourPipe 提供的 `libmpv.so.2` | `6d2ebf1cf4e80df7b8afcaf47338e2efd5448a9a4aae254eb51bf856fcc7adee` |
| Qtube HAP 中的 `libqtube_mpv.so` | `e6d184d3ca7ac04be3b365c70f4c3d1db869d6d4fa800312839650bed3b776a3` |

YourPipe 的[较早一次重编译记录](https://github.com/Ember5843/YourPipe/commit/58d74467bb14f81ed644fed59388392ba65fe4cf)提到 `feat/demux-dash`、源码树 `c8ed44c237` 和 WSL 中的 `scripts/mpv.sh build`。0.7.2 所用二进制随后在 [79384e4](https://github.com/Ember5843/YourPipe/commit/79384e4685647fd63fffea0165531fa481a33226) 更新。核对源码时需取得该次构建实际使用的 mpv 与 FFmpeg 文件、未提交补丁、构建脚本及静态链接依赖的版本与补丁清单。

Qtube 的直播 URL 解析器沿用了 [YourPipe 的本地 JSVM 桥接和 EJS bundle](https://github.com/Ember5843/YourPipe/tree/9316fac18d0797bb4b9159fdfef3dd5fa42e4e28/youtube_core/src/main/cpp)。原始声明保存在 [EJS 第三方声明](entry/src/main/cpp/third_party/live_solver/EJS_THIRD_PARTY_NOTICES.md)。

电视高分辨率播放使用 [YourPipe 固定提交的 SABR 客户端及其依赖](https://github.com/Ember5843/YourPipe/tree/9316fac18d0797bb4b9159fdfef3dd5fa42e4e28/youtube_core)。源文件保留在 [SABR upstream](entry/src/main/ets/player/sabr/upstream)，Qtube 的取流和播放器衔接代码独立保存。
