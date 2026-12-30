import test from "node:test";
import assert from "node:assert/strict";
import { ShaderError, compile } from "../scripts/msl.mjs";

// What Metal leaves unsaid and WGSL wants written out. Whether a whole shader
// draws the same picture is for `make platform-play`, which looks at it.

const HEAD = `#include <metal_stdlib>
using namespace metal;
struct LerpUniforms { float2 resolution; float time; float4 tint; int mode; };
`;
const main = (body, before = "") => compile(`${HEAD}${before}
fragment half4 lerpMain(float4 pos [[position]], constant LerpUniforms& u [[buffer(0)]]) { ${body} }`);
const has = (body, text, before) => { const { wgsl } = main(body, before); assert.ok(wgsl.includes(text), `${text}\n\nin\n${wgsl}`); };

test("numbers convert and scalars spread the way Metal does it", () => {
  has("float x = u.mode; return half4(x);", "var x: f32 = f32(lerp_buffer0.mode);");
  has("return half4(max(u.tint, 0.0));", "max(lerp_buffer0.tint, vec4f(0.0f))");
  has("return half4(1 / 2 * u.time);", "((1i / 2i))".slice(1, -1));
  has("return half4(round(u.time));", "sign(x) * floor(abs(x) + 0.5)");
  has("return half4(fmod(u.time, 2.0));", "(lerp_buffer0.time % 2.0f)");
});

test("swizzles, arguments and references are written to", () => {
  has("float3 c = 0; c.zx = pos.xy; return half4(half3(c), 1);", "c.z = _t1.x;\nc.x = _t1.y;");
  has("return half4(f(u.time));", "fn f(x_in: f32) -> f32 {\nvar x = x_in;", "static float f(float x) { x *= 2.0; return x; }");
  has("float3 c = 0; add(c.y); return half4(c.y);", "add(&_t1);\nc.y = _t1;", "static void add(thread float& v) { v += 1.0; }");
});

test("only one side of a choice runs when a side does work", () => {
  has("return half4(u.time > 1.0 ? u.time : 0.0);", "select(0.0f, lerp_buffer0.time, (lerp_buffer0.time > 1.0f))");
  has("return half4(u.time > 1.0 ? f(u.time) : 0.0);", "if ((lerp_buffer0.time > 1.0f)) {\n_t1 = f(lerp_buffer0.time);", "static float f(float x) { return x * 2.0; }");
  has("int i = 0; bool b = u.time > 1.0 && i++ > 2; return half4(b);", "if (_t2) {\nlet _t1 = i;");
});

test("overloads, templates and macros each become what they name", () => {
  const { wgsl } = main("return half4(f(u.time) + f(pos.xy) + p<3>(u.time) + TWICE(u.time));", `#define TWICE(x) ((x) * 2.0)
static float f(float x) { return x; } static float f(float2 x) { return x.x; }
template <int N> static float p(float x) { for (int i = 0; i < N; i++) x *= x; return x; }`);
  for (const text of ["fn f_0(x: f32)", "fn f_1(x: vec2f)", "fn p_3(x_in: f32)", "(lerp_buffer0.time * 2.0f)"]) assert.ok(wgsl.includes(text), text);
});

test("the buffer's fields are where WGSL puts them, and shared work asks for its feature", () => {
  const plain = main("return half4(u.tint);");
  assert.deepEqual(plain.uniforms[0], { size: 48, fields: [{ name: "resolution", type: "vec2f", offset: 0 }, { name: "time", type: "f32", offset: 8 },
    { name: "tint", type: "vec4f", offset: 16 }, { name: "mode", type: "i32", offset: 32 }] });
  const { wgsl, uniforms } = compile(HEAD.replace("int mode;", "float4 touch[10]; int mode;") + "fragment half4 lerpMain(float4 pos [[position]], constant LerpUniforms& u [[buffer(0)]]) { return half4(u.touch[u.mode]); }");
  assert.ok(wgsl.includes("touch: array<vec4f, 10>"), wgsl);
  assert.deepEqual(uniforms[0].fields.slice(3), [{ name: "touch", type: "vec4f", offset: 32, length: 10 }, { name: "mode", type: "i32", offset: 192 }]);
  assert.deepEqual([plain.features, main("return half4(quad_sum(u.time));").features], [[], ["subgroups"]]);
});

test("what it does not know it refuses, by line", () => {
  assert.throws(() => main("return half4(erf(u.time));"), (error) => error instanceof ShaderError && /^line 5: there is no function called erf/.test(error.message));
  assert.throws(() => main("goto end;"), ShaderError);
  assert.throws(() => main("return half4(nothing);"), /nothing is not defined/);
});
