package com.metalfx.mc.mixin;

import com.metalfx.mc.MetalFXBridge;
import com.metalfx.mc.MetalFXGpuSurface;
import com.metalfx.mc.MetalFXMod;
import com.mojang.renderpearl.backend.api.GpuSurfaceBackend;
import com.mojang.renderpearl.backend.vulkan.VulkanDevice;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

import java.util.function.BooleanSupplier;

@Mixin(VulkanDevice.class)
public final class MixinVulkanDevice {
    @Inject(method = "<init>", at = @At("RETURN"))
    private void metalfx$onDeviceInit(CallbackInfo ci) {
        MetalFXBridge.tryInitialize((VulkanDevice) (Object) this);
    }

    @Inject(method = "createSurface", at = @At("HEAD"), cancellable = true)
    private void metalfx$createMetalSurface(
            long windowHandle,
            BooleanSupplier isFullscreen,
            boolean useDxgi,
            CallbackInfoReturnable<GpuSurfaceBackend> cir
    ) {
        if (!useDxgi && MetalFXBridge.isReady()) {
            try {
                MetalFXGpuSurface surface = new MetalFXGpuSurface((VulkanDevice) (Object) this, windowHandle);
                cir.setReturnValue(surface);
            } catch (Throwable t) {
                MetalFXMod.LOGGER.error("[MetalFX-MC] Failed to create native MetalFXGpuSurface, falling back to VulkanGpuSurface", t);
            }
        }
    }

    @Inject(method = "close", at = @At("HEAD"))
    private void metalfx$onDeviceClose(CallbackInfo ci) {
        MetalFXBridge.shutdown();
    }
}
