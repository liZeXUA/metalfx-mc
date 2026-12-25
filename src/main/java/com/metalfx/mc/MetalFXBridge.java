package com.metalfx.mc;

import com.metalfx.mc.mixin.FrontendGpuDeviceAccessor;
import com.mojang.blaze3d.pipeline.RenderTarget;
import com.mojang.blaze3d.systems.RenderSystem;
import com.mojang.renderpearl.api.commands.CommandEncoder;
import com.mojang.renderpearl.api.device.GpuDevice;
import com.mojang.renderpearl.api.textures.GpuTexture;
import com.mojang.renderpearl.backend.vulkan.VulkanCommandEncoder;
import com.mojang.renderpearl.backend.vulkan.VulkanDevice;
import com.mojang.renderpearl.backend.vulkan.VulkanGpuTexture;
import com.mojang.renderpearl.frontend.FrontendCommandEncoder;
import com.mojang.renderpearl.frontend.FrontendGpuDevice;
import org.lwjgl.system.MemoryStack;
import org.lwjgl.vulkan.EXTMetalObjects;
import org.lwjgl.vulkan.KHRSynchronization2;
import org.lwjgl.vulkan.VK12;
import org.lwjgl.vulkan.VkDevice;
import org.lwjgl.vulkan.VkExportMetalCommandQueueInfoEXT;
import org.lwjgl.vulkan.VkExportMetalDeviceInfoEXT;
import org.lwjgl.vulkan.VkExportMetalObjectCreateInfoEXT;
import org.lwjgl.vulkan.VkExportMetalObjectsInfoEXT;
import org.lwjgl.vulkan.VkExportMetalSharedEventInfoEXT;
import org.lwjgl.vulkan.VkExportMetalTextureInfoEXT;
import org.lwjgl.vulkan.VkSemaphoreCreateInfo;
import org.lwjgl.vulkan.VkSemaphoreTypeCreateInfo;

import java.nio.LongBuffer;
import java.util.Map;
import java.util.WeakHashMap;

public final class MetalFXBridge {
    private static volatile boolean initialized = false;
    private static VulkanDevice vulkanDevice = null;
    private static VkDevice vkDevice = null;

    private static long mtlDevicePtr = 0L;
    private static long mtlQueuePtr = 0L;
    private static long vkTimelineSemaphore = 0L;
    private static long mtlSharedEventPtr = 0L;
    private static long syncCounter = 0L;

    private static int capabilities = 0;
    private static String gpuName = "Unknown";

    // Weak identity-keyed caches avoid stale mappings if MoltenVK/VMA recycles VkImage handles
    private static final Map<VulkanGpuTexture, Long> colorTextureExportCache = new WeakHashMap<>();
    private static final Map<VulkanGpuTexture, Long> depthTextureExportCache = new WeakHashMap<>();

    public static synchronized void tryInitialize(VulkanDevice device) {
        if (initialized) return;
        if (!MetalFXNative.ensureLoaded()) {
            return;
        }

        try {
            VkDevice vkd = device.vkDevice();
            if (!vkd.getCapabilities().VK_EXT_metal_objects) {
                MetalFXMod.LOGGER.warn("[MetalFX-MC] VK_EXT_metal_objects not enabled on VkDevice; MetalFX disabled.");
                return;
            }

            try (MemoryStack stack = MemoryStack.stackPush()) {
                // 1. Create a timeline VkSemaphore with MTLSharedEvent export
                VkExportMetalObjectCreateInfoEXT exportSemCI = VkExportMetalObjectCreateInfoEXT.calloc(stack)
                        .sType$Default()
                        .exportObjectType(EXTMetalObjects.VK_EXPORT_METAL_OBJECT_TYPE_METAL_SHARED_EVENT_BIT_EXT);

                VkSemaphoreTypeCreateInfo semTypeCI = VkSemaphoreTypeCreateInfo.calloc(stack)
                        .sType$Default()
                        .pNext(exportSemCI.address())
                        .semaphoreType(VK12.VK_SEMAPHORE_TYPE_TIMELINE)
                        .initialValue(0L);

                VkSemaphoreCreateInfo semCI = VkSemaphoreCreateInfo.calloc(stack)
                        .sType$Default()
                        .pNext(semTypeCI.address());

                LongBuffer pSem = stack.callocLong(1);
                int res = VK12.vkCreateSemaphore(vkd, semCI, null, pSem);
                if (res != VK12.VK_SUCCESS) {
                    MetalFXMod.LOGGER.error("[MetalFX-MC] Failed to create timeline semaphore (err={})", res);
                    return;
                }
                vkTimelineSemaphore = pSem.get(0);

                // 2. Export MTLDevice, MTLCommandQueue, and MTLSharedEvent in one call
                VkExportMetalSharedEventInfoEXT eventInfo = VkExportMetalSharedEventInfoEXT.calloc(stack)
                        .sType$Default()
                        .semaphore(vkTimelineSemaphore);

                VkExportMetalCommandQueueInfoEXT queueInfo = VkExportMetalCommandQueueInfoEXT.calloc(stack)
                        .sType$Default()
                        .pNext(eventInfo.address())
                        .queue(device.graphicsQueue().vkQueue());

                VkExportMetalDeviceInfoEXT devInfo = VkExportMetalDeviceInfoEXT.calloc(stack)
                        .sType$Default()
                        .pNext(queueInfo.address());

                VkExportMetalObjectsInfoEXT exportInfo = VkExportMetalObjectsInfoEXT.calloc(stack)
                        .sType$Default()
                        .pNext(devInfo.address());

                EXTMetalObjects.vkExportMetalObjectsEXT(vkd, exportInfo);

                mtlDevicePtr = devInfo.mtlDevice();
                mtlQueuePtr = queueInfo.mtlCommandQueue();
                mtlSharedEventPtr = eventInfo.mtlSharedEvent();

                if (mtlDevicePtr == 0L || mtlQueuePtr == 0L) {
                    MetalFXMod.LOGGER.error("[MetalFX-MC] Failed to export MTLDevice/MTLCommandQueue via VK_EXT_metal_objects");
                    return;
                }
            }

            if (!MetalFXNative.nativeInit(mtlDevicePtr, mtlQueuePtr, mtlSharedEventPtr)) {
                MetalFXMod.LOGGER.error("[MetalFX-MC] nativeInit failed");
                return;
            }

            vulkanDevice = device;
            vkDevice = vkd;
            syncCounter = 0L;
            capabilities = MetalFXNative.nativeGetCapabilities();
            gpuName = MetalFXNative.nativeGetDeviceName();
            initialized = true;

            MetalFXMod.LOGGER.info("[MetalFX-MC] Bridge READY on '{}' | Spatial={} Temporal={} FrameGen={} SharedEvent={}",
                    gpuName,
                    hasSpatial(), hasTemporal(), hasFrameGen(),
                    mtlSharedEventPtr != 0L);
        } catch (Throwable t) {
            MetalFXMod.LOGGER.error("[MetalFX-MC] Exception during MetalFXBridge init", t);
        }
    }

    public static synchronized void shutdown() {
        if (!initialized) return;
        initialized = false;
        colorTextureExportCache.clear();
        depthTextureExportCache.clear();
        try {
            MetalFXNative.nativeShutdown();
        } catch (Throwable ignored) {}
        if (vkDevice != null && vkTimelineSemaphore != 0L) {
            try {
                VK12.vkDestroySemaphore(vkDevice, vkTimelineSemaphore, null);
            } catch (Throwable ignored) {}
        }
        vkTimelineSemaphore = 0L;
        mtlDevicePtr = 0L;
        mtlQueuePtr = 0L;
        mtlSharedEventPtr = 0L;
        vkDevice = null;
        vulkanDevice = null;
    }

    public static boolean isReady() {
        return initialized;
    }

    public static boolean hasSpatial() { return (capabilities & 1) != 0; }
    public static boolean hasTemporal() { return (capabilities & 2) != 0; }
    public static boolean hasFrameGen() { return (capabilities & 4) != 0; }
    public static String getGpuName() { return gpuName; }

    public static long exportTexture(GpuTexture gpuTexture, boolean isDepth) {
        if (!initialized || vkDevice == null || !(gpuTexture instanceof VulkanGpuTexture vkTex) || vkTex.isClosed()) {
            return 0L;
        }
        long vkImage = vkTex.vkImage();
        if (vkImage == 0L) return 0L;

        Map<VulkanGpuTexture, Long> cache = isDepth ? depthTextureExportCache : colorTextureExportCache;
        Long cached = cache.get(vkTex);
        if (cached != null) {
            return cached;
        }

        try (MemoryStack stack = MemoryStack.stackPush()) {
            VkExportMetalTextureInfoEXT texInfo = VkExportMetalTextureInfoEXT.calloc(stack)
                    .sType$Default()
                    .image(vkImage)
                    .plane(isDepth ? VK12.VK_IMAGE_ASPECT_DEPTH_BIT : VK12.VK_IMAGE_ASPECT_COLOR_BIT);

            VkExportMetalObjectsInfoEXT exportInfo = VkExportMetalObjectsInfoEXT.calloc(stack)
                    .sType$Default()
                    .pNext(texInfo.address());

            EXTMetalObjects.vkExportMetalObjectsEXT(vkDevice, exportInfo);
            long mtlTex = texInfo.mtlTexture();
            if (mtlTex != 0L) {
                cache.put(vkTex, mtlTex);
            }
            return mtlTex;
        }
    }

    public static void invalidateTextureCache() {
        colorTextureExportCache.clear();
        depthTextureExportCache.clear();
    }

    public static VulkanCommandEncoder getVulkanCommandEncoder() {
        GpuDevice dev = RenderSystem.getDevice();
        if (dev == null) return null;
        CommandEncoder enc = dev.createCommandEncoder();
        if (enc instanceof FrontendCommandEncoder fce && fce.backend() instanceof VulkanCommandEncoder vce) {
            return vce;
        }
        if (enc instanceof VulkanCommandEncoder vce) {
            return vce;
        }
        return null;
    }

    public static VulkanDevice getVulkanDevice() {
        if (vulkanDevice != null) return vulkanDevice;
        GpuDevice dev = RenderSystem.getDevice();
        if (dev instanceof FrontendGpuDevice fgd) {
            var backend = ((FrontendGpuDeviceAccessor) fgd).metalfx$getBackend();
            if (backend instanceof VulkanDevice vd) {
                return vd;
            }
        }
        return null;
    }

    /**
     * Submits pending Vulkan world rendering with timeline signal, runs MetalFX upscaling
     * writing full-res world into mainTarget.colorTexture, and inserts GPU wait before GUI rendering.
     */
    public static void upscaleWorld(RenderTarget worldTarget, RenderTarget mainTarget) {
        if (!initialized || worldTarget == null || mainTarget == null) return;
        VulkanCommandEncoder vce = getVulkanCommandEncoder();
        if (vce == null) return;

        GpuTexture worldColor = worldTarget.getColorTexture();
        GpuTexture worldDepth = worldTarget.getDepthTexture();
        GpuTexture mainColor = mainTarget.getColorTexture();
        if (worldColor == null || mainColor == null) return;

        long worldColorMtl = exportTexture(worldColor, false);
        long worldDepthMtl = (worldDepth != null) ? exportTexture(worldDepth, true) : 0L;
        long mainColorMtl = exportTexture(mainColor, false);
        if (worldColorMtl == 0L || mainColorMtl == 0L) return;

        long waitVal = 0L;
        long signalVal = 0L;
        if (vkTimelineSemaphore != 0L && mtlSharedEventPtr != 0L) {
            waitVal = ++syncCounter;
            vce.signalSemaphore(vkTimelineSemaphore, waitVal, KHRSynchronization2.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT_KHR);
            vce.submit();
            signalVal = ++syncCounter;
        } else {
            vce.submit();
        }

        MetalFXNative.nativeUpscaleWorld(
                worldColorMtl,
                worldDepthMtl,
                mainColorMtl,
                worldTarget.width, worldTarget.height,
                mainTarget.width, mainTarget.height,
                MetalFXConfig.getUpscaleMode(),
                MetalFXConfig.isFrameGenEnabled(),
                MetalFXState.getJitterX(),
                MetalFXState.getJitterY(),
                MetalFXState.shouldResetHistory(),
                MetalFXState.getInvCurrVP(),
                MetalFXState.getPrevVP(),
                MetalFXState.getDeltaCamX(),
                MetalFXState.getDeltaCamY(),
                MetalFXState.getDeltaCamZ(),
                waitVal,
                signalVal
        );

        if (vkTimelineSemaphore != 0L && mtlSharedEventPtr != 0L && signalVal > 0L) {
            vce.waitSemaphore(vkTimelineSemaphore, signalVal, KHRSynchronization2.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT_KHR);
        }
    }

    /**
     * Prepares timeline signal for final frame presentation (after GuiRenderer).
     * Returns the timeline value Metal should wait on before reading the composited texture.
     */
    public static long preparePresentSync(VulkanCommandEncoder vce) {
        if (vkTimelineSemaphore == 0L || mtlSharedEventPtr == 0L || vce == null) {
            return 0L;
        }
        long waitVal = ++syncCounter;
        vce.signalSemaphore(vkTimelineSemaphore, waitVal, KHRSynchronization2.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT_KHR);
        return waitVal;
    }
}
