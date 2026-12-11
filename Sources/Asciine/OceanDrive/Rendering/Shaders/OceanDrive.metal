#include "ASCIISky.h"
#include "RasterDepth.h"
#include "OceanDriveConstants.h"

#include "OceanDrivePalm.h"
#include "OceanDriveRain.h"
#include "OceanDriveRoadLighting.h"

struct OceanDriveRasterLighting {
    float4 sunDirectionAndStrength;
    float4 sunColorAndWindows;
    float4 moonDirectionAndStrength;
    float4 moonColorAndNeon;
    float4 ambientColorAndVehicleLamps;
    float4 emissionExtra;
};
static_assert(sizeof(OceanDriveRasterLighting) == 96, "Match the Swift raster lighting layout");

static inline float4 shadeRasterSurface(float3 normal, bool twoSided, float3 pigment,
                                        constant OceanDriveRasterLighting &lighting) {
    float sunCos = dot(normal, lighting.sunDirectionAndStrength.xyz);
    float sunDiff = twoSided ? abs(sunCos) : max(0.0f, sunCos);
    float moonCos = dot(normal, lighting.moonDirectionAndStrength.xyz);
    float moonDiff = twoSided ? abs(moonCos) : max(0.0f, moonCos);
    float3 total = lighting.ambientColorAndVehicleLamps.rgb
        + lighting.sunColorAndWindows.rgb * (lighting.sunDirectionAndStrength.w * sunDiff)
        + lighting.moonColorAndNeon.rgb * (lighting.moonDirectionAndStrength.w * moonDiff);
    float luma = max(0.001f, dot(total, float3(0.2126f, 0.7152f, 0.0722f)));
    return float4(pigment * (total / luma), luma);
}

// paintOrRoom holds a vehicle paint multiplier, street window state index, or -1 for a curb lamp lens.
struct StreetVertex { float3 position, normal; float4 attributes; uint tag; int part; ushort twoSided, headlight; float paintOrRoom; };
struct VehiclePose { float3 origin; float3x3 rotation; };
struct CarDraw { VehiclePose pose; uint owner; float tailIntensity, lampGain; float3 paint; float4 headlightColor; };
struct StreetVaryings {
    float4 position [[position]];
    // OceanDriveRasterInterpolation.swift pairs affine attribute/z interpolation with reciprocal-depth correction.
    float4 attributes [[center_perspective]];
    uint tag [[flat]];
};

vertex StreetVaryings oceanDrive_v2_vertex(uint i [[vertex_id]], constant float4x4 &matrix [[buffer(0)]],
                                        device const StreetVertex *vertices [[buffer(1)]], constant float4 &wind [[buffer(2)]],
                                        constant PalmPart *parts [[buffer(4)]],
                                        constant CarDraw &car [[buffer(5)]],
                                        constant OceanDriveRasterLighting &lighting [[buffer(6)]],
                                        const device uint *windowState [[buffer(9)]],
                                        constant float4 &depth [[buffer(10)]]) {
    StreetVertex v = vertices[i];
    float3 n = v.normal;
    if (v.part >= 0) n = posePalm(v.position, n, parts[v.part], wind);
    if (car.owner != 0) {
        uint finish = v.tag & 255u;
        if (finish == OCEAN_TAIL_LAMP) {
            finish = OCEAN_NEON;
            v.attributes.w = car.tailIntensity;
        } else if (v.headlight) {
            v.attributes.w *= car.lampGain;
            if (car.headlightColor.w > 0) v.attributes.rgb = car.headlightColor.rgb;
        }
        v.tag = (car.owner << 8) | finish;
        if (v.paintOrRoom > 0) v.attributes.rgb = car.paint * v.paintOrRoom;
        v.position = car.pose.origin + car.pose.rotation * v.position;
        n = car.pose.rotation * v.normal;
    }
    uint finish = v.tag & 255u;
    if (finish == OCEAN_CANOPY_LAMP && v.paintOrRoom < 0 && lighting.emissionExtra.y > 0) {
        finish = OCEAN_GLASS;
        v.tag = (v.tag & ~255u) | finish;
        v.attributes.rgb *= lighting.emissionExtra.y;
    }
    if (finish == OCEAN_NEON) {
        v.attributes.w *= car.owner ? lighting.ambientColorAndVehicleLamps.w : lighting.moonColorAndNeon.w;
    } else if (finish == OCEAN_CANOPY_LAMP) {
        v.tag = (v.tag & ~255u) | OCEAN_NEON;
        v.attributes.w = lighting.emissionExtra.x;
    } else if (finish == OCEAN_WINDOW) {
        uint room = uint(v.paintOrRoom);
        if (!(windowState[room / 32u] & (1u << (room % 32u)))) {
            v.tag = (v.tag & ~255u) | OCEAN_GLASS;
            v.attributes = shadeRasterSurface(n, false, v.attributes.rgb, lighting);
        } else {
            if (room != 0u) v.attributes.rgb = float3(252.0f / 255.0f, 180.0f / 255.0f, 116.0f / 255.0f);
            v.attributes.w = lighting.sunColorAndWindows.w;
        }
    } else {
        v.attributes = shadeRasterSurface(n, v.twoSided != 0, v.attributes.rgb, lighting);
    }
    return {rasterClipPosition(matrix * float4(v.position, 1.0f), depth), v.attributes, v.tag};
}

struct StreetSample {
    float4 attributes [[color(0)]];
    uint tag [[color(1)]];
    float depth [[depth(any)]];
};

fragment StreetSample oceanDrive_v2_fragment(StreetVaryings v [[stage_in]]) {
    // Commit the interpolated attachment value explicitly. Direct hardware writes
    // increased resolve time in matched street renders with the same depth mapping.
    return {v.attributes, v.tag, v.position.z};
}

struct WetFootprint { float4 ellipse; float4 color; };
struct OceanDriveRasterAtmosphere {
    float4 sunDirAndWeight;
    float4 moonDirAndWeight;
    float4 hazeColorAndDensity;
    float4 hazeMaxAndEmissionKeep;
};
static_assert(sizeof(OceanDriveRasterAtmosphere) == 64, "Match the Swift raster atmosphere layout");

// OceanDriveGPU.bindResolve binds the scene inputs. MetalRasterizer binds the grid
// attachments. OceanDriveCPUResolve.swift follows the corresponding CPU resolve.
kernel void oceanDrive_resolve(texture2d<float, access::write> cells [[texture(0)]],
                             texture2d<float, access::write> glow [[texture(1)]],
                             texture2d<float, access::read> attrs [[texture(2)]],
                             texture2d<uint, access::read> tags [[texture(3)]],
                             constant uint4 &weather [[buffer(0)]], constant WetFootprint *lights [[buffer(1)]],
                             constant float &wetness [[buffer(2)]], constant uint &count [[buffer(3)]],
                             constant float4 *births [[buffer(4)]], constant RasterRoadLighting &road [[buffer(5)]],
                             const device SpotLight *spots [[buffer(6)]],
                             constant uint &atlasFlag [[buffer(GRID_EXPLICIT_GLYPH_BUFFER)]],
                             constant uint2 &splash [[buffer(8)]],
                             constant SkyField &sky [[buffer(9)]],
                             constant OceanDriveRasterAtmosphere &atmo [[buffer(10)]],
                             constant float4 &depthParameters [[buffer(11)]],
                             depth2d<float, access::read> depth [[texture(4)]],
                             uint2 p [[thread_position_in_grid]]) {
    if (any(p >= uint2(cells.get_width(), cells.get_height()))) return;
    float4 a = attrs.read(p);
    uint finish = tags.read(p).x & 255u;
    bool emissive = finish == OCEAN_WINDOW || finish == OCEAN_NEON;
    float forwardDepth = finish ? rasterLinearDepth(depth.read(p), depthParameters) : 0.0f;
    float3 worldRay = road.firstRay + float(p.x) * road.stepX + float(p.y) * road.stepY;
    float3 worldPoint = road.eyeAndExposure.xyz + forwardDepth * worldRay;
    float light = a.w;
    if (finish && !emissive && sky.cloudShape.w > 0.001f) {
        float sunT = atmo.sunDirAndWeight.w > 0.001f
            ? skyCloudTransmittance(worldPoint, atmo.sunDirAndWeight.xyz, sky) : 1.0f;
        float moonT = atmo.moonDirAndWeight.w > 0.001f
            ? skyCloudTransmittance(worldPoint, atmo.moonDirAndWeight.xyz, sky) : 1.0f;
        float shadow = 1.0f - (1.0f - sunT) * atmo.sunDirAndWeight.w - (1.0f - moonT) * atmo.moonDirAndWeight.w;
        light *= shadow;
    }
    constexpr char ramp[] = ".:-=+*#%@";
    uchar glyph = ' ';
    float3 color = float3(0);
    if (finish == 0u) {
        Cell skyCell = resolveSkyCell(road.eyeAndExposure.xyz, normalize(worldRay), sky);
        glyph = skyCell.glyph;
        color = skyCell.color;
    } else {
        switch (finish) {
            case 2: glyph = '.'; break;
            case 4: glyph = ':'; break;
            case 5: glyph = '#'; break;
            case 6: glyph = '@'; break;
            case 8: glyph = '='; break;
            default: glyph = ramp[uint(saturate(light) * 8.0f)];
        }
        color = a.rgb * light;
    }
    if (road.lightCount && finish == 2u) {
        float3 reflected = vehicleLightOnRoad(p, forwardDepth, a.rgb, road, spots, road.lightCount);
        color += reflected;
        float peak = max(reflected.r, max(reflected.g, reflected.b));
        glyph = ramp[uint(saturate(peak / 0.85f) * 7)];
    }
    if (wetness > 0 && finish == 2u) {
        float3 reflected(0);
        float ripple = float((p.y * 0x85EBCA6Bu ^ p.y * p.y * 0x27D4EB2Du) >> 24) / 255;
        for (uint i = 0; i < weather.w; ++i) {
            float4 e = lights[i].ellipse;
            float2 d = (float2(p) + 0.5f - e.xy) * e.zw;
            float weight = max(0.0f, 1.0f - dot(d, d));
            if (lights[i].color.w > 0) {
                if (d.y <= -0.22f || d.y >= 1 || (d.y >= 0.15f && ripple <= 0.18f)) continue;
                float across = abs(d.x + (ripple - 0.5f) * 0.65f);
                float band = saturate((0.6f + ripple * 0.75f - across) * 2);
                weight = band * min(1 + d.y / 0.22f, 1 - d.y) * (0.85f + 0.5f * ripple);
            }
            reflected += lights[i].color.rgb * weight;
        }
        float grain = float((p.x * 13u ^ p.y * 83u ^ p.x * p.y) & 7u) / 7.0f;
        color = color * (1 - 0.34f * wetness) + reflected * (wetness * (0.22f + grain * 0.67f));
        if (wetness * max(reflected.r, max(reflected.g, reflected.b)) > 0.13f) glyph = grain > 0.55f ? '=' : '-';
    }
    bool explicitWeather = false;
    if (splash.y && road.headlightCount && finish == 2u) {
        uint age = oceanSplashAge(p, weather.x, splash);
        if (age < 5) {
            float3 beam = vehicleLightOnRoad(p, forwardDepth, float3(1), road, spots, road.headlightCount);
            explicitWeather = addOceanSplash(beam, age, color, glyph);
        }
    }
    if (finish && atmo.hazeColorAndDensity.w > 0.0f && atmo.hazeMaxAndEmissionKeep.x > 0.0f) {
        float worldDist = forwardDepth * length(worldRay);
        float haze = atmo.hazeMaxAndEmissionKeep.x * (1.0f - exp(-atmo.hazeColorAndDensity.w * worldDist));
        float transmit = mix(1.0f - haze, 1.0f, emissive ? atmo.hazeMaxAndEmissionKeep.y : 0.0f);
        color = color * transmit + atmo.hazeColorAndDensity.rgb * haze;
    }
    if (!emissive && count) {
        explicitWeather = addOceanRain(p, weather.xyz, count, births, finish == 0u || finish == 2u, color, glyph)
            || explicitWeather;
    }
    writeGlyph({glyph, color}, p, cells, explicitWeather ? atlasFlag : 0u);
    float weight = emissive ? smoothstep(OCEAN_BLOOM_THRESHOLD, 1.0f, max(color.r, max(color.g, color.b))) : 0.0f;
    glow.write(float4(color * weight, 0), p);
}
