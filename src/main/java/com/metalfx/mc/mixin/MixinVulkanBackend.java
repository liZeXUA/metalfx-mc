package com.metalfx.mc.mixin;

import com.metalfx.mc.MetalFXBridge;
import com.mojang.renderpearl.backend.vulkan.VulkanBackend;
import org.lwjgl.sdl.SDLVideo;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.ModifyArg;

@Mixin(VulkanBackend.class)
public final class MixinVulkanBackend {
    @ModifyArg(
            method = "createWindow",
            at = @At(
                    value = "INVOKE",
                    target = "Lorg/lwjgl/sdl/SDLVideo;SDL_CreateWindow(Ljava/lang/CharSequence;IIJ)J"
            ),
            index = 3
    )
    private long metalfx$useMetalWindowFlag(long flags) {
        if (MetalFXBridge.isReady()) {
            // SDL3 treats SDL_WINDOW_VULKAN and SDL_WINDOW_METAL as mutually exclusive.
            // Since MetalFXGpuSurface uses SDL_Metal_CreateView + CAMetalLayer directly, switch cleanly.
            return (flags & ~SDLVideo.SDL_WINDOW_VULKAN) | SDLVideo.SDL_WINDOW_METAL;
        }
        return flags;
    }
}
