/// Returns the length below boundaryY. Distance is the full world-space segment
/// length, and the relative endpoint heights give the fraction below the plane.
static float wetLength(float3 from, float3 to, float distance, float boundaryY) {
    float a = from.y - boundaryY, b = to.y - boundaryY;
    bool wetA = a < 0.0f, wetB = b < 0.0f;
    if (wetA == wetB) return wetA ? distance : 0.0f;
    return distance * (abs(wetA ? a : b) / (abs(a) + abs(b)));
}

static float3 waterTransmittance(float3 from, float3 to, float distance, constant Medium &medium) {
    float3 extinction = usesScattering ? medium.absorption + medium.scattering : medium.absorption;
    return exp(-extinction * wetLength(from, to, distance, medium.boundaryY));
}

static float3 distantTransmittance(float3 from, float3 direction, constant Medium &medium) {
    float d = medium.distantLightDistance;
    return waterTransmittance(from, from + direction * d, d, medium);
}

/// Approximates single scattering along the primary ray. Samples light visibility
/// at each interval midpoint and integrates view transmittance across the interval.
static float4 primaryInScatter(ray primary, float distance, constant Lighting &lighting,
                               constant Medium &medium, instance_acceleration_structure scene) {
    if (!any(lighting.directional > 0.0f)) return 0.0f;
    float3 end = primary.origin + primary.direction * distance;
    float wet = wetLength(primary.origin, end, distance, medium.boundaryY);
    if (wet <= 0.0f) return 0.0f;
    float start = primary.origin.y < medium.boundaryY ? 0.0f : distance - wet;
    constexpr uint steps = 6;
    float step = wet / float(steps);
    float3 extinction = medium.absorption + medium.scattering;
    float3 opticalDepth = extinction * step;
    float3 intervalT = exp(-opticalDepth);
    // Integrate camera transmittance over each interval, with a series near zero.
    float3 intervalWeight = select((1.0f - intervalT) / extinction, step * (1.0f - opticalDepth * 0.5f),
                                   opticalDepth < 0.001f);
    float3 sum = 0.0f, viewT = 1.0f;
    intersector<triangle_data, instancing> visibility;
    visibility.assume_geometry_type(geometry_type::triangle);
    visibility.accept_any_intersection(true);
    for (uint i = 0; i < steps; ++i) {
        ray light;
        light.origin = primary.origin + primary.direction * (start + (float(i) + 0.5f) * step);
        light.direction = lighting.direction;
        light.min_distance = 0.0f;
        light.max_distance = secondaryRange;
        if (visibility.intersect(light, scene, 0xff).type == intersection_type::none)
            sum += viewT * distantTransmittance(light.origin, light.direction, medium);
        viewT *= intervalT;
    }
    // The fourth channel records directional visibility queries for diagnostics.
    return float4(sum * intervalWeight * (medium.scattering / (4.0f * M_PI_F)) * lighting.directional, float(steps));
}
