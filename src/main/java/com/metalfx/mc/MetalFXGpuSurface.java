package com.metalfx.mc;

import com.mojang.renderpearl.api.device.GpuSurface;
import com.mojang.renderpearl.api.device.SurfaceException;
import com.mojang.renderpearl.api.textures.GpuTextureView;
import com.mojang.renderpearl.backend.api.CommandEncoderBackend;
import com.mojang.renderpearl.backend.api.GpuSurfaceBackend;
import com.mojang.renderpearl.backend.vulkan.VulkanCommandEncoder;
import com.mojang.renderpearl.backend.vulkan.VulkanDevice;
import org.lwjgl.sdl.SDLMetal;

import java.util.Collection;
import java.util.List;

/**
 * Native CAMetalLayer presentation backend replacing MoltenVK's VkSwapchainKHR.
 * Enables zero-copy MetalFX Frame Interpolation with asynchronous double-frame pacing
 * (presentDrawable + presentDrawable:afterMinimumDuration:) on Apple Silicon.
 */
public final class MetalFXGpuSurface implements GpuSurfaceBackend {
    private static final List<GpuSurface.PresentMode> SUPPORTED_MODES = List.of(
            GpuSurface.PresentMode.FIFO,
            GpuSurface.PresentMode.IMMEDIATE
    );

    private final long sdlMetalView;
    private final long caMetalLayerPtr;

    private long pendingMainColorMtl = 0L;
    private long pendingWaitEventValue = 0L;
    private boolean closed = false;

    public MetalFXGpuSurface(VulkanDevice device, long sdlWindowHandle) {
        this.sdlMetalView = SDLMetal.SDL_Metal_CreateView(sdlWindowHandle);
        if (this.sdlMetalView == 0L) {
            throw new IllegalStateException("SDL_Metal_CreateView returned null for window " + sdlWindowHandle);
        }
        this.caMetalLayerPtr = SDLMetal.SDL_Metal_GetLayer(this.sdlMetalView);
        if (this.caMetalLayerPtr == 0L) {
            SDLMetal.SDL_Metal_DestroyView(this.sdlMetalView);
            throw new IllegalStateException("SDL_Metal_GetLayer returned null");
        }
        MetalFXMod.LOGGER.info("[MetalFX-MC] Created native CAMetalLayer surface (view={}, layer={})",
                Long.toHexString(sdlMetalView), Long.toHexString(caMetalLayerPtr));
    }

    @Override
    public boolean isDXGI() {
        return false;
    }

    @Override
    public Collection<GpuSurface.PresentMode> supportedPresentModes() {
        return SUPPORTED_MODES;
    }

    @Override
    public void configure(GpuSurface.Configuration config) throws SurfaceException {
        if (closed) return;
        boolean vsync = (config.presentMode() == GpuSurface.PresentMode.FIFO
                || config.presentMode() == GpuSurface.PresentMode.FIFO_RELAXED);
        boolean ok = MetalFXNative.nativeConfigureSurface(caMetalLayerPtr, config.width(), config.height(), vsync);
        if (!ok) {
            throw new SurfaceException("Failed to configure CAMetalLayer " + config.width() + "x" + config.height());
        }
        MetalFXBridge.invalidateTextureCache();
        MetalFXState.requestHistoryReset();
    }

    @Override
    public boolean isSuboptimal() {
        return false;
    }

    @Override
    public void acquireNextTexture() throws SurfaceException {
        // Drawable acquisition is performed lazily inside nativePresentFrame
        // so we never stall the render thread early or exhaust the 3-drawable pool.
        pendingMainColorMtl = 0L;
        pendingWaitEventValue = 0L;
    }

    @Override
    public void blitFromTexture(CommandEncoderBackend encoder, GpuTextureView textureView) {
        if (closed || textureView == null) return;
        pendingMainColorMtl = MetalFXBridge.exportTexture(textureView.texture(), false);
        if (encoder instanceof VulkanCommandEncoder vce) {
            // Signal timeline semaphore right before Minecraft calls encoder.submit()
            pendingWaitEventValue = MetalFXBridge.preparePresentSync(vce);
        }
    }

    @Override
    public void present() {
        if (closed) return;
        if (pendingMainColorMtl != 0L) {
            MetalFXNative.nativePresentFrame(
                    pendingMainColorMtl,
                    MetalFXState.wasWorldRenderedThisFrame(),
                    MetalFXConfig.isFrameGenEnabled(),
                    MetalFXState.shouldResetHistory(),
                    MetalFXState.getJitterX(),
                    MetalFXState.getJitterY(),
                    MetalFXState.getNearPlane(),
                    MetalFXState.getFarPlane(),
                    MetalFXState.getFovDeg(),
                    MetalFXState.getAspectRatio(),
                    pendingWaitEventValue
            );
        }
        MetalFXState.endFrameAndCommitCameraHistory();
        pendingMainColorMtl = 0L;
        pendingWaitEventValue = 0L;
    }

    @Override
    public void close() {
        if (closed) return;
        closed = true;
        if (sdlMetalView != 0L) {
            SDLMetal.SDL_Metal_DestroyView(sdlMetalView);
        }
    }
}
