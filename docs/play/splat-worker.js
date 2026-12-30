// Fetches a capture, unpacks it, and keeps it sorted back to front, away from
// the page's own thread. The file is the one the Mac app ships, as
// scripts/splat-convert.py writes it and LerpSplatAsset.load reads it.

let count = 0, xyz, depth, keys;
const bins = new Uint32Array(65536);

async function fetched(url, size) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`The capture could not be loaded (${response.status}).`);
  const bytes = new Uint8Array(size), reader = response.body.getReader();
  let at = 0;
  for (let told = 0; ;) {
    const { done, value } = await reader.read();
    if (done) break;
    bytes.set(value, at);
    at += value.length;
    if (at - told > size / 100) { told = at; postMessage({ progress: at / size }); }
  }
  if (at !== size) throw new Error("The capture arrived incomplete.");
  return bytes;
}

async function open(url, size) {
  const file = await fetched(url, size), head = new DataView(file.buffer);
  const u32 = (at) => head.getUint32(at, true), f32 = (at) => head.getFloat32(at, true);
  const version = u32(4);
  if (u32(0) !== 0x4c50534c || (version !== 1 && version !== 2) || !(u32(12) & 1)) throw new Error("The capture is not a kind this page can read.");
  count = u32(8);
  const n = count, extra = version === 2 ? u32(44) : 0;
  const coeffs = version === 2 ? u32(84) : 0, palette = version === 2 ? u32(88) : 0;
  const rotation = version === 2 ? Array.from({ length: 9 }, (_, i) => f32(48 + 4 * i)) : [1, 0, 0, 0, 1, 0, 0, 0, 1];
  const book = new Float32Array(256);
  if (version === 2) for (let i = 0; i < 256; i++) book[i] = f32(92 + 4 * i);
  const packed = new Blob([file.subarray(48 + extra)]).stream().pipeThrough(new DecompressionStream("deflate-raw"));
  const planes = new Uint8Array(await new Response(packed).arrayBuffer());

  // Every value of one kind, then the next: x, y, z as floats, then a byte each
  // of colour, opacity, scale and rotation.
  xyz = new Float32Array(planes.buffer, 0, 3 * n).slice();
  depth = new Float32Array(n);
  keys = new Uint16Array(n);
  const byte = (plane) => planes.subarray((12 + plane) * n, (13 + plane) * n);
  const [r, g, b, a, sx, sy, sz, qw, qx, qy, qz] = Array.from({ length: 11 }, (_, i) => byte(i));
  const positions = new Float32Array(4 * n), covariances = new Float32Array(8 * n), colors = new Uint8Array(4 * n);
  const scale = Float64Array.from({ length: 256 }, (_, i) => Math.exp(-10 + i * 12 / 255) ** 2);
  for (let i = 0; i < n; i++) {
    positions[4 * i] = xyz[i]; positions[4 * i + 1] = xyz[n + i]; positions[4 * i + 2] = xyz[2 * n + i];
    positions[4 * i + 3] = a[i] / 255;
    colors[4 * i] = r[i]; colors[4 * i + 1] = g[i]; colors[4 * i + 2] = b[i]; colors[4 * i + 3] = a[i];
    let w = qw[i] / 127.5 - 1, x = qx[i] / 127.5 - 1, y = qy[i] / 127.5 - 1, z = qz[i] / 127.5 - 1;
    const length = Math.hypot(w, x, y, z);
    if (length > 1e-6) { w /= length; x /= length; y /= length; z /= length; } else { w = 1; x = y = z = 0; }
    const xx = scale[sx[i]], yy = scale[sy[i]], zz = scale[sz[i]];
    const m00 = 1 - 2 * (y * y + z * z), m01 = 2 * (x * y - z * w), m02 = 2 * (x * z + y * w);
    const m10 = 2 * (x * y + z * w), m11 = 1 - 2 * (x * x + z * z), m12 = 2 * (y * z - x * w);
    const m20 = 2 * (x * z - y * w), m21 = 2 * (y * z + x * w), m22 = 1 - 2 * (x * x + y * y);
    covariances[8 * i] = m00 * m00 * xx + m01 * m01 * yy + m02 * m02 * zz;
    covariances[8 * i + 1] = m00 * m10 * xx + m01 * m11 * yy + m02 * m12 * zz;
    covariances[8 * i + 2] = m00 * m20 * xx + m01 * m21 * yy + m02 * m22 * zz;
    covariances[8 * i + 3] = m10 * m10 * xx + m11 * m11 * yy + m12 * m12 * zz;
    covariances[8 * i + 4] = m10 * m20 * xx + m11 * m21 * yy + m12 * m22 * zz;
    covariances[8 * i + 5] = m20 * m20 * xx + m21 * m21 * yy + m22 * m22 * zz;
  }
  const labels = new Uint32Array(coeffs ? n : 1), entries = new Uint8Array(Math.max(4, Math.ceil(palette * coeffs * 3 / 4) * 4));
  if (coeffs) {
    const [low, middle, high] = [byte(11), byte(12), byte(13)];
    for (let i = 0; i < n; i++) labels[i] = low[i] | middle[i] << 8 | high[i] << 16;
    entries.set(planes.subarray(26 * n, 26 * n + palette * coeffs * 3));
  }
  postMessage({ opened: { count, coeffs, rotation, positions, covariances, colors, labels, palette: entries, book } },
    [positions, covariances, colors, labels, entries, book].map((array) => array.buffer));
}

// The two deformations that change the order (LerpSplatDeform.apply).
const hash = (x) => { let v = (Math.imul(x, 747796405) + 2891336453) >>> 0; v = Math.imul((v >>> ((v >>> 28) + 4)) ^ v, 277803737) >>> 0; return ((v >>> 22) ^ v) >>> 0; };
const unit = (x) => (hash(x) >>> 8) / 16777216;
function scatter(phase, height) {
  const w = phase < 0.45 ? 0 : phase < 0.65 ? (phase - 0.45) / 0.2 : phase < 0.72 ? 1 : 1 - (phase - 0.72) / 0.28;
  const x = Math.min(1, Math.max(0, (w * 1.6 - 0.3 - height) / 0.3));
  return x * x * (3 - 2 * x);
}
function moved({ mode, time, amount, phase }, x, y, z, i, out) {
  out[0] = x; out[1] = y; out[2] = z;
  if (mode === 3) {
    const a = amount * 4 * y * Math.sin(time * 0.35), c = Math.cos(a), s = Math.sin(a);
    out[0] = c * x + s * z; out[2] = -s * x + c * z;
  } else {
    const e = scatter(phase, Math.min(1, Math.max(0, (y + 1) * 0.5)));
    if (e <= 0) return;
    const a = unit(i * 3) * 2 * Math.PI, up = unit(i * 3 + 1) * 2 - 1, r = Math.sqrt(Math.max(0, 1 - up * up));
    const far = (0.4 + 1.2 * unit(i * 3 + 2)) * amount * 10;
    out[0] += r * Math.cos(a) * far * e; out[1] += (up * far + 0.6 * far) * e; out[2] += r * Math.sin(a) * far * e;
  }
}

/// Farthest first, by a 16-bit counting sort, leaving out what is behind the
/// camera or well outside the frame (SplatData.sort).
function sort({ view: v, focal, size, near, deform }, order) {
  const n = count, halfW = size[0] * 0.5 / focal * 1.25, halfH = size[1] * 0.5 / focal * 1.25;
  const moves = deform.mode === 3 || deform.mode === 4, p = [0, 0, 0];
  let low = Infinity, high = -Infinity;
  for (let i = 0; i < n; i++) {
    let x = xyz[i], y = xyz[n + i], z = xyz[2 * n + i];
    if (moves) { moved(deform, x, y, z, i, p); [x, y, z] = p; }
    const d = -(v[2] * x + v[6] * y + v[10] * z + v[14]);
    depth[i] = -1;
    if (d < near) continue;
    if (Math.abs(v[0] * x + v[4] * y + v[8] * z + v[12]) > d * halfW + 0.5) continue;
    if (Math.abs(v[1] * x + v[5] * y + v[9] * z + v[13]) > d * halfH + 0.5) continue;
    depth[i] = d;
    if (d < low) low = d;
    if (d > high) high = d;
  }
  if (high < low) return 0;
  const k = 65535 / Math.max(1e-6, high - low);
  bins.fill(0);
  for (let i = 0; i < n; i++) if (depth[i] >= 0) bins[keys[i] = Math.trunc((high - depth[i]) * k)]++;
  let total = 0;
  for (let i = 0; i < 65536; i++) { const here = bins[i]; bins[i] = total; total += here; }
  for (let i = 0; i < n; i++) if (depth[i] >= 0) order[bins[keys[i]]++] = i;
  return total;
}

onmessage = async ({ data }) => {
  try {
    if (data.url) return await open(data.url, data.size);
    const order = data.order ?? new Uint32Array(count), visible = sort(data.camera, order);
    postMessage({ order, visible, id: data.id }, [order.buffer]);
  } catch (error) { postMessage({ error: error.message }); }
};
