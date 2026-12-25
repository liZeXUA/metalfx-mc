package com.metalfx.mc.mixin;

import com.metalfx.mc.MetalFXConfig;
import com.mojang.blaze3d.platform.InputConstants;
import net.minecraft.client.KeyboardHandler;
import net.minecraft.client.Minecraft;
import net.minecraft.client.input.KeyEvent;
import net.minecraft.network.chat.Component;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Mixin(KeyboardHandler.class)
public final class MixinKeyboardHandler {
    @Shadow @Final
    private Minecraft minecraft;

    @Inject(method = "keyPress", at = @At("HEAD"), cancellable = true)
    private void metalfx$onKeyPress(long window, int action, KeyEvent keyEvent, CallbackInfo ci) {
        if (action != InputConstants.PRESS || keyEvent.repeat()) {
            return;
        }
        // Only intercept hotkeys when no GUI text screen is open
        if (this.minecraft.gui == null || this.minecraft.gui.screen() != null) {
            return;
        }

        int key = keyEvent.key();
        boolean shift = (keyEvent.modifiers() & 1) != 0;
        String msg = null;
        if (key == InputConstants.KEY_F6 && shift) {
            MetalFXConfig.toggleJitter();
            msg = "MetalFX Temporal Jitter: " + (MetalFXConfig.getJitterRawSetting() ? "ON" : "OFF (Shader TAA friendly)");
        } else if (key == InputConstants.KEY_F6) {
            MetalFXConfig.cycleUpscaleMode();
            msg = "MetalFX Upscaler: " + MetalFXConfig.getUpscaleModeName()
                    + " (" + MetalFXConfig.getScalePresetName() + ")";
        } else if (key == InputConstants.KEY_F7) {
            MetalFXConfig.cycleScalePreset();
            msg = "MetalFX Scale: " + MetalFXConfig.getScalePresetName();
        } else if (key == InputConstants.KEY_F8) {
            MetalFXConfig.toggleFrameGen();
            msg = "MetalFX Frame Interpolation: " + (MetalFXConfig.isFrameGenEnabled() ? "ON" : "OFF");
        } else if (key == InputConstants.KEY_F9) {
            MetalFXConfig.toggleHudVisible();
            msg = "MetalFX HUD: " + (MetalFXConfig.isHudVisible() ? "ON" : "OFF");
        }

        if (msg != null) {
            this.minecraft.gui.hud.setOverlayMessage(Component.literal(msg), false);
            ci.cancel();
        }
    }
}
