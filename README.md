# MetalFX for Minecraft (26.4.1 Vulkan + Iris Shaders)

A macOS Apple Silicon Fabric mod that integrates **Apple MetalFX Spatial/Temporal Upscaling** and **Metal 4 Frame Interpolation (`MTLFXFrameInterpolator`)** directly into **Minecraft Java Edition 26.4.1** running on the official Vulkan (MoltenVK) backend — fully compatible with **Sodium 0.9.4** and **Iris Shaders 1.12.5**.

---

## Features / 功能特性

- **Zero-Copy Vulkan (MoltenVK) ↔ Metal Interop**
  - Enables `VK_EXT_metal_objects` via Minecraft 26.4.1's `VulkanFeatureSets` to export `MTLDevice`, `MTLCommandQueue`, and `MTLTexture` directly from MoltenVK with zero CPU copy.
  - Synchronizes GPU work via an exported Timeline `VkSemaphore` ↔ `MTLSharedEvent` without CPU stalls (`vkQueueWaitIdle`-free).
- **Shader-Friendly Resolution Scaling + Native Full-Res HUD**
  - Renders the 3D world and Iris shader passes (G-Buffer / Composite / Final) at a configurable internal render scale (`40%`–`100%`).
  - Computes camera-relative depth-reprojected motion vectors (`RG16Float`) from Minecraft's Reverse-Z `D32_FLOAT` depth buffer in a Metal Compute Shader, and applies Halton(2, 3) subpixel projection jitter across Vanilla, Sodium, and Iris.
  - Upscales the 3D world via `MTLFXTemporalScaler` or `MTLFXSpatialScaler`, then renders 2D HUD / menus at full native Retina resolution on top.
- **Metal 4 Frame Interpolation (2× Frame Generation)**
  - Uses SDL3 `SDL_Metal_CreateView` + native `CAMetalLayer` presentation with `MTLFXFrameInterpolator` (coupled with `MTLFXTemporalScaler` and `uiTextureComposited = YES` for crisp, ghost-free HUD overlays).
  - Feedback-free VSync / frame pacing that avoids 20 FPS lock-in traps on 60 Hz displays.

---

## Requirements / 运行环境要求

- **Hardware**: Apple Silicon Mac (M1 / M2 / M3 / M4+)
- **OS**: macOS 26.0+ (tested on Apple M1, macOS 27.3, Metal 4)
- **Game Stack**:
  - Minecraft Java Edition `26.4.1` (Vulkan / MoltenVK backend)
  - Fabric Loader `>= 0.19.0`
  - Sodium `0.9.4+mc26.4` & Iris `1.12.5+mc26.4.1` (optional, fully supported)
  - Java 25+ (tested on OpenJDK 27 ARM64)

---

## In-Game Hotkeys / 游戏内快捷键

| Key | Action |
|---|---|
| `F6` | Cycle upscaler mode: `Off` → `Spatial` → `Temporal` |
| `Shift + F6` | Toggle Temporal projection jitter (turn off if a shaderpack's built-in TAA conflicts) |
| `F7` | Cycle render scale: `40%` / `50%` / `58%` / `67%` / `75%` / `100%` |
| `F8` | Toggle MetalFX Frame Interpolation (`ON` / `OFF`) |
| `F9` | Toggle top-left MetalFX status HUD |

Config is persisted at `config/metalfx-mc.json`.  
Tip: Launch with `MTL_HUD_ENABLED=1` to view Apple's native Metal Performance HUD showing true `CAMetalLayer` presented FPS.

---

## Building from Source / 从源码编译

Prerequisites:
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

---

## Project Structure / 项目结构

```text
metalfx-mod/
├── build.sh                          # Native + Java build & install script
├── native/
│   └── metalfx_bridge.mm             # Objective-C++ JNI bridge, Metal compute shaders, MetalFX & CAMetalLayer presenter
└── src/main/
    ├── java/com/metalfx/mc/
    │   ├── MetalFXMod.java           # Fabric client entrypoint
    │   ├── MetalFXConfig.java        # Presets & JSON config persistence
    │   ├── MetalFXState.java         # Camera matrices, Halton jitter & reset detection
    │   ├── MetalFXNative.java        # Dynamic .dylib extraction & JNI bindings
    │   ├── MetalFXBridge.java        # VK_EXT_metal_objects export & MTLSharedEvent sync
    │   ├── MetalFXGpuSurface.java    # Native CAMetalLayer GpuSurfaceBackend
    │   └── mixin/                    # Mixins for VulkanFeatureSets, VulkanBackend, VulkanDevice, GameRenderer, KeyboardHandler, Hud
    └── resources/
        ├── fabric.mod.json
        └── metalfx-mc.mixins.json
```

---

## License

MIT License — see [LICENSE](LICENSE).
