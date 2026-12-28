// The animated album art behind the app, after ytm-rs's `shader.rs` (GPL-3.0), itself a
// port of Kawarp (MIT, (c) 2026 Better Lyrics): the blurred cover, warped by two octaves
// of simplex noise. The noise is Ashima Arts' (MIT).
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 u_size;
uniform float u_time;
uniform float u_blend;
uniform float u_dim;
uniform float u_scale;
uniform float u_saturation;
uniform float u_intensity;
uniform sampler2D u_a;
uniform sampler2D u_b;

out vec4 frag_color;

vec3 mod289(vec3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
vec2 mod289v2(vec2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
vec3 permute(vec3 x) { return mod289(((x * 34.0) + 1.0) * x); }

float snoise(vec2 v) {
  const vec4 C = vec4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
  vec2 i = floor(v + dot(v, C.yy));
  vec2 x0 = v - i + dot(i, C.xx);
  vec2 i1 = (x0.x > x0.y) ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
  vec4 x12 = x0.xyxy + C.xxzz;
  x12.xy -= i1;
  i = mod289v2(i);
  vec3 p = permute(permute(i.y + vec3(0.0, i1.y, 1.0)) + i.x + vec3(0.0, i1.x, 1.0));
  vec3 m = max(0.5 - vec3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
  m = m * m;
  m = m * m;
  vec3 x = 2.0 * fract(p * C.www) - 1.0;
  vec3 h = abs(x) - 0.5;
  vec3 ox = floor(x + 0.5);
  vec3 a0 = x - ox;
  m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
  vec3 g;
  g.x = a0.x * x0.x + h.x * x0.y;
  g.yz = a0.yz * x12.xz + h.yz * x12.yw;
  return 130.0 * dot(m, g);
}

void main() {
  vec2 screen = FlutterFragCoord().xy / u_size;
  vec2 uv = (screen - 0.5) / u_scale + 0.5;
  float t = u_time * 0.05;
  // Less at the edges, so they don't smear.
  vec2 c = screen - 0.5;
  float center = 1.0 - smoothstep(0.0, 0.7, length(c));
  float n1 = snoise(uv * 0.35 + vec2(t, t * 0.7));
  float n2 = snoise(uv * 0.35 + vec2(-t * 0.8, t * 0.5) + vec2(50.0));
  float n3 = snoise(uv * 0.9 + vec2(t * 1.2, -t) + vec2(100.0, 0.0));
  float n4 = snoise(uv * 0.9 + vec2(-t, t * 1.1) + vec2(0.0, 100.0));
  vec2 w = clamp(uv + vec2(n1 * 0.65 + n3 * 0.35, n2 * 0.65 + n4 * 0.35) * center * u_intensity, 0.0, 1.0);
  vec3 color = mix(texture(u_b, w).rgb, texture(u_a, w).rgb, u_blend);
  color *= 1.0 - dot(c, c) * 0.3;
  float gray = dot(color, vec3(0.299, 0.587, 0.114));
  color = clamp(mix(vec3(gray), color, u_saturation), 0.0, 1.0) * u_dim;
  frag_color = vec4(color, 1.0);
}
