shader_type canvas_item;

// Full-screen darkness overlay. Each light punches a soft hole into it.
const int MAX_LIGHTS = 24;

uniform float darkness : hint_range(0.0, 1.0) = 0.0;
uniform vec4 tint : source_color = vec4(0.02, 0.03, 0.08, 1.0);
uniform vec4 lights[MAX_LIGHTS]; // xy = screen position, z = radius, w = strength

varying vec2 point;

void vertex() {
	// The overlay covers the viewport from the origin, so local vertex = screen position.
	point = VERTEX;
}

void fragment() {
	float lit = 0.0;
	float warmth = 0.0;
	for (int i = 0; i < MAX_LIGHTS; i++) {
		vec4 light = lights[i];
		if (light.w <= 0.0) {
			continue;
		}
		float falloff = 1.0 - smoothstep(light.z * 0.22, light.z, distance(point, light.xy));
		lit = max(lit, falloff * light.w);
		warmth = max(warmth, falloff * light.w * (1.0 - falloff));
	}
	vec3 glow = vec3(0.55, 0.32, 0.10);
	float alpha = darkness * (1.0 - lit);
	vec3 color = mix(tint.rgb, glow, clamp(warmth * 1.4 * darkness, 0.0, 1.0));
	COLOR = vec4(color, max(alpha, warmth * 0.18 * darkness));
}
