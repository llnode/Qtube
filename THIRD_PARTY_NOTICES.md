# 第三方声明

- Qtube 使用 [YourPipe](https://github.com/Ember5843/YourPipe) 提供的 HarmonyOS arm64 libmpv 构建。构建脚本从固定上游提交获取依赖。上游来源、校验值及许可证见 [NOTICE](entry/src/main/cpp/third_party/mpv/NOTICE) 与 [COPYING](entry/src/main/cpp/third_party/mpv/COPYING)。mpv C API 头文件保留其原有许可声明。
- 设置中的外观、语言和关于图标来自 [Lucide](https://lucide.dev/)，许可见 [Lucide LICENSE](licenses/lucide.txt)。
- YouTube 和 YouTube Premium 字标归各自权利人所有，适用其各自的权利和许可。

## 0.6.99 播放器源码状态

Qtube 的播放器桥接代码在 [entry/src/main/cpp](entry/src/main/cpp)。HAP 所带的 libmpv 来自 [YourPipe 0.7.2 的固定提交](https://github.com/Ember5843/YourPipe/tree/9316fac18d0797bb4b9159fdfef3dd5fa42e4e28/libmpv_napi)，其中公开了 YourPipe 的桥接代码、头文件、许可证和二进制。

该二进制内嵌版本为 `mpv v0.41.0-dev-g48c985526-dirty` 和 `FFmpeg n8.0-1-g1349506`。[YourPipe 的构建说明](https://github.com/Ember5843/YourPipe/blob/9316fac18d0797bb4b9159fdfef3dd5fa42e4e28/libmpv_napi/AGENTS.md#4-native-binary-pipeline-out-of-tree-in-wsl)记录了 WSL 构建流程和播放器补丁的用途。可查阅 [HarmonyOS 构建脚本](https://github.com/mpv-ohos/libmpv-ohos-build)、[mpv 分支](https://github.com/ErBWs/mpv)和 [FFmpeg 分支](https://code.ffmpeg.org/ErBWs/FFmpeg)。这个发布版本对应的完整源码树和本地补丁目前尚未找到。
