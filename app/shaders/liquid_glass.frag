#include <flutter/runtime_effect.glsl>

// Apple Pro Optical Liquid Glass shader (v3.1 refined).
// Crisp crystal-thin Fresnel rim & subtle chromatic dispersion over a clear
// twilight glass body — zero milky haze washed over typography.
// Uniforms:
//   0..1: uSize (width, height in logical px)
//   2..3: uPointer (normalized 0..1 cursor position, -1 when outside)
//   4:    uTime (seconds, continuous smooth animation)
//   5:    uRadius (corner radius in px)
//   6:    uHighlight (0..1 active/selected emphasis)
//   7:    uHover (0..1 hover proximity)
uniform vec2 uSize;
uniform vec2 uPointer;
uniform float uTime;
uniform float uRadius;
uniform float uHighlight;
uniform float uHover;

out vec4 fragColor;

float sdRoundRect(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + vec2(r);
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 uv = frag / max(uSize, vec2(1.0));
  vec2 halfSize = uSize * 0.5;
  vec2 p = frag - halfSize;

  float r = min(uRadius, min(halfSize.x, halfSize.y));
  float d = sdRoundRect(p, halfSize - vec2(0.5), r);
  if (d > 1.1) {
    fragColor = vec4(0.0);
    return;
  }

  // Tight crystal-cut glass bevel bands (eliminates thick glowing frame look)
  float outerAA = 1.0 - smoothstep(-0.35, 0.75, d);
  float rimSharp = smoothstep(-1.25, -0.15, d) * (1.0 - smoothstep(-0.15, 0.55, d));
  float rimPrism = smoothstep(-2.8, -0.25, d) * (1.0 - smoothstep(-0.15, 0.75, d));
  float innerBevel = smoothstep(-7.5, 0.0, d);

  // Normalized radial direction & top-left optical key light
  vec2 outDir = length(p) > 0.001 ? normalize(p) : vec2(0.0, -1.0);
  vec2 keyDir = normalize(vec2(-0.62, -0.78));
  float keyLight = pow(max(0.0, dot(outDir, keyDir)), 2.2);
  float bounceLight = pow(max(0.0, dot(outDir, -keyDir)), 2.8);

  // Slow prismatic dispersion phase along the thin glass edge
  float phase = uv.x * 2.4 + uv.y * 1.2 + uTime * 0.35;
  vec3 tintPearl = vec3(0.92, 0.98, 0.99);
  vec3 tintTeal  = vec3(0.16, 0.88, 0.83);
  vec3 tintSky   = vec3(0.37, 0.77, 0.99);
  vec3 tintWarm  = vec3(0.96, 0.86, 0.74);

  vec3 prism = mix(tintTeal, tintSky, 0.5 + 0.5 * sin(phase));
  prism = mix(prism, tintWarm, 0.16 * max(0.0, cos(phase * 0.75 + 1.1)));

  // Restrained upper specular kiss (keeps foreground text ultra-crisp!)
  float topArc = exp(-pow((uv.y - 0.0) / 0.14, 2.0)) * (0.55 + 0.45 * (1.0 - abs(uv.x - 0.30)));
  // Whisper-soft sweeping diagonal reflection inside the glass
  float sweepCoord = uv.x * 0.74 + uv.y * 0.54 - (0.12 + 0.52 * (0.5 + 0.5 * sin(uTime * 0.22)));
  float causticSweep = exp(-sweepCoord * sweepCoord * 12.0) * 0.042;

  // Pointer-reactive liquid light pool & local rim flare
  float ptrGlow = 0.0;
  float ptrRim = 0.0;
  if (uPointer.x >= -0.05 && uPointer.y >= -0.05) {
    float aspect = uSize.x / max(uSize.y, 1.0);
    vec2 dp = (uv - uPointer) * vec2(aspect, 1.0);
    float dist = length(dp);
    ptrGlow = exp(-dist * dist * 5.8) * (0.14 + 0.18 * uHover);
    ptrRim  = exp(-dist * dist * 9.0) * (0.40 + 0.52 * uHover);
  }

  // Deep translucent optical slate glass (clean contrast + lets blurred ribbons shine through)
  vec3 bodyBase = mix(
    vec3(0.068, 0.106, 0.130),
    vec3(0.068, 0.162, 0.180),
    uHighlight * 0.55
  );

  // Subtle vertical optical depth
  vec3 col = bodyBase * (0.90 + 0.18 * (1.0 - uv.y));
  col += tintPearl * (topArc * 0.058 + causticSweep);
  col += mix(tintTeal, tintSky, uv.x) * (innerBevel * (0.022 + 0.036 * uHighlight));

  // Delicate bottom-edge thick-glass caustic bounce
  float bottomBounce = smoothstep(0.84, 1.0, uv.y) * smoothstep(-5.5, 0.0, d);
  col += prism * bottomBounce * (0.095 + 0.09 * uHighlight);

  // Subtle pointer sheen
  col += mix(tintPearl, tintTeal, 0.35) * ptrGlow * 0.42;

  // Razor-clean chromatic edge glint + crisp 1px Fresnel specular stroke
  col += prism * rimPrism * (0.12 + 0.14 * uHighlight + 0.18 * ptrRim + 0.06 * keyLight);
  float rimWhiteIntensity = rimSharp * (
    0.76 * keyLight +
    0.28 * bounceLight +
    0.10 +
    0.14 * uHighlight +
    0.48 * ptrRim
  );
  col = mix(col, tintPearl, clamp(rimWhiteIntensity, 0.0, 0.90));

  // Anti-banding optical frosted grain
  float grain = (hash21(frag) - 0.5) * 0.012;
  col += grain;

  // Balanced clarity: dark enough for crisp WCAG text, translucent enough for live ribbons
  float alpha = 0.44 + 0.04 * topArc + 0.06 * uHighlight + 0.04 * uHover;
  alpha += causticSweep * 0.30 + ptrGlow * 0.10;
  alpha += rimPrism * (0.08 + 0.06 * uHighlight + 0.10 * ptrRim);
  alpha += rimSharp * (0.40 + 0.16 * uHighlight + 0.22 * ptrRim);
  alpha = clamp(alpha, 0.0, 0.92);

  fragColor = vec4(col * outerAA, alpha * outerAA);
}
