#include "OceanDrivePalm.h"

struct TraceVertex { float3 position, normal; };

kernel void pose_trace_palms(const device TraceVertex *rest [[buffer(0)]],
                             device TraceVertex *posed [[buffer(1)]],
                             const device PalmPart *parts [[buffer(2)]],
                             constant float4 &wind [[buffer(3)]],
                             uint i [[thread_position_in_grid]]) {
    TraceVertex source = rest[i];
    PalmPart part = parts[i];
    float3 normal = part.inverseHeight < 0 ? source.normal : posePalm(source.position, source.normal, part, wind);
    posed[i] = {source.position, normal};
}

#include "OceanDriveRain.h"
#include "OceanDriveConstants.h"

// OceanDriveTrace.swift supplies the scene inputs. PathTracer runs this after glyph resolve.
kernel void trace_ocean_overlay(texture2d<float, access::read_write> cells [[texture(0)]],
                               texture2d<float, access::read> attributes [[texture(1)]],
                               texture2d<uint, access::read> tags [[texture(2)]],
                               texture2d<float, access::read> spotlightIrradiance [[texture(3)]],
                               constant uint4 &weather [[buffer(0)]],
                               constant float4 *births [[buffer(1)]],
                               constant uint4 &traffic [[buffer(2)]],
                               constant uint2 &splash [[buffer(3)]],
                               constant uint &atlasFlag [[buffer(GRID_EXPLICIT_GLYPH_BUFFER)]],
                               uint2 p [[thread_position_in_grid]]) {
    if (any(p >= uint2(cells.get_width(), cells.get_height()))) return;
    uint tag = tags.read(p).x;
    uint finish = tag & 255;
    if (finish == OCEAN_NEON) return;
    float night = as_type<float>(traffic.y);
    bool vehicleLift = night > 0.0f && (tag >> 8) >= traffic.x;
    bool rain = weather.w && finish != OCEAN_WINDOW;
    bool splashOnRoad = splash.y && finish == 2u && !is_null_texture(spotlightIrradiance);
    if (!vehicleLift && !rain && !splashOnRoad) return;
    float4 displayed = cells.read(p);
    if (vehicleLift) {
        // Lift vehicle strokes in the night palette without feeding color back into the tracer.
        bool glass = finish == 4u;
        float3 lift = glass ? float3(0.06f, 0.08f, 0.11f) : float3(0.14f, 0.18f, 0.24f);
        displayed.rgb = packRGB(displayed.rgb * (1.0f + 0.35f * night) + night * lift);
        uint glyph = uint(round(displayed.a * 255.0f)) + 32;
        if (night > 0.5f && !glass && (glyph == '.' || glyph == ':' || glyph == '-'))
            displayed.a = float('=' - 32) / 255.0f;
    }
    Cell cell = {' ', displayed.rgb};
    bool splashed = false;
    if (splashOnRoad) {
        uint age = oceanSplashAge(p, weather.x, splash);
        if (age < 5) {
            float3 irradiance = spotlightIrradiance.read(p).rgb;
            float peak = max(irradiance.r, max(irradiance.g, irradiance.b));
            float3 beam = irradiance * (as_type<float>(traffic.w) / (1.0f + peak));
            splashed = addOceanSplash(beam, age, cell.color, cell.glyph);
        }
    }
    if (rain) {
        bool allowDistant = finish == 0 || finish == 2u;
        if (finish == 2u && !traffic.z && !splashed) {
            float4 surface = attributes.read(p);
            cell.color = surface.rgb * surface.w;
        }
        splashed = addOceanRain(p, weather.xyz, weather.w, births, allowDistant, cell.color, cell.glyph) || splashed;
    }
    if (splashed) {
        cells.write(float4(packRGB(cell.color), glyphIndex(cell.glyph, atlasFlag)), p);
        return;
    }
    if (vehicleLift) cells.write(displayed, p);
}
