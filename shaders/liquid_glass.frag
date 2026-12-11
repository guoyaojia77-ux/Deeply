#version 460 core
#include <flutter/runtime_effect.glsl>

// Impeller supplies the backdrop texture and its size in physical pixels.
uniform vec2 backdropSize;
uniform sampler2D backdrop;
uniform vec4 cornerRadii;
uniform float pixelRatio;
uniform float refraction;
uniform float dispersion;
uniform float bevelDepth;

out vec4 fragColor;

vec4 readBackdrop(vec2 position) {
  vec2 uv = clamp(position, vec2(0.5), backdropSize - 0.5) / backdropSize;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(backdrop, uv);
}

void main() {
  vec2 position = FlutterFragCoord().xy;
  vec2 halfSize = backdropSize * 0.5 / pixelRatio;
  vec2 point = position / pixelRatio - halfSize;
  float radius = point.y < 0.0
      ? (point.x < 0.0 ? cornerRadii.x : cornerRadii.y)
      : (point.x < 0.0 ? cornerRadii.w : cornerRadii.z);
  radius = min(radius, min(halfSize.x, halfSize.y));
  vec2 corner = abs(point) - halfSize + radius;
  vec2 outside = max(corner, 0.0);
  float edgeDistance = radius - length(outside)
      - min(max(corner.x, corner.y), 0.0);
  // Scale the editable parameters from a 120 dp reference capsule.
  float surfaceScale = min(1.0, min(halfSize.x, halfSize.y) / 60.0);
  float bevel = bevelDepth * surfaceScale;
  float depth = clamp(edgeDistance / max(bevel, 0.1), 0.0, 1.0);

  vec2 bendVector = vec2(0.0);
  if (bevel > 0.0 && depth < 1.0) {
    vec2 normal = (length(outside) > 0.001
        ? normalize(outside)
        : (corner.x > corner.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0)))
        * sign(point);
    // Squircle slope and Snell's law make the lens bend light near the rim.
    float dome = 1.0 - max(depth, 0.025);
    float slope = pow(dome, 3.0) / max(pow(1.0 - pow(dome, 4.0), 0.75), 0.001);
    float incidence = atan(min(slope, 8.0));
    float bend = sin(incidence - asin(sin(incidence) / 1.5));
    bendVector = -normal * bend * surfaceScale * pixelRatio;
  }

  vec4 color = readBackdrop(position + bendVector * refraction);
  if (bevel > 0.0 && depth < 1.0 && dispersion > 0.0) {
    color.r = readBackdrop(position + bendVector * (refraction + dispersion)).r;
    color.b = readBackdrop(position + bendVector * max(0.0, refraction - dispersion)).b;
  }

  // Channel separation must still produce valid premultiplied output.
  float luminance = dot(color.rgb, vec3(0.2126, 0.7152, 0.0722));
  color.rgb = clamp(mix(vec3(luminance), color.rgb, 1.4), 0.0, color.a);
  fragColor = color;
}
