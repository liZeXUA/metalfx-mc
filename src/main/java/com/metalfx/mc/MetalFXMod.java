package com.metalfx.mc;

import net.fabricmc.api.ClientModInitializer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

public final class MetalFXMod implements ClientModInitializer {
    public static final String MOD_ID = "metalfx-mc";
    public static final Logger LOGGER = LoggerFactory.getLogger("MetalFX-MC");

    @Override
    public void onInitializeClient() {
        MetalFXConfig.load();
        LOGGER.info("[MetalFX-MC] Client initialized. Mode={}, Scale={}%, FrameGen={}, HUD={}",
                MetalFXConfig.getUpscaleModeName(),
                Math.round(MetalFXConfig.getRenderScale() * 100.0f),
                MetalFXConfig.isFrameGenEnabled(),
                MetalFXConfig.isHudVisible());
        LOGGER.info("[MetalFX-MC] Hotkeys: F6=Upscaler Mode | F7=Render Scale | F8=Frame Interpolation | F9=Toggle HUD");
    }
}
