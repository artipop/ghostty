//!rows change=0.2 fade=60:180 pulse=0.033
// Calm everyday row effects: no blur, gentle ageing, short slide-in,
// pulsing tint on error and warning rows. Enable with custom-shader.
const float SLIDE_PX    = 14.0;  // initial horizontal offset of a fresh row
const float SLIDE_TIME  = 0.18;  // seconds
const float FADE_START  = 60.0;  // seconds before old rows start fading
const float FADE_END    = 180.0;
const float FADE_MIN    = 0.7;   // opacity floor of old rows
const float BLUR_MAX_PX = 0.0;
const float HOVER_RANGE = 6.0;   // rows from the hovered one until blur is max

vec2 rowBand(int row) {
    // [min, max] of the row in fragCoord.y
    float top = ghosttyRowTop(row);
    float bottom = iYIsDown != 0 ? top + iCellSize.y : top - iCellSize.y;
    return vec2(min(top, bottom) + 0.5, max(top, bottom) - 0.5);
}

vec3 fetch(vec2 p, vec2 band) {
    p.y = clamp(p.y, band.x, band.y);          // never read the neighbour row
    if (p.x < 0.0 || p.x > iResolution.x) return iBackgroundColor;
    return texture(iChannel0, p / iResolution.xy).rgb;
}

vec3 blurred(vec2 p, vec2 band, float r) {
    if (r < 0.05) return fetch(p, band);
    vec3 acc = vec3(0.0);
    float wsum = 0.0;
    for (int y = -2; y <= 2; y++)
    for (int x = -2; x <= 2; x++) {
        vec2 o = vec2(float(x), float(y)) * (r * 0.5);
        float w = exp(-dot(vec2(x, y), vec2(x, y)) / 4.0);
        acc += fetch(p + o, band) * w;
        wsum += w;
    }
    return acc / wsum;
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    int row = ghosttyRowAt(fragCoord);
    if (row < 0 || row >= iRowCount) {
        fragColor = texture(iChannel0, fragCoord / iResolution.xy);
        return;
    }

    vec4 meta = iRows[row];
    float age = max(iTime - meta.z, 0.0);
    vec2 band = rowBand(row);

    // Hover: 1 on the hovered row, 0 at HOVER_RANGE rows away (or no hover).
    float hover = 0.0;
    if (iHoverRow >= 0)
        hover = 1.0 - clamp(abs(float(row - iHoverRow)) / HOVER_RANGE, 0.0, 1.0);

    // Offset: fresh content slides in.
    float slide = 1.0 - smoothstep(0.0, SLIDE_TIME, age);
    vec2 p = fragCoord - vec2(SLIDE_PX * slide * slide, 0.0);

    // Blur: only while something is hovered, stronger farther away.
    float blurR = iHoverRow >= 0 ? BLUR_MAX_PX * (1.0 - hover) : 0.0;
    vec3 col = blurred(p, band, blurR);

    // Opacity: old rows fade, hover brings them back, empty rows don't matter.
    float opacity = mix(1.0, FADE_MIN, smoothstep(FADE_START, FADE_END, age));
    opacity = mix(opacity, 1.0, hover);
    opacity *= mix(0.0, 1.0, smoothstep(0.0, SLIDE_TIME, age) * 0.6 + 0.4);
    col = mix(iBackgroundColor, col, opacity);

    // Glow: important rows.
    if (meta.y > 0.5) {
        vec3 tint = meta.y > 1.5 ? vec3(1.0, 0.25, 0.2) : vec3(1.0, 0.75, 0.2);
        vec3 halo = blurred(fragCoord, band, 6.0);
        float lum = dot(halo - iBackgroundColor, vec3(0.333));
        float pulse = 0.65 + 0.35 * sin(iTime * 3.0);
        col += tint * clamp(lum, 0.0, 1.0) * 0.9 * pulse;
        col = mix(col, tint, 0.08 * pulse);    // faint row wash
    }

    fragColor = vec4(col, 1.0);
}
