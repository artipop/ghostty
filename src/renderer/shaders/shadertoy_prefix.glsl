#version 430 core

layout(binding = 1, std140) uniform Globals {
    uniform vec3  iResolution;
    uniform float iTime;
    uniform float iTimeDelta;
    uniform float iFrameRate;
    uniform int   iFrame;
    uniform float iChannelTime[4];
    uniform vec3  iChannelResolution[4];
    uniform vec4  iMouse;
    uniform vec4  iDate;
    uniform float iSampleRate;
    uniform vec4  iCurrentCursor;
    uniform vec4  iPreviousCursor;
    uniform vec4  iCurrentCursorColor;
    uniform vec4  iPreviousCursorColor;
    uniform int   iCurrentCursorStyle;
    uniform int   iPreviousCursorStyle;
    uniform int   iCursorVisible;
    uniform float iTimeCursorChange;
    uniform float iTimeFocus;
    uniform int iFocus;
    uniform vec3  iPalette[256];
    uniform vec3  iBackgroundColor;
    uniform vec3  iForegroundColor;
    uniform vec3  iCursorColor;
    uniform vec3  iCursorText;
    uniform vec3  iSelectionForegroundColor;
    uniform vec3  iSelectionBackgroundColor;

    // Row effects, see `//!rows` in renderer/row_effects.zig.
    uniform vec2  iCellSize;
    uniform ivec2 iGridSize;
    uniform vec4  iGridPadding;   // top, right, bottom, left
    uniform int   iYIsDown;
    uniform int   iRowCount;      // 0 while effects are suspended
    uniform int   iHoverRow;      // -1 when mouse is not over the grid
    uniform vec4  iRows[256];     // x prompt kind, y importance, z appeared-at, w non-blank cells
};

// Viewport row index of a fragment, or -1 outside the grid rows.
int ghosttyRowAt(vec2 fragCoord) {
    float y = iYIsDown != 0 ? fragCoord.y : iResolution.y - fragCoord.y;
    float r = floor((y - iGridPadding.x) / iCellSize.y);
    if (r < 0.0 || r >= float(iGridSize.y)) return -1;
    return int(r);
}

// Top edge (in fragCoord space) of a viewport row; for y-up APIs this is the larger y.
float ghosttyRowTop(int row) {
    float y = iGridPadding.x + float(row) * iCellSize.y;
    return iYIsDown != 0 ? y : iResolution.y - y;
}

#define CURSORSTYLE_BLOCK        0
#define CURSORSTYLE_BLOCK_HOLLOW 1
#define CURSORSTYLE_BAR          2
#define CURSORSTYLE_UNDERLINE    3
#define CURSORSTYLE_LOCK         4

layout(binding = 0) uniform sampler2D iChannel0;

// These are unused currently by Ghostty:
// layout(binding = 1) uniform sampler2D iChannel1;
// layout(binding = 2) uniform sampler2D iChannel2;
// layout(binding = 3) uniform sampler2D iChannel3;

layout(location = 0) in vec4 gl_FragCoord;
layout(location = 0) out vec4 _fragColor;

#define texture2D texture

void mainImage( out vec4 fragColor, in vec2 fragCoord );
void main() { mainImage (_fragColor, gl_FragCoord.xy); }
