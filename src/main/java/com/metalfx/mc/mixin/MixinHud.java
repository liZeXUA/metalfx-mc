package com.metalfx.mc.mixin;

import com.metalfx.mc.MetalFXBridge;
import com.metalfx.mc.MetalFXConfig;
import com.metalfx.mc.MetalFXNative;
import com.metalfx.mc.MetalFXState;
import net.minecraft.client.Minecraft;
import net.minecraft.client.gui.GuiGraphicsExtractor;
import net.minecraft.client.gui.Hud;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Mixin(Hud.class)
public final class MixinHud {
    @Shadow @Final
    private Minecraft minecraft;

    @Shadow
    private boolean isHidden;

    @Inject(method = "extractRenderState", at = @At("TAIL"))
    private void metalfx$renderOverlay(GuiGraphicsExtractor graphics, CallbackInfo ci) {
        if (this.isHidden || !MetalFXConfig.isHudVisible() || !MetalFXBridge.isReady()) {
            return;
        }
        if (this.minecraft.font == null) {
            return;
        }

        int inW = MetalFXState.getLastInW();
        int inH = MetalFXState.getLastInH();
        int outW = MetalFXState.getLastOutW();
        int outH = MetalFXState.getLastOutH();
        int pct = Math.round(MetalFXConfig.getRenderScale() * 100.0f);

        String line1 = String.format("MetalFX [%s %d%%] %dx%d -> %dx%d | FG: %s",
                MetalFXConfig.getUpscaleModeName(), pct,
                inW, inH, outW, outH,
                MetalFXConfig.isFrameGenEnabled()
                        ? (MetalFXNative.nativeWasLastFrameInterpolated() ? "ON (2x)" : "ON (wait)")
                        : "OFF");

        float realFps = MetalFXNative.nativeGetRealFps();
        float dispFps = MetalFXNative.nativeGetPresentedFps();
        String line2 = String.format("Render: %.0f FPS -> Display: %.0f FPS  [F6:Mode F7:Scale F8:FG F9:HUD]",
                realFps, dispFps);

        int w = Math.max(this.minecraft.font.width(line1), this.minecraft.font.width(line2)) + 8;
        int x = 6;
        int y = 6;
        graphics.fill(x - 3, y - 3, x + w, y + 22, 0x90000000);
        graphics.text(this.minecraft.font, line1, x, y, 0xFF7CF7C4, true);
        graphics.text(this.minecraft.font, line2, x, y + 11, 0xFFE6EEF8, true);
    }
}
