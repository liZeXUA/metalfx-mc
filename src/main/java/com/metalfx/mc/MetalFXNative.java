package com.metalfx.mc;

import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;

public final class MetalFXNative {
    private static volatile boolean loaded = false;
    private static volatile boolean loadAttempted = false;

    public static synchronized boolean ensureLoaded() {
        if (loadAttempted) return loaded;
        loadAttempted = true;

        String os = System.getProperty("os.name", "").toLowerCase();
        if (!os.contains("mac")) {
            MetalFXMod.LOGGER.info("[MetalFX-MC] Non-macOS platform ({}), native MetalFX disabled.", os);
            return false;
        }

        try {
            String resourcePath = "/natives/macos-arm64/libmetalfx_mc.dylib";
            try (InputStream in = MetalFXNative.class.getResourceAsStream(resourcePath)) {
                if (in == null) {
                    MetalFXMod.LOGGER.error("[MetalFX-MC] Missing native library resource: {}", resourcePath);
                    return false;
                }
                Path tempLib = Files.createTempFile("libmetalfx_mc_", ".dylib");
                tempLib.toFile().deleteOnExit();
                Files.copy(in, tempLib, StandardCopyOption.REPLACE_EXISTING);
                System.load(tempLib.toAbsolutePath().toString());
                loaded = true;
                MetalFXMod.LOGGER.info("[MetalFX-MC] Loaded native MetalFX bridge: {}", tempLib);
            }
        } catch (Throwable t) {
            MetalFXMod.LOGGER.error("[MetalFX-MC] Failed to load native MetalFX library", t);
            loaded = false;
        }
        return loaded;
    }

    public static boolean isLoaded() {
        return loaded;
    }

    public static native boolean nativeInit(long mtlDevicePtr, long mtlQueuePtr, long mtlSharedEventPtr);
    public static native void nativeShutdown();
    public static native int nativeGetCapabilities();
    public static native String nativeGetDeviceName();

    public static native boolean nativeConfigureSurface(long caMetalLayerPtr, int width, int height, boolean vsync);

    public static native boolean nativeUpscaleWorld(
            long vkWorldColorTexPtr,
            long vkWorldDepthTexPtr,
            long vkMainColorTexPtr,
            int inW, int inH,
            int outW, int outH,
            int upscaleMode,
            boolean needMotionForFG,
            float jitterX, float jitterY,
            boolean resetHistory,
            float[] invCurrVP,
            float[] prevVP,
            float deltaCamX, float deltaCamY, float deltaCamZ,
            long waitEventValue,
            long signalEventValue
    );

    public static native boolean nativePresentFrame(
            long vkMainColorTexPtr,
            boolean worldRenderedThisFrame,
            boolean frameGenEnabled,
            boolean resetHistory,
            float jitterX, float jitterY,
            float nearPlane, float farPlane,
            float fovDeg, float aspectRatio,
            long waitEventValue
    );

    public static native float nativeGetRealFps();
    public static native float nativeGetPresentedFps();
    public static native boolean nativeWasLastFrameInterpolated();
}
