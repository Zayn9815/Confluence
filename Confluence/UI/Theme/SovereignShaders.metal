#include <metal_stdlib>
using namespace metal;

/// Subtle volumetric Obsidian Sovereign atmospheric shader for iOS 17+ SwiftUI `.colorEffect(...)`.
/// Renders pitch obsidian (#040507) with a warm champagne-gold upper-right horizon halo,
/// subtle emerald/gold center bloom behind the holographic globe, and delicate cosmic starlight.
[[ stitchable ]] half4 sovereignAurora(
    float2 position,
    half4 currentColor,
    float2 size,
    float time,
    float isLight
) {
    float2 safeSize = max(size, float2(1.0, 1.0));
    float2 uv = position / safeSize;

    // Light Mode ("Ivory Institutional"): warm editorial parchment with ultra-subtle champagne bloom
    if (isLight > 0.5) {
        half3 baseTop = half3(0.969h, 0.957h, 0.925h);    // #F7F4EC
        half3 baseBot = half3(0.937h, 0.918h, 0.878h);    // #EFEAE0
        half3 col = mix(baseTop, baseBot, half(clamp(uv.y, 0.0, 1.0)));

        float2 goldCenter = float2(0.82, 0.08);
        float dGold = length((uv - goldCenter) * float2(1.0, 1.6));
        float goldBloom = exp(-dGold * dGold * 5.0) * 0.06;
        col += half3(0.85h, 0.68h, 0.30h) * half(goldBloom);
        return half4(col, 1.0h);
    }

    // Dark Mode ("Obsidian Sovereign"): #040507 pitch obsidian base
    half3 col = half3(0.0157h, 0.0196h, 0.0275h);

    // Slow gentle drift (imperceptible battery impact; time can be 0 when Reduce Motion is ON)
    float drift = sin(time * 0.25) * 0.015;

    // 1. Upper-right golden planetary horizon glow
    float2 horizonCenter = float2(0.84 + drift, 0.05);
    float2 hDelta = (uv - horizonCenter) * float2(1.0, 1.85);
    float dHorizon = length(hDelta);
    float horizonHalo = exp(-dHorizon * dHorizon * 4.2) * 0.24;
    float horizonRim = exp(-pow(abs(dHorizon - 0.34), 2.0) * 260.0) * 0.20 * (1.0 - smoothstep(0.0, 0.32, uv.y));
    col += half3(0.902h, 0.745h, 0.408h) * half(horizonHalo + horizonRim);

    // 2. Hero center globe emerald-gold holographic aura
    float2 globeCenter = float2(0.50, 0.28);
    float2 gDelta = (uv - globeCenter) * float2(1.2, 2.0);
    float dGlobe = length(gDelta);
    float emeraldAura = exp(-dGlobe * dGlobe * 5.8) * 0.12;
    float goldCore = exp(-dGlobe * dGlobe * 16.0) * 0.14;
    col += half3(0.063h, 0.898h, 0.608h) * half(emeraldAura);
    col += half3(0.961h, 0.839h, 0.557h) * half(goldCore);

    // 3. Lower-center ambient warm champagne glow behind floating dock
    float2 dockCenter = float2(0.50 - drift, 0.96);
    float2 dDelta = (uv - dockCenter) * float2(1.1, 2.4);
    float dDock = length(dDelta);
    float dockGlow = exp(-dDock * dDock * 4.5) * 0.15;
    col += half3(0.902h, 0.745h, 0.408h) * half(dockGlow);

    // 4. Subtle vignette to keep cards razor-crisp
    float vig = 1.0 - smoothstep(0.45, 1.15, length(uv - float2(0.5, 0.5)));
    col *= half(0.82 + 0.18 * vig);

    return half4(clamp(col, half3(0.0h), half3(1.0h)), 1.0h);
}
