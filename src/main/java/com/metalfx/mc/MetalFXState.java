package com.metalfx.mc;

import org.joml.Matrix4f;
import org.joml.Vector3d;

public final class MetalFXState {
    private static final int HALTON_LENGTH = 16;

    // Camera matrices (camera-relative: origin = camera pos for high precision far from world origin)
    private static final Matrix4f currUnjitteredProj = new Matrix4f();
    private static final Matrix4f currViewRot = new Matrix4f();
    private static final Matrix4f currVP = new Matrix4f();
    private static final Matrix4f invCurrVP = new Matrix4f();
    private static final Matrix4f prevVP = new Matrix4f();

    private static final float[] invCurrVPArr = new float[16];
    private static final float[] prevVPArr = new float[16];

    private static final Vector3d currCamPos = new Vector3d();
    private static final Vector3d prevCamPos = new Vector3d();
    private static float deltaCamX, deltaCamY, deltaCamZ;

    private static boolean hasPrevCamera = false;
    private static boolean resetHistoryRequested = true;
    private static boolean worldRenderedThisFrame = false;

    private static long frameCounter = 0;
    private static float jitterX = 0.0f;
    private static float jitterY = 0.0f;

    private static int lastInW = 0, lastInH = 0;
    private static int lastOutW = 0, lastOutH = 0;

    private static float nearPlane = 0.05f;
    private static float farPlane = 256.0f;
    private static float fovDeg = 70.0f;
    private static float aspectRatio = 16.0f / 9.0f;

    private static float halton(int index, int base) {
        float f = 1.0f;
        float r = 0.0f;
        int i = index;
        while (i > 0) {
            f /= base;
            r += f * (i % base);
            i /= base;
        }
        return r;
    }

    public static void requestHistoryReset() {
        resetHistoryRequested = true;
    }

    public static void beginFrame() {
        worldRenderedThisFrame = false;
    }

    public static void setWorldDimensions(int inW, int inH, int outW, int outH) {
        if (inW != lastInW || inH != lastInH || outW != lastOutW || outH != lastOutH) {
            lastInW = inW;
            lastInH = inH;
            lastOutW = outW;
            lastOutH = outH;
            resetHistoryRequested = true;
        }
        if (outH > 0) {
            aspectRatio = (float) outW / (float) outH;
        }
    }

    public static void computeNextJitter() {
        frameCounter++;
        if (MetalFXConfig.isJitterEnabled()) {
            int idx = (int) (frameCounter % HALTON_LENGTH) + 1;
            jitterX = halton(idx, 2) - 0.5f;
            jitterY = halton(idx, 3) - 0.5f;
        } else {
            jitterX = 0.0f;
            jitterY = 0.0f;
        }
    }

    public static void recordCamera(
            Matrix4f unjitteredProjection,
            Matrix4f viewRotation,
            double camX, double camY, double camZ,
            float farDist
    ) {
        currUnjitteredProj.set(unjitteredProjection);
        currViewRot.set(viewRotation);

        // Extract approximate FOV from m11 (= 1 / tan(fov/2))
        float m11 = Math.abs(unjitteredProjection.m11());
        if (m11 > 0.01f) {
            fovDeg = (float) Math.toDegrees(2.0 * Math.atan(1.0 / m11));
        }
        nearPlane = 0.05f;
        farPlane = Math.max(16.0f, farDist);

        // Compute currVP = currUnjitteredProj * currViewRot
        currVP.set(currUnjitteredProj).mul(currViewRot);
        invCurrVP.set(currVP).invert();

        if (!hasPrevCamera) {
            prevVP.set(currVP);
            prevCamPos.set(camX, camY, camZ);
            deltaCamX = deltaCamY = deltaCamZ = 0.0f;
            resetHistoryRequested = true;
        } else {
            double dx = camX - prevCamPos.x;
            double dy = camY - prevCamPos.y;
            double dz = camZ - prevCamPos.z;
            // Detect teleports / dimension cuts (> 16 blocks in a single frame)
            if (dx * dx + dy * dy + dz * dz > 256.0) {
                resetHistoryRequested = true;
                deltaCamX = deltaCamY = deltaCamZ = 0.0f;
            } else {
                deltaCamX = (float) dx;
                deltaCamY = (float) dy;
                deltaCamZ = (float) dz;
            }
        }
        currCamPos.set(camX, camY, camZ);

        invCurrVP.get(invCurrVPArr);
        prevVP.get(prevVPArr);
    }

    public static void finishWorldFrame() {
        worldRenderedThisFrame = true;
    }

    public static void endFrameAndCommitCameraHistory() {
        if (worldRenderedThisFrame) {
            prevVP.set(currVP);
            prevCamPos.set(currCamPos);
            hasPrevCamera = true;
            resetHistoryRequested = false;
        } else {
            hasPrevCamera = false;
            resetHistoryRequested = true;
        }
    }

    public static float[] getInvCurrVP() { return invCurrVPArr; }
    public static float[] getPrevVP() { return prevVPArr; }
    public static float getDeltaCamX() { return deltaCamX; }
    public static float getDeltaCamY() { return deltaCamY; }
    public static float getDeltaCamZ() { return deltaCamZ; }
    public static float getJitterX() { return jitterX; }
    public static float getJitterY() { return jitterY; }
    public static boolean shouldResetHistory() { return resetHistoryRequested || !hasPrevCamera; }
    public static boolean wasWorldRenderedThisFrame() { return worldRenderedThisFrame; }
    public static int getLastInW() { return lastInW; }
    public static int getLastInH() { return lastInH; }
    public static int getLastOutW() { return lastOutW; }
    public static int getLastOutH() { return lastOutH; }
    public static float getNearPlane() { return nearPlane; }
    public static float getFarPlane() { return farPlane; }
    public static float getFovDeg() { return fovDeg; }
    public static float getAspectRatio() { return aspectRatio; }
}
