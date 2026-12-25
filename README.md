# MetalFX for Minecraft (26.4.1 Vulkan + Iris Shaders)

为 Minecraft Java edition 启用 MetalFX 插帧与超分辨率的 Fabric 模组。
目前仅在26.4.1版本测试，推荐搭配 Sodium 与 Iris 以使用光影并提升性能。

---

## Features

- 40-100%的超分辨率范围
- 高达2x的帧插值
- 可使用光影

---
## 运行要求

- **硬件**: 搭载M系列芯片的Mac
- **系统**: macOS 26.0+ (在Apple M1, macOS 27.3, Metal 4测试)
- **游戏**:
  - Minecraft Java Edition `26.4.1` (必须使用Vulkan / MVK后端)
  - Fabric Loader `>= 0.19.0`
  - Java 25+ (测试使用OpenJDK 27 ARM64)

---

## 快捷键

| Key | Action |
|---|---|
| `F6` | 切换超分辨率模式: `Off` → `Spatial` → `Temporal` |
| `Shift + F6` | 开/关时间投影抖动 (turn off if a shaderpack's built-in TAA conflicts) |
| `F7` | 切换超分辨率比例: `40%` / `50%` / `58%` / `67%` / `75%` / `100%` |
| `F8` | 开关插帧 (`ON` / `OFF`) |
| `F9` | 显示/隐藏 HUD |

配置文件在 `config/metalfx-mc.json`.  

---

## 从源码编译

Requirements:
- Xcode Command Line Tools (`clang++` with macOS 26+ SDK / `MetalFX.framework`)
- OpenJDK 25+ ARM64
- An installed Minecraft `26.4.1-Fabric` instance directory containing `26.4.1-Fabric.jar` and `.minecraft/libraries/`

```bash
# Default assumes ../.minecraft/versions/26.4.1-Fabric
./build.sh

# Or override paths explicitly:
MC_DIR=/path/to/.minecraft JDK_HOME=/path/to/jdk-25 ./build.sh
```

The script compiles `native/metalfx_bridge.mm` into `libmetalfx_mc.dylib`, compiles the Java/Mixin sources, bundles the dylib inside `build/metalfx-mc-0.1.0+mc26.4.1.jar`, and installs it into `$MC_DIR/versions/26.4.1-Fabric/mods/`.
