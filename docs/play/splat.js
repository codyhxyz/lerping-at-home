// Gaussian splats, drawn as Sources/LerpCore/SplatData.swift draws them: the
// same cameras, the same ellipses, back to front. A change to one belongs in
// the other, and `make platform-play` compares their pictures.
import { moduleFor } from "./engine.js";

const PER_PASS = 64_000;     // Apple's GPUs slow down when one pass holds millions.
const MAX_PIXELS = 3_800_000; // Splats are soft: past this, more pixels show nothing more.

const SHADER = `
struct Uniforms {
  view: mat4x4f, focal: f32, minContribution: f32, viewport: vec2f, minPixelSize: f32, coeffs: u32,
  mode: u32, time: f32, amount: f32, frequency: f32, phase: f32, first: u32,
  eye: vec4f, r0: vec4f, r1: vec4f, r2: vec4f, count: u32,
}
@group(0) @binding(0) var<uniform> U: Uniforms;
@group(0) @binding(1) var<storage, read> order: array<u32>;
@group(0) @binding(2) var<storage, read> positions: array<vec4f>;

fn hash(x: u32) -> u32 {
  var v = x * 747796405u + 2891336453u;
  v = ((v >> ((v >> 28u) + 4u)) ^ v) * 277803737u;
  return (v >> 22u) ^ v;
}
fn unit(x: u32) -> f32 { return f32(hash(x) >> 8u) / 16777216.0; }
fn scatter(phase: f32, height: f32) -> f32 {
  var w = 0.0;
  if (phase >= 0.72) { w = 1.0 - (phase - 0.72) / 0.28; }
  else if (phase >= 0.65) { w = 1.0; }
  else if (phase >= 0.45) { w = (phase - 0.45) / 0.20; }
  let x = saturate((w * 1.6 - 0.3 - height) / 0.3);
  return x * x * (3.0 - 2.0 * x);
}
// The moved position, and in w how much of the splat is left.
fn deformed(at: vec3f, i: u32) -> vec4f {
  var p = at;
  if (U.mode == 1u) {
    let r = length(p.xz);
    let wave = sin(U.frequency * r * 3.0 - U.time * 2.2);
    p.y += U.amount * wave * saturate(1.0 - (p.y + 1.0) / 0.35) * exp(-r * 0.35);
  } else if (U.mode == 2u) {
    p.z += U.amount * 2.0 * sin(U.frequency * p.x - U.time * 1.6) * cos(U.frequency * 0.6 * p.y + U.time * 0.9);
  } else if (U.mode == 3u) {
    let a = U.amount * 4.0 * p.y * sin(U.time * 0.35);
    p = vec3f(cos(a) * p.x + sin(a) * p.z, p.y, -sin(a) * p.x + cos(a) * p.z);
  } else if (U.mode == 4u) {
    let e = scatter(U.phase, saturate((p.y + 1.0) * 0.5));
    if (e > 0.0) {
      let a = unit(i * 3u) * 6.283185307179586;
      let z = unit(i * 3u + 1u) * 2.0 - 1.0;
      let r = sqrt(max(0.0, 1.0 - z * z));
      let far = (0.4 + 1.2 * unit(i * 3u + 2u)) * U.amount * 10.0;
      p += (vec3f(r * cos(a), z, r * sin(a)) * far + vec3f(0.0, 0.6, 0.0) * far) * e;
      return vec4f(p, 1.0 - 0.6 * e);
    }
  }
  return vec4f(p, 1.0);
}
`;

// Each visible splat's color from where the eye is: its own, plus the three
// bands of spherical harmonics it shares with others through a palette.
const SHADE = `${SHADER}
@group(0) @binding(3) var<storage, read> colors: array<u32>;
@group(0) @binding(4) var<storage, read> labels: array<u32>;
@group(0) @binding(5) var<storage, read> palette: array<u32>;
@group(0) @binding(6) var<uniform> book: array<vec4f, 64>;
@group(0) @binding(7) var<storage, read_write> shaded: array<vec2u>;
fn entry(at: u32) -> f32 {
  let i = (palette[at >> 2u] >> (8u * (at & 3u))) & 255u;
  return book[i >> 2u][i & 3u];
}
@compute @workgroup_size(64) fn shade(@builtin(global_invocation_id) id: vec3u) {
  if (id.x >= U.count) { return; }
  let i = order[id.x];
  let p = deformed(positions[i].xyz, i);
  let base = unpack4x8unorm(colors[i]);
  var c = base.rgb;
  if (U.coeffs > 0u) {
    var d = normalize(p.xyz - U.eye.xyz);
    d = U.r0.xyz * d.x + U.r1.xyz * d.y + U.r2.xyz * d.z;
    let x = d.x; let y = d.y; let z = d.z;
    let xx = x * x; let yy = y * y; let zz = z * z;
    var b = array<f32, 15>(
      -0.4886025119029199 * y, 0.4886025119029199 * z, -0.4886025119029199 * x,
      1.0925484305920792 * x * y, -1.0925484305920792 * y * z,
      0.31539156525252005 * (2.0 * zz - xx - yy),
      -1.0925484305920792 * x * z, 0.5462742152960396 * (xx - yy),
      -0.5900435899266435 * y * (3.0 * xx - yy), 2.890611442640554 * x * y * z,
      -0.4570457994644658 * y * (4.0 * zz - xx - yy),
      0.3731763325901154 * z * (2.0 * zz - 3.0 * xx - 3.0 * yy),
      -0.4570457994644658 * x * (4.0 * zz - xx - yy),
      1.445305721320277 * z * (xx - yy), -0.5900435899266435 * x * (xx - 3.0 * yy));
    let at = labels[i] * U.coeffs * 3u;
    for (var j = 0u; j < U.coeffs; j++) {
      c += b[j] * vec3f(entry(at + 3u * j), entry(at + 3u * j + 1u), entry(at + 3u * j + 2u));
    }
  }
  let alpha = base.a * p.w;
  c = max(c, vec3f(0.0));
  shaded[i] = select(vec2u(0u), vec2u(pack2x16float(c.rg), pack2x16float(vec2f(c.b, alpha))), alpha * 255.0 > 1.0);
}`;

// It writes 16-bit numbers because a GPU may blend in the precision it is given.
// Apple's do, and 32-bit ones come back a little darker for every layer.
const DRAW = `enable f16;
${SHADER}
@group(0) @binding(3) var<storage, read> covariances: array<vec4f>;
@group(0) @binding(4) var<storage, read> shaded: array<vec2u>;
struct Out { @builtin(position) position: vec4f, @location(0) uv: vec2f, @location(1) @interpolate(flat) color: vec4f }
@vertex fn vertex(@builtin(vertex_index) corner: u32, @builtin(instance_index) instance: u32) -> Out {
  var o = Out(vec4f(0.0, 0.0, 2.0, 1.0), vec2f(0.0), vec4f(0.0)); // clipped
  let i = order[instance];
  let color = vec4f(unpack2x16float(shaded[i].x), unpack2x16float(shaded[i].y));
  if (color.a == 0.0) { return o; }
  let v = U.view * vec4f(deformed(positions[i].xyz, i).xyz, 1.0);
  let z = -v.z;
  if (z < 0.02) { return o; }
  let c0 = covariances[2u * i]; let c1 = covariances[2u * i + 1u];
  let S = mat3x3f(vec3f(c0.x, c0.y, c0.z), vec3f(c0.y, c0.w, c1.x), vec3f(c0.z, c1.x, c1.y));
  let f = U.focal;
  let J = mat3x3f(vec3f(f / z, 0.0, 0.0), vec3f(0.0, f / z, 0.0), vec3f(f * v.x / (z * z), f * v.y / (z * z), 0.0));
  let T = J * mat3x3f(U.view[0].xyz, U.view[1].xyz, U.view[2].xyz);
  let C = T * S * transpose(T);
  let a = C[0][0] + 0.3; let b = C[0][1]; let d = C[1][1] + 0.3;
  if (color.a * 6.283185 * sqrt(max(a * d - b * b, 0.0)) < U.minContribution) { return o; }
  if (sqrt(2.0 * max(a, d)) < U.minPixelSize) { return o; }
  let mid = 0.5 * (a + d);
  let rad = length(vec2f(0.5 * (a - d), b));
  let l1 = mid + rad; let l2 = max(mid - rad, 0.1);
  var axis = select(vec2f(0.0, 1.0), vec2f(1.0, 0.0), a >= d);
  if (abs(b) > 1e-7) { axis = normalize(vec2f(b, l1 - a)); }
  // A splat's quad spans at most the frame's short side, and 1024 pixels.
  let fit = min(1.0, min(1024.0, min(U.viewport.x, U.viewport.y)) / (2.0 * sqrt(2.0 * l1)));
  let major = sqrt(2.0 * l1) * fit * axis;
  let minor = sqrt(2.0 * l2) * fit * vec2f(axis.y, -axis.x);
  // It reaches only as far as the splat still shows.
  let reach = sqrt(clamp(log(255.0 * color.a), 0.0, 4.0));
  let uv = vec2f(select(-1.0, 1.0, (corner & 1u) == 1u), select(-1.0, 1.0, (corner & 2u) == 2u)) * reach;
  let px = vec2f(f * v.x / z, f * v.y / z) + uv.x * major + uv.y * minor;
  o.position = vec4f(px / (0.5 * U.viewport), 0.0, 1.0);
  o.uv = uv;
  o.color = color;
  return o;
}
@fragment fn fragment(in: Out) -> @location(0) vec4h {
  let r2 = dot(in.uv, in.uv);
  let alpha = exp(-r2) * in.color.a;
  if (r2 > 4.0 || alpha < 1.0 / 255.0) { discard; }
  let a = min(alpha, 0.99);
  return vec4h(vec3h(in.color.rgb) * f16(a), f16(a));
}`;

// --- Cameras (SplatData.movingCamera, LerpTurn) ------------------------------

const sub = (a, b) => a.map((v, i) => v - b[i]), add = (a, b) => a.map((v, i) => v + b[i]), times = (a, k) => a.map((v) => v * k);
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2], length = (a) => Math.hypot(...a), unit = (a) => times(a, 1 / length(a));
const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const turned = (v, axis, angle) => add(add(times(v, Math.cos(angle)), times(cross(axis, v), Math.sin(angle))), times(axis, dot(axis, v) * (1 - Math.cos(angle))));

function lookAt(eye, target, up) {
  const f = unit(sub(target, eye)), side = cross(f, up), r = length(side) < 1e-5 ? [1, 0, 0] : unit(side), u = cross(r, f);
  return [r[0], u[0], -f[0], 0, r[1], u[1], -f[1], 0, r[2], u[2], -f[2], 0, -dot(r, eye), -dot(u, eye), dot(f, eye), 1];
}

/// The camera after a hand has turned it: round what it looks at, or where it
/// stands for a capture seen from inside.
function held(eye, target, up, { yaw = 0, pitch = 0, magnify = 0 }, inPlace) {
  if (!yaw && !pitch && !magnify) return { view: lookAt(eye, target, up), eye, distance: length(sub(eye, target)), lens: 1 };
  let forward = unit(sub(target, eye)), right = unit(cross(forward, up));
  const hand = dot(cross(up, forward), right) < 0 ? -1 : 1, way = (inPlace ? -hand : hand) * Math.PI / 180;
  const turn = (v) => turned(turned(v, right, -pitch * way), unit(up), yaw * way);
  const [f, r] = [turn(forward), turn(right)];
  if (!inPlace) eye = add(target, times(turn(sub(eye, target)), 2 ** -magnify));
  [forward, right] = [f, r];
  return { view: lookAt(eye, add(eye, forward), cross(right, forward)), eye, distance: length(sub(eye, target)), lens: inPlace ? 2 ** magnify : 1 };
}

function cameraFor(move, inPlace, settings, { time, seed, values }, size) {
  const param = (name, or) => values[name] ?? settings[name] ?? or, turn = 2 * Math.PI, rad = Math.PI / 180;
  const t = Math.max(0, time), distance = param("distance", 3), height = param("height", 0.35), target = [0, param("lookHeight", 0), 0];
  const start = param("angle", 0) * rad, period = Math.max(4, param("period", 60)) / Math.max(0.01, param("speed", 1)), up = [0, 1, 0];
  if (move === "orbit") {
    const arc = param("arc", 360) * rad, fovy = param("fov", 35) * rad;
    const angle = arc >= turn - 0.001 ? start + seed * turn + turn * t / period
      : start + (0.5 - 0.5 * Math.cos(turn * (t / period + seed)) - 0.5) * arc;
    const bob = param("bob", 0) * Math.sin(turn * (t / (period * 0.37) + seed));
    const hand = held([Math.sin(angle) * distance, height + bob, Math.cos(angle) * distance], target, up, values, inPlace);
    const clip = param("clip", 0);
    return { ...hand, focal: 0.5 * size[1] / Math.tan(fovy * 0.5) * hand.lens, near: clip > 0 ? Math.max(0.02, hand.distance - clip) : 0.02 };
  }
  if (move === "dolly") {
    const s = 0.5 - 0.5 * Math.cos(turn * (t / period + seed)), slope = (name, or) => Math.log(Math.tan(param(name, or) * rad * 0.5));
    const half = Math.atan(Math.exp(slope("wideFov", 70) * (1 - s) + slope("longFov", 9) * s)), d = param("framing", 1.4) / Math.tan(half);
    const angle = start + param("drift", 0) * rad * Math.sin(turn * t / (period * 1.7));
    const hand = held(add(target, [Math.sin(angle) * d, height * d / distance, Math.cos(angle) * d]), target, up, values, inPlace);
    return { ...hand, focal: 0.5 * size[1] / Math.tan(half) * hand.lens, near: Math.max(0.02, hand.distance - param("clip", 1.5)) };
  }
  throw new Error(`This page has no ${move} camera.`);
}

function deformFor({ time, seed, values }) {
  const t = Math.max(0, time), phase = t / Math.max(4, values.cycle ?? 24) + seed;
  return { mode: Math.max(0, values.deform ?? 0), time: t * (values.speed ?? 1) + 97 * seed, amount: values.amount ?? 0.08,
    frequency: values.frequency ?? 6, phase: phase - Math.floor(phase) };
}

// -----------------------------------------------------------------------------

export class Splats {
  static async open(device, { data, capture, camera }, progress) {
    const self = new Splats(), [, move, , look] = data.split(":");
    Object.assign(self, { device, move, inPlace: look === "look", settings: camera, spare: [], visible: 0, waiting: null });
    self.worker = new Worker(new URL("./splat-worker.js", import.meta.url));
    const opened = new Promise((resolve, reject) => {
      self.worker.onmessage = ({ data }) => {
        if (data.error) reject(new Error(data.error));
        else if (data.opened) resolve(data.opened);
        else progress(data.progress);
      };
      self.worker.onerror = (event) => reject(new Error(event.message));
    });
    self.worker.postMessage({ url: capture.url, size: capture.size });
    const pipelines = Promise.all([
      moduleFor(device, SHADE, "splat colors").then((module) => device.createComputePipelineAsync({ layout: "auto", compute: { module, entryPoint: "shade" } })),
      moduleFor(device, DRAW, "splats").then((module) => device.createRenderPipelineAsync({
        layout: "auto", primitive: { topology: "triangle-strip" }, vertex: { module, entryPoint: "vertex" },
        fragment: { module, entryPoint: "fragment", targets: [{ format: "rgba16float", blend: {
          color: { srcFactor: "one", dstFactor: "one-minus-src-alpha" }, alpha: { srcFactor: "one", dstFactor: "one-minus-src-alpha" } } }] },
      })),
    ]);
    const [asset, [shade, draw]] = await Promise.all([opened, pipelines]);
    self.worker.onmessage = ({ data }) => self.sorted(data);
    self.worker.onerror = (event) => { self.failure = event.message; };
    const { STORAGE, UNIFORM, COPY_DST } = GPUBufferUsage;
    const buffer = (size, usage) => device.createBuffer({ size, usage: usage | COPY_DST });
    const filled = (array, usage = STORAGE) => { const made = buffer(array.byteLength, usage); device.queue.writeBuffer(made, 0, array); return made; };
    Object.assign(self, { count: asset.count, coeffs: asset.coeffs, rotation: asset.rotation });
    self.uniforms = buffer(224, UNIFORM);
    self.order = buffer(4 * asset.count, STORAGE);
    const positions = filled(asset.positions), shaded = buffer(8 * asset.count, STORAGE);
    const group = (pipeline, buffers) => device.createBindGroup({ layout: pipeline.getBindGroupLayout(0),
      entries: buffers.map((buffer, binding) => ({ binding, resource: { buffer } })) });
    self.shade = { pipeline: shade, group: group(shade, [self.uniforms, self.order, positions, filled(asset.colors), filled(asset.labels), filled(asset.palette), filled(asset.book, UNIFORM), shaded]) };
    self.paint = { pipeline: draw, group: group(draw, [self.uniforms, self.order, positions, filled(asset.covariances), shaded]) };
    return self;
  }

  sorted({ order, visible, error }) {
    if (error) { this.failure = error; return; }
    this.device.queue.writeBuffer(this.order, 0, order, 0, visible);
    this.visible = visible;
    this.spare.push(order);
    this.waiting?.();
    this.waiting = null;
  }
  ask(frame) {
    const { camera, size, deform } = this.scene(frame), order = this.spare.pop();
    const done = new Promise((resolve) => { this.waiting = resolve; });
    this.worker.postMessage({ order, camera: { view: camera.view, focal: camera.focal, size, near: camera.near, deform } }, order ? [order.buffer] : []);
    return done;
  }
  /// Sorts for this frame and waits for it.
  async settle(frame) {
    while (this.waiting) await new Promise((resolve) => setTimeout(resolve, 1));
    await this.ask(frame);
  }
  scene(frame) {
    const scale = Math.min(1, Math.sqrt(MAX_PIXELS / (frame.width * frame.height)));
    const size = [Math.max(1, Math.round(frame.width * scale)), Math.max(1, Math.round(frame.height * scale))];
    return { scale, size, camera: cameraFor(this.move, this.inPlace, this.settings, frame, size), deform: deformFor(frame) };
  }

  /// Draws the capture into a texture of its own, `view`, and returns what the
  /// screensaver's shader is told about it (LerpSplatView).
  encode(encoder, frame) {
    if (this.failure) throw new Error(this.failure);
    const { device } = this, { scale, size, camera, deform } = this.scene(frame);
    if (!this.waiting) this.ask(frame);
    if (this.target?.width !== size[0] || this.target?.height !== size[1]) {
      this.target?.destroy();
      this.target = device.createTexture({ size, format: "rgba16float", usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING });
      this.view = this.target.createView();
    }
    const data = new DataView(new ArrayBuffer(224)), r = this.rotation;
    const floats = (at, list) => list.forEach((v, i) => data.setFloat32(at + 4 * i, v, true));
    floats(0, camera.view);
    floats(64, [camera.focal, 0, ...size, 0]);
    data.setUint32(84, this.coeffs, true);
    data.setUint32(88, deform.mode, true);
    floats(92, [deform.time, deform.amount, deform.frequency, deform.phase]);
    floats(112, [...camera.eye, 0, r[0], r[1], r[2], 0, r[3], r[4], r[5], 0, r[6], r[7], r[8], 0]);
    data.setUint32(176, this.visible, true);
    device.queue.writeBuffer(this.uniforms, 0, data);
    if (this.visible) {
      const pass = encoder.beginComputePass();
      pass.setPipeline(this.shade.pipeline);
      pass.setBindGroup(0, this.shade.group);
      pass.dispatchWorkgroups(Math.ceil(this.visible / 64));
      pass.end();
    }
    for (let first = 0; first === 0 || first < this.visible; first += PER_PASS) {
      const pass = encoder.beginRenderPass({ colorAttachments: [{ view: this.view, loadOp: first ? "load" : "clear", storeOp: "store", clearValue: [0, 0, 0, 0] }] });
      pass.setPipeline(this.paint.pipeline);
      pass.setBindGroup(0, this.paint.group);
      if (this.visible) pass.draw(4, Math.min(PER_PASS, this.visible - first), 0, first);
      pass.end();
    }
    const v = camera.view, z = Math.max(0.01, -v[14]), focal = camera.focal / scale;
    return { center: [frame.width * 0.5 + focal * v[12] / z, frame.height * 0.5 - focal * v[13] / z], radius: focal / z,
      fovy: 2 * Math.atan(0.5 * size[1] / camera.focal), ready: 1, phase: deform.phase, splats: this.visible, captionOpacity: 0, caption: [0, 0, 0, 0] };
  }

  close() { this.worker.terminate(); }
}
