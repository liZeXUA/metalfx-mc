package com.metalfx.mc;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import net.fabricmc.loader.api.FabricLoader;

import java.nio.file.Files;
import java.nio.file.Path;

public final class MetalFXConfig {
    public static final int MODE_OFF = 0;
    public static final int MODE_SPATIAL = 1;
    public static final int MODE_TEMPORAL = 2;

    private static final float[] SCALE_PRESETS = { 0.40f, 0.50f, 0.58f, 0.67f, 0.75f, 1.00f };
    private static final String[] SCALE_NAMES  = {
            "Ultra Perf (40%)",
            "Performance (50%)",
            "Balanced (58%)",
            "Quality (67%)",
            "Ultra Quality (75%)",
            "Native (100%)"
    };

    private static final Gson GSON = new GsonBuilder().setPrettyPrinting().create();

    private static int upscaleMode = MODE_TEMPORAL;
    private static int scaleIndex = 2; // 0.67 (Quality)
    private static boolean frameGenEnabled = true;
    private static boolean jitterEnabled = true;
    private static boolean hudVisible = true;

    private static final class Data {
        int upscaleMode = MODE_TEMPORAL;
        int scaleIndex = 2;
        boolean frameGenEnabled = true;
        boolean jitterEnabled = true;
        boolean hudVisible = true;
    }

    private static Path configPath() {
        return FabricLoader.getInstance().getConfigDir().resolve("metalfx-mc.json");
    }

    public static void load() {
        try {
            Path path = configPath();
            if (Files.exists(path)) {
                Data d = GSON.fromJson(Files.readString(path), Data.class);
                if (d != null) {
                    upscaleMode = Math.max(0, Math.min(2, d.upscaleMode));
                    scaleIndex = Math.max(0, Math.min(SCALE_PRESETS.length - 1, d.scaleIndex));
                    frameGenEnabled = d.frameGenEnabled;
                    jitterEnabled = d.jitterEnabled;
                    hudVisible = d.hudVisible;
                }
            } else {
                save();
            }
        } catch (Exception e) {
            MetalFXMod.LOGGER.warn("[MetalFX-MC] Failed to load config: {}", e.getMessage());
        }
    }

    public static void save() {
        try {
            Data d = new Data();
            d.upscaleMode = upscaleMode;
            d.scaleIndex = scaleIndex;
            d.frameGenEnabled = frameGenEnabled;
            d.jitterEnabled = jitterEnabled;
            d.hudVisible = hudVisible;
            Path path = configPath();
            Files.createDirectories(path.getParent());
            Files.writeString(path, GSON.toJson(d));
        } catch (Exception e) {
            MetalFXMod.LOGGER.warn("[MetalFX-MC] Failed to save config: {}", e.getMessage());
        }
    }

    public static int getUpscaleMode() {
        return upscaleMode;
    }

    public static String getUpscaleModeName() {
        return switch (upscaleMode) {
            case MODE_SPATIAL -> "Spatial";
            case MODE_TEMPORAL -> "Temporal";
            default -> "Off";
        };
    }

    public static void cycleUpscaleMode() {
        upscaleMode = (upscaleMode + 1) % 3;
        MetalFXState.requestHistoryReset();
        save();
    }

    public static float getRenderScale() {
        if (upscaleMode == MODE_OFF) {
            return 1.0f;
        }
        return SCALE_PRESETS[scaleIndex];
    }

    public static String getScalePresetName() {
        if (upscaleMode == MODE_OFF) {
            return "Native (100%)";
        }
        return SCALE_NAMES[scaleIndex];
    }

    public static void cycleScalePreset() {
        scaleIndex = (scaleIndex + 1) % SCALE_PRESETS.length;
        MetalFXState.requestHistoryReset();
        save();
    }

    public static boolean isFrameGenEnabled() {
        return frameGenEnabled;
    }

    public static void toggleFrameGen() {
        frameGenEnabled = !frameGenEnabled;
        MetalFXState.requestHistoryReset();
        save();
    }

    public static boolean isJitterEnabled() {
        return jitterEnabled && upscaleMode == MODE_TEMPORAL;
    }

    public static boolean getJitterRawSetting() {
        return jitterEnabled;
    }

    public static void toggleJitter() {
        jitterEnabled = !jitterEnabled;
        MetalFXState.requestHistoryReset();
        save();
    }

    public static boolean isHudVisible() {
        return hudVisible;
    }

    public static void toggleHudVisible() {
        hudVisible = !hudVisible;
        save();
    }

    public static boolean needsWorldScalingOrCapture() {
        return upscaleMode != MODE_OFF || frameGenEnabled;
    }
}
