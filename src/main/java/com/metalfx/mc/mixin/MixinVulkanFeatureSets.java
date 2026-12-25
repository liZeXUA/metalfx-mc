package com.metalfx.mc.mixin;

import com.mojang.renderpearl.backend.vulkan.VulkanFeatureSets;
import com.mojang.renderpearl.backend.vulkan.init.FeatureSet;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Unique;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

import java.util.Set;

@Mixin(VulkanFeatureSets.class)
public final class MixinVulkanFeatureSets {
    @Unique
    private static final FeatureSet METALFX_INTEROP_FEATURESET = new FeatureSet(
            "MetalFX Interop",
            Set.of("VK_EXT_metal_objects"),
            Set.of()
    );

    @Inject(method = "optionalFeatureSets", at = @At("RETURN"))
    private static void metalfx$addMetalObjectsExtension(CallbackInfoReturnable<Set<FeatureSet>> cir) {
        Set<FeatureSet> sets = cir.getReturnValue();
        if (sets != null) {
            sets.add(METALFX_INTEROP_FEATURESET);
        }
    }
}
