package com.metalfx.mc.mixin;

import com.metalfx.mc.MetalFXBridge;
import com.metalfx.mc.MetalFXConfig;
import com.metalfx.mc.MetalFXMod;
import com.metalfx.mc.MetalFXState;
import com.mojang.blaze3d.pipeline.MainTarget;
import com.mojang.blaze3d.pipeline.RenderTarget;
import com.mojang.blaze3d.pipeline.TextureTarget;
import com.mojang.renderpearl.api.GpuFormat;
import net.minecraft.client.renderer.GameRenderer;
import net.minecraft.client.renderer.state.GameRenderState;
import net.minecraft.client.renderer.state.level.CameraRenderState;
import org.joml.Matrix4f;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Mutable;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.Unique;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.ModifyArg;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

import java.lang.reflect.Field;

@Mixin(value = GameRenderer.class, priority = 900)
public final class MixinGameRenderer {
    @Unique
    private static int metalfx$nextIrisTargetVersion = 100_000_000;
    @Unique
    private static boolean metalfx$irisFieldsResolved = false;
    @Unique
    private static Field metalfx$irisDepthVerField = null;
    @Unique
    private static Field metalfx$irisColorVerField = null;

    @Unique
    private static void metalfx$assignUniqueIrisVersion(RenderTarget target) {
        if (target == null) return;
        if (!metalfx$irisFieldsResolved) {
            metalfx$irisFieldsResolved = true;
            for (Field f : RenderTarget.class.getDeclaredFields()) {
                if (f.getType() == int.class) {
                    String n = f.getName();
                    if (n.contains("depthBufferVersion")) {
                        f.setAccessible(true);
                        metalfx$irisDepthVerField = f;
                    } else if (n.contains("colorBufferVersion")) {
                        f.setAccessible(true);
                        metalfx$irisColorVerField = f;
                    }
                }
            }
            MetalFXMod.LOGGER.info("[MetalFX-MC] Resolved Iris RenderTarget fields: depth={}, color={}",
                    metalfx$irisDepthVerField != null ? metalfx$irisDepthVerField.getName() : "none",
                    metalfx$irisColorVerField != null ? metalfx$irisColorVerField.getName() : "none");
        }
        int ver = ++metalfx$nextIrisTargetVersion;
        try {
            if (metalfx$irisDepthVerField != null) {
                metalfx$irisDepthVerField.setInt(target, ver);
            }
            if (metalfx$irisColorVerField != null) {
                metalfx$irisColorVerField.setInt(target, ver);
            }
        } catch (Throwable t) {
            MetalFXMod.LOGGER.warn("[MetalFX-MC] Failed to update Iris RenderTarget version", t);
        }
    }
    @Shadow @Final
    private GameRenderState gameRenderState;

    @Shadow @Mutable @Final
    private RenderTarget mainRenderTarget;

    @Shadow @Mutable @Final
    private RenderTarget hud3DTarget;

    @Unique
    private RenderTarget metalfx$worldTarget;

    @Unique
    private RenderTarget metalfx$worldHud3DTarget;

    @Unique
    private RenderTarget metalfx$savedMainTarget;

    @Unique
    private RenderTarget metalfx$savedHud3DTarget;

    @Unique
    private boolean metalfx$swappedThisFrame = false;

    @Inject(method = "render", at = @At("HEAD"))
    private void metalfx$onRenderStart(CallbackInfo ci) {
        MetalFXState.beginFrame();
    }

    @Inject(
            method = "render",
            at = @At(
                    value = "INVOKE",
                    target = "Lnet/minecraft/client/renderer/GameRenderer;renderLevel()V"
            )
    )
    private void metalfx$beforeRenderLevel(CallbackInfo ci) {
        metalfx$swappedThisFrame = false;
        if (!MetalFXBridge.isReady() || !MetalFXConfig.needsWorldScalingOrCapture()) {
            return;
        }

        int outW = this.mainRenderTarget.width;
        int outH = this.mainRenderTarget.height;
        if (outW < 32 || outH < 32) {
            return;
        }

        float scale = MetalFXConfig.getRenderScale();
        int inW = Math.max(64, Math.min(outW, Math.round(outW * scale) & ~1));
        int inH = Math.max(64, Math.min(outH, Math.round(outH * scale) & ~1));

        MetalFXState.setWorldDimensions(inW, inH, outW, outH);
        MetalFXState.computeNextJitter();

        if (metalfx$worldTarget == null) {
            metalfx$worldTarget = new MainTarget(inW, inH);
            metalfx$assignUniqueIrisVersion(metalfx$worldTarget);
            metalfx$worldHud3DTarget = new TextureTarget("metalfx_hud_3d_depth", inW, inH, null, GpuFormat.D32_FLOAT);
            MetalFXBridge.invalidateTextureCache();
        } else if (metalfx$worldTarget.width != inW || metalfx$worldTarget.height != inH) {
            metalfx$worldTarget.resize(inW, inH);
            metalfx$assignUniqueIrisVersion(metalfx$worldTarget);
            metalfx$worldHud3DTarget.resize(inW, inH);
            MetalFXBridge.invalidateTextureCache();
        }

        metalfx$savedMainTarget = this.mainRenderTarget;
        metalfx$savedHud3DTarget = this.hud3DTarget;
        this.mainRenderTarget = metalfx$worldTarget;
        this.hud3DTarget = metalfx$worldHud3DTarget;
        metalfx$swappedThisFrame = true;
    }

    @ModifyArg(
            method = "renderLevel",
            at = @At(
                    value = "INVOKE",
                    target = "Lnet/minecraft/client/renderer/ProjectionMatrixBuffer;getBuffer(Lorg/joml/Matrix4f;)Lcom/mojang/renderpearl/api/buffers/GpuBufferSlice;"
            ),
            index = 0
    )
    private Matrix4f metalfx$captureAndJitterProjection(Matrix4f projection) {
        if (!metalfx$swappedThisFrame) {
            return projection;
        }
        CameraRenderState cam = this.gameRenderState.levelRenderState.cameraRenderState;
        MetalFXState.recordCamera(
                projection,
                cam.viewRotationMatrix,
                cam.pos.x, cam.pos.y, cam.pos.z,
                cam.depthFar
        );

        if (MetalFXConfig.isJitterEnabled()) {
            int inW = MetalFXState.getLastInW();
            int inH = MetalFXState.getLastInH();
            if (inW > 0 && inH > 0) {
                float jx = MetalFXState.getJitterX();
                float jy = MetalFXState.getJitterY();
                // Apple MetalFX subpixel jitter convention for column-major right-handed projection
                projection.m20(projection.m20() + (-2.0f * jx) / (float) inW);
                projection.m21(projection.m21() + ( 2.0f * jy) / (float) inH);
            }
        }
        return projection;
    }

    @Inject(
            method = "render",
            at = @At(
                    value = "INVOKE",
                    target = "Lnet/minecraft/client/renderer/GameRenderer;applyPostEffects()V",
                    shift = At.Shift.AFTER
            )
    )
    private void metalfx$afterWorldAndPostEffects(CallbackInfo ci) {
        if (!metalfx$swappedThisFrame) {
            return;
        }
        this.mainRenderTarget = metalfx$savedMainTarget;
        this.hud3DTarget = metalfx$savedHud3DTarget;
        metalfx$swappedThisFrame = false;

        MetalFXBridge.upscaleWorld(metalfx$worldTarget, this.mainRenderTarget);
        MetalFXState.finishWorldFrame();
    }

    @Inject(method = "resize", at = @At("TAIL"))
    private void metalfx$onResize(int width, int height, CallbackInfo ci) {
        MetalFXBridge.invalidateTextureCache();
        MetalFXState.requestHistoryReset();
    }

    @Inject(method = "close", at = @At("HEAD"))
    private void metalfx$onClose(CallbackInfo ci) {
        if (metalfx$worldTarget != null) {
            metalfx$worldTarget.destroyBuffers();
            metalfx$worldTarget = null;
        }
        if (metalfx$worldHud3DTarget != null) {
            metalfx$worldHud3DTarget.destroyBuffers();
            metalfx$worldHud3DTarget = null;
        }
    }
}
