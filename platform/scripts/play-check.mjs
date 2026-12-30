import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { basename, extname, join } from "node:path";
import { fileURLToPath } from "node:url";

// Draws screensavers in a real browser, without a window, and compares each
// look with the picture the Mac app drew of the same moment.

const DOCS = fileURLToPath(new URL("../../docs/", import.meta.url));
const CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";

const PAGE = `<!doctype html><script type="module">
import { EQUINOX, Piece, openDevice } from "/play/engine.js";
const device = await openDevice(["subgroups", "shader-f16"]);
const lost = [];
device.addEventListener("uncapturederror", ({ error }) => lost.push(error.message));

async function pixels(texture, width, height) {
  const row = Math.ceil(width * 4 / 256) * 256;
  const buffer = device.createBuffer({ size: row * height, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ });
  const encoder = device.createCommandEncoder();
  encoder.copyTextureToBuffer({ texture }, { buffer, bytesPerRow: row }, [width, height]);
  device.queue.submit([encoder.finish()]);
  await buffer.mapAsync(GPUMapMode.READ);
  const from = new Uint8Array(buffer.getMappedRange()), to = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) to.set(from.subarray(y * row, y * row + width * 4), y * width * 4);
  buffer.destroy();
  return to;
}
async function native(url, width, height) {
  const response = await fetch(url);
  if (!response.ok) throw new Error("no native picture at " + url);
  // The numbers in the file, as they are: both sides mean Display P3.
  const bitmap = await createImageBitmap(await response.blob(), { colorSpaceConversion: "none" });
  const context = new OffscreenCanvas(width, height).getContext("2d");
  context.drawImage(bitmap, 0, 0);
  return context.getImageData(0, 0, width, height).data;
}
/// How far apart two pictures are, 0 to 255: pixel by pixel, and again with
/// each 8 by 8 block averaged, which leaves out the grain of a dither.
function apart(a, b, width, height) {
  let sum = 0, blocks = 0, worst = 0, n = 0;
  for (let i = 0; i < a.length; i += 4) for (let c = 0; c < 3; c++) sum += Math.abs(a[i + c] - b[i + c]);
  for (let y = 0; y + 8 <= height; y += 8) for (let x = 0; x + 8 <= width; x += 8) for (let c = 0; c < 3; c++) {
    let d = 0;
    for (let v = 0; v < 8; v++) for (let u = 0; u < 8; u++) { const i = 4 * ((y + v) * width + x + u) + c; d += a[i] - b[i]; }
    d = Math.abs(d / 64);
    blocks += d; n++;
    if (d > worst) worst = d;
  }
  return { pixel: sum / (width * height * 3), block: blocks / n, worst };
}
async function png(data, width, height) {
  const canvas = new OffscreenCanvas(width, height);
  canvas.getContext("2d").putImageData(new ImageData(data, width, height), 0, 0);
  const bytes = new Uint8Array(await (await canvas.convertToBlob()).arrayBuffer());
  let text = "";
  for (let i = 0; i < bytes.length; i += 32768) text += String.fromCharCode(...bytes.subarray(i, i + 32768));
  return btoa(text);
}

window.check = async (name, { width, height, time, seed, pace, show }) => {
  const started = performance.now(), piece = await (await fetch("/pieces/" + name + ".json")).json();
  const item = await Piece.open(device, piece, { format: "rgba8unorm", clock: EQUINOX });
  const opened = performance.now() - started, looks = [];
  const canvas = (w, h) => device.createTexture({ size: [w, h], format: "rgba8unorm", usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC });
  const texture = canvas(width, height);
  for (const [i, look] of piece.looks.entries()) {
    const frame = { width, height, time, seed, look, held: {} };
    await item.settle(frame);
    item.draw(texture.createView(), frame);
    const mine = await pixels(texture, width, height);
    const theirs = await native("/natives/" + name + (i ? "--" + (i - 1) : "") + ".png", width, height);
    const result = { look: look.name, ...apart(mine, theirs, width, height) };
    if (result.block > show) result.png = await png(mine, width, height);
    looks.push(result);
  }
  texture.destroy();
  // What a frame costs, at the size of a real window: the worst look of them.
  let cost = 0;
  if (pace) {
    const big = canvas(pace.width, pace.height), view = big.createView();
    for (const look of piece.looks) {
      const at = (i) => ({ ...pace, time: time + i / 60, seed, look, held: {} });
      await item.settle(at(0));
      for (let i = 0; i < 3; i++) item.draw(view, at(i));
      await device.queue.onSubmittedWorkDone();
      const begun = performance.now();
      let frames = 0;
      while (frames < 24 && performance.now() - begun < 400) {
        for (let i = 0; i < 4; i++) item.draw(view, at(frames++));
        await device.queue.onSubmittedWorkDone();
      }
      cost = Math.max(cost, (performance.now() - begun) / frames);
    }
    big.destroy();
  }
  item.close();
  if (lost.length) throw new Error(lost.splice(0).join("\\n"));
  return { opened, cost, looks };
};
window.ready = true;
</script>`;

/// Serves the page, the engine, `pieces` by name, the app's pictures, and what
/// `captures` says a capture's file is.
function serve(pieces, natives, captures) {
  const server = createServer((request, response) => {
    const { pathname } = new URL(request.url, "http://localhost"), [, folder, name] = pathname.split("/");
    const send = (body, type) => response.writeHead(200, { "content-type": type }).end(body);
    try {
      if (pathname === "/") return send(PAGE, "text/html");
      if (folder === "pieces") return send(JSON.stringify(pieces.get(basename(name, ".json"))), "application/json");
      if (extname(name) === ".lsplat") return send(readFileSync(captures(name)), "application/octet-stream");
      if (folder === "play") return send(readFileSync(join(DOCS, "play", basename(name))), "text/javascript");
      return send(readFileSync(join(natives, basename(name))), "image/png");
    } catch { return response.writeHead(404).end(); }
  });
  return new Promise((resolve) => server.listen(0, "127.0.0.1", () => resolve(server)));
}

/// Chrome with no window and a profile of its own, driven over its debugging port.
export async function openBrowser() {
  const profile = mkdtempSync(join(tmpdir(), "lerping-play-"));
  const chrome = spawn(CHROME, ["--headless=new", "--remote-debugging-port=0", `--user-data-dir=${profile}`, "--no-first-run",
    "--no-default-browser-check", "--enable-gpu", "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
  const url = await new Promise((resolve, reject) => {
    let text = "";
    chrome.stderr.on("data", (part) => { text += part; const found = text.match(/ws:\/\/\S+/); if (found) resolve(found[0]); });
    chrome.on("exit", () => reject(new Error(`Chrome would not start: ${text}`)));
    chrome.on("error", reject);
  });
  const socket = new WebSocket(url), waiting = new Map(), heard = [];
  await new Promise((resolve) => { socket.onopen = resolve; });
  let last = 0;
  socket.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    if (message.id) { const { resolve, reject } = waiting.get(message.id); waiting.delete(message.id); message.error ? reject(new Error(message.error.message)) : resolve(message.result); }
    else heard.push(message);
  };
  const send = (method, params = {}, sessionId) => new Promise((resolve, reject) => {
    waiting.set(++last, { resolve, reject });
    socket.send(JSON.stringify({ id: last, method, params, sessionId }));
  });
  async function page(at, size = { width: 1280, height: 800 }) {
    const { targetId } = await send("Target.createTarget", { url: "about:blank" });
    const { sessionId } = await send("Target.attachToTarget", { targetId, flatten: true });
    const call = (method, params) => send(method, params, sessionId);
    await Promise.all([call("Page.enable"), call("Runtime.enable"), call("Log.enable"),
      call("Emulation.setDeviceMetricsOverride", { ...size, deviceScaleFactor: size.scale ?? 1, mobile: Boolean(size.mobile) })]);
    async function run(expression) {
      const { result, exceptionDetails } = await call("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true, userGesture: true });
      if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
      return result.value;
    }
    async function until(expression, seconds = 20) {
      for (const end = Date.now() + seconds * 1000; Date.now() < end;) {
        if (await run(expression)) return;
        await new Promise((resolve) => setTimeout(resolve, 50));
      }
      throw new Error(`Never happened: ${expression}\n${JSON.stringify(heard.filter((m) => /exception|entryAdded|consoleAPI/i.test(m.method)).map((m) => m.params)).slice(0, 2000)}`);
    }
    await call("Page.navigate", { url: at });
    return { call, run, until, heard: () => heard.filter((m) => m.sessionId === sessionId) };
  }
  async function close() {
    const gone = new Promise((resolve) => chrome.on("exit", resolve));
    send("Browser.close");
    await gone;
    socket.close();
    rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
  }
  return { page, close };
}

/// `pieces` maps a shader's name to what the browser is given for it. Resolves
/// to the result for each, or `{ error }`. With `pace`, a size, each result also
/// says how many milliseconds the slowest look's frame takes there.
export async function checkAll(pieces, { natives, captures, shots, frame, pace, show = 1.5, heard = () => {} }) {
  const server = await serve(pieces, natives, captures), browser = await openBrowser();
  const results = new Map();
  try {
    const page = await browser.page(`http://localhost:${server.address().port}/`);
    await page.until("window.ready");
    for (const name of pieces.keys()) {
      const result = await page.run(`check(${JSON.stringify(name)}, ${JSON.stringify({ ...frame, pace, show })})`).catch((error) => ({ error: error.message }));
      for (const [i, look] of (result.looks ?? []).entries()) {
        if (look.png) writeFileSync(join(shots, `${name}${i ? `--${i - 1}` : ""}.png`), Buffer.from(look.png, "base64"));
        delete look.png;
      }
      results.set(name, result);
      heard(name, result);
    }
  } finally { await browser.close(); server.close(); }
  return results;
}
