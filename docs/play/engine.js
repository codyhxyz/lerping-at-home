// Draws a screensaver on a canvas with WebGPU. What it is given was compiled
// from the shader's .metal file by platform/scripts/play.mjs. The rest of what
// the Mac app does each frame is here: the values that drift, the clock, and
// for a 3D capture the splats (splat.js).
import { Splats } from "./splat.js";

const TRIANGLE = `
@vertex fn vertex(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  return vec4f(select(-1.0, 3.0, i == 1u), select(-1.0, 3.0, i == 2u), 0.0, 1.0);
}`;

/// The GPU, or null where the browser has none to offer or lacks something in `features`.
export async function openDevice(features = []) {
  const adapter = await navigator.gpu?.requestAdapter({ powerPreference: "high-performance" });
  if (!adapter || !features.every((name) => adapter.features.has(name))) return null;
  return adapter.requestDevice({ requiredFeatures: features });
}

/// Compiles, and says what the compiler said when it will not.
export async function moduleFor(device, code, label) {
  const module = device.createShaderModule({ code, label });
  const { messages } = await module.getCompilationInfo();
  const errors = messages.filter((m) => m.type === "error");
  if (errors.length) throw new Error(`${label}: ${errors.map((m) => `${m.lineNum}: ${m.message}`).join("\n")}`);
  return module;
}

// LerpParamAnimation, in ShaderParameters.swift: two slow waves out of step,
// started at a place that comes from the parameter's name and the seed.
function drifted(name, { low, high, period }, time, seed) {
  let hash = 0xcbf29ce484222325n;
  for (const byte of new TextEncoder().encode(name)) hash = BigInt.asUintN(64, (hash ^ BigInt(byte)) * 0x100000001b3n);
  const fract = (x) => x - Math.floor(x), turn = 2 * Math.PI, cycles = time / period;
  const a = Math.sin(turn * (cycles + fract(seed * 7 + Number(hash & 0xffffn) / 65536)));
  const b = Math.sin(turn * (cycles * 1.6180339887498949 + fract(seed * 13 + Number((hash >> 16n) & 0xffffn) / 65536)));
  const t = Math.min(Math.max(0.5 + 0.5 * (0.75 * a + 0.25 * b), 0), 1);
  return Array.isArray(low) ? low.map((v, i) => v + (high[i] - v) * t) : low + (high - low) * t;
}

// ClockData.swift: the hour now, and roughly when the sun is up at 40° north.
function clockNow() {
  const now = new Date(), year = now.getFullYear();
  const offset = (month) => new Date(year, month, 1).getTimezoneOffset();
  const saving = (Math.max(offset(0), offset(6)) - now.getTimezoneOffset()) / 60;
  const day = Math.floor((Date.UTC(year, now.getMonth(), now.getDate()) - Date.UTC(year, 0, 0)) / 86_400_000);
  const half = 6.05 + 1.45 * Math.cos(2 * Math.PI * (day - 172) / 365.25);
  return { hourAtZero: now.getHours() + now.getMinutes() / 60 + now.getSeconds() / 3600, sunrise: 12 - half + saving, sunset: 12 + half + saving };
}
/// Gravity on a screen that stands up, which a page takes its own to do.
const UPRIGHT = [0, -1, 0, 0];
export const EQUINOX = { hourAtZero: 0, sunrise: 6, sunset: 18 };

export class Piece {
  /// `piece` is the compiled shader. `progress` hears how much of a capture has arrived, from 0 to 1.
  static async open(device, piece, { format, progress = () => {}, clock = clockNow() }) {
    const self = new Piece();
    const [kind] = piece.data?.split(":") ?? [];
    const [module, splats] = await Promise.all([
      moduleFor(device, piece.wgsl + TRIANGLE, piece.name),
      kind === "splat" ? Splats.open(device, piece, progress) : null,
    ]);
    // Written out, because a layout made from the shader leaves out whatever it does not use.
    const visibility = GPUShaderStage.FRAGMENT;
    self.layout = device.createBindGroupLayout({ entries: [
      ...Object.keys(piece.uniforms).map((number) => ({ binding: Number(number), visibility, buffer: {} })),
      ...piece.textures.map((number) => ({ binding: 10 + number, visibility, texture: {} })),
      ...piece.samplers.map((_, i) => ({ binding: 20 + i, visibility, sampler: {} })),
      ...piece.tables.map((_, i) => ({ binding: 30 + i, visibility, buffer: {} })),
    ] });
    self.pipeline = await device.createRenderPipelineAsync({
      layout: device.createPipelineLayout({ bindGroupLayouts: [self.layout] }), vertex: { module, entryPoint: "vertex" }, fragment: { module, entryPoint: "main", targets: [{ format }] },
    });
    Object.assign(self, { device, piece, splats, clock });
    self.buffers = Object.entries(piece.uniforms).map(([number, { size, fields }]) => ({
      number: Number(number), fields, data: new DataView(new ArrayBuffer(size)),
      buffer: device.createBuffer({ size, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST }),
    }));
    self.samplers = piece.samplers.map(({ filter = "nearest", mip = "nearest", address = "clamp-to-edge" }) =>
      device.createSampler({ magFilter: filter, minFilter: filter, mipmapFilter: mip, addressModeU: address, addressModeV: address }));
    self.tables = piece.tables.map((numbers) => {
      const buffer = device.createBuffer({ size: 4 * numbers.length, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
      device.queue.writeBuffer(buffer, 0, new Float32Array(numbers));
      return buffer;
    });
    // The caption's texture. The page says whose capture it is in words.
    self.blank = device.createTexture({ size: [1, 1], format: "r8unorm", usage: GPUTextureUsage.TEXTURE_BINDING }).createView();
    return self;
  }

  /// A look's values at this moment. `held` are the ones a hand has moved.
  values(look, held, time, seed) {
    const values = { ...look.values };
    for (const [name, drift] of Object.entries(look.drift)) values[name] = drifted(name, drift, time, seed);
    return Object.assign(values, held);
  }

  fill(entry, source) {
    for (const { name, type, offset, length = 1 } of entry.fields) {
      const value = source[name] ?? 0;
      const list = Array.isArray(value) ? value : [value], count = length * Number(type.match(/^vec(\d)/)?.[1] ?? 1);
      for (let i = 0; i < count; i++) {
        if (type === "i32") entry.data.setInt32(offset, Math.round(value), true);
        else entry.data.setFloat32(offset + 4 * i, list[i] ?? 0, true);
      }
    }
    this.device.queue.writeBuffer(entry.buffer, 0, entry.data);
  }

  /// A capture is drawn in the order of its last sort, which is a frame or two
  /// old. This sorts it for the very frame about to be drawn.
  async settle({ look, held, time, seed, ...size }) {
    await this.splats?.settle({ ...size, time, seed, values: this.values(look, held, time, seed) });
  }

  /// Puts one frame on `view`.
  draw(view, { width, height, time, seed, look, held = {} }) {
    const { device, piece, splats } = this;
    const values = this.values(look, held, time, seed);
    const encoder = device.createCommandEncoder();
    const frame = { width, height, time, seed, values };
    const seen = splats?.encode(encoder, frame);
    for (const entry of this.buffers) {
      if (entry.number === 0) this.fill(entry, { gravityDir: UPRIGHT, ...values, resolution: [width, height], time, seed });
      else if (splats) this.fill(entry, seen);
      else this.fill(entry, (values.clock ?? -1) >= 0 ? { ...EQUINOX, hourAtZero: values.clock } : this.clock);
    }
    const entries = [
      ...this.buffers.map(({ number, buffer }) => ({ binding: number, resource: { buffer } })),
      ...piece.textures.map((number) => ({ binding: 10 + number, resource: number === 1 ? splats.view : this.blank })),
      ...this.samplers.map((resource, i) => ({ binding: 20 + i, resource })),
      ...this.tables.map((buffer, i) => ({ binding: 30 + i, resource: { buffer } })),
    ];
    const pass = encoder.beginRenderPass({ colorAttachments: [{ view, loadOp: "clear", storeOp: "store", clearValue: [0, 0, 0, 1] }] });
    pass.setPipeline(this.pipeline);
    pass.setBindGroup(0, device.createBindGroup({ layout: this.layout, entries }));
    pass.draw(3);
    pass.end();
    device.queue.submit([encoder.finish()]);
  }

  close() { this.splats?.close(); }
}
