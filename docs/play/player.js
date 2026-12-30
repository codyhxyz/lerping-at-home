// Plays a screensaver over its page, when someone presses Play and not before.
// It draws as many pixels as the window has, at the screen's own rate, and
// stops when it is closed or out of sight.
import { Piece, openDevice } from "./engine.js";

const STYLE = `
.player { width:100vw; height:100vh; height:100dvh; max-width:none; max-height:none; margin:0; padding:0; border:0; color:#fff; background:#000; overflow:hidden }
.player > div { position:relative; width:100%; height:100%; background:#000 }
.player canvas { display:block; width:100%; height:100%; touch-action:none }
.player .turns { cursor:grab } .player .turning { cursor:grabbing }
.player .status { position:absolute; inset:0; display:grid; place-content:center; max-width:none; padding:2rem; text-align:center; pointer-events:none }
.player .status[hidden] { display:none }
.player .bar { position:absolute; inset:auto 0 0; display:flex; flex-wrap:wrap; align-items:center; gap:.6rem .8rem; padding:4rem 1.2rem max(1.2rem,env(safe-area-inset-bottom)); background:linear-gradient(#0000,#000000b3); transition:opacity .3s }
.player .bar ul { display:flex; flex-wrap:wrap; gap:.4rem; margin-right:auto }
.player .bar p { width:100%; max-width:none; font-size:.875rem; color:#ffffffb8 }
.player button { background:#0000008c } .player button:hover { background:#3a3a3cd9 }
.player button[aria-pressed=true] { color:#000; background:#fff }
.player .idle { cursor:none } .player .idle .bar { opacity:0 }
@media (prefers-reduced-motion:reduce) { .player .bar { transition:none } }`;

const make = (tag, props = {}, ...children) => {
  const element = Object.assign(document.createElement(tag), props);
  element.append(...children);
  return element;
};

// LerpTurn and RenderGestures: half a turn for a drag across the short side.
const DEGREES = 180, STOPS_A_PIXEL = 1 / 240, STOPS_A_LINE = 0.1;
function moved([low, high], from, by) {
  if (high - low < 360) return Math.min(Math.max(from + by, low), high);
  return low + (((from + by - low) % 360) + 360) % 360;
}

/// Keeps the motion even. A frame that takes longer than the screen's refresh
/// lands unevenly, so a slow one is shown for two refreshes, or three, down to
/// 30 a second (LerpMetalView.paceIfNeeded). On a graphics chip that cannot
/// hold that either, and only there, it draws fewer pixels.
class Pace {
  every = 1; scale = 1; costs = []; gaps = []; changed = 0; checked = 0;
  check(now) {
    if (now - this.checked < 1000 || this.costs.length < 8) return false;
    this.checked = now;
    const at = (list, share) => list.toSorted((a, b) => a - b)[Math.floor(share * (list.length - 1))];
    const refresh = at(this.gaps, 0.5), cost = at(this.costs, 0.95), slowest = Math.max(1, Math.floor(34 / refresh));
    this.costs = this.costs.slice(-60);
    this.gaps = this.gaps.slice(-120);
    const fits = Math.ceil(cost / (0.85 * refresh));
    const { every, scale } = this;
    if (fits > this.every) {
      this.every = Math.min(fits, slowest);
      if (fits > slowest) this.scale = Math.max(0.35, this.scale * Math.sqrt(0.7 * slowest * refresh / cost));
    } else if (this.every > 1 && now - this.changed > 10_000 && cost < 0.6 * (this.every - 1) * refresh) this.every--;
    if (every === this.every && scale === this.scale) return false;
    this.changed = now;
    this.costs = [];
    return scale !== this.scale;
  }
}

async function play(button) {
  const { play: url, title, look: wanted } = button.dataset, features = button.dataset.features?.split(" ") ?? [];
  const canvas = make("canvas"), status = make("p", { className: "status", role: "status", textContent: "Loading" });
  const looks = make("ul"), credit = make("p"), full = make("button", { textContent: "Full screen" }), done = make("button", { textContent: "Close" });
  const bar = make("div", { className: "bar" }, looks, ...(document.fullscreenEnabled ? [full] : []), done, credit);
  const screen = make("div", {}, canvas, status, bar), dialog = make("dialog", { className: "player", ariaLabel: title }, screen);
  document.body.append(dialog);
  dialog.showModal();
  done.focus();

  let device, piece, closed = false, frame = 0, idle = 0;
  const fail = (error) => { cancelAnimationFrame(frame); screen.classList.remove("idle"); status.textContent = error.message; status.hidden = false; console.error(error); };
  dialog.addEventListener("close", () => {
    closed = true;
    cancelAnimationFrame(frame);
    clearTimeout(idle);
    piece?.close();
    device?.destroy();
    dialog.remove();
    button.focus();
  });
  done.onclick = () => dialog.close();
  full.onclick = () => document.fullscreenElement ? document.exitFullscreen() : screen.requestFullscreen();
  screen.addEventListener("fullscreenchange", () => { full.textContent = document.fullscreenElement ? "Exit full screen" : "Full screen"; });
  const wake = () => {
    screen.classList.remove("idle");
    clearTimeout(idle);
    idle = setTimeout(() => { if (status.hidden && !bar.querySelector(":focus-visible")) screen.classList.add("idle"); }, 2500);
  };
  for (const event of ["pointermove", "pointerdown", "keydown", "focusin"]) screen.addEventListener(event, wake);

  try {
    const response = await fetch(url);
    if (!response.ok) throw new Error(`The screensaver could not be loaded (${response.status}).`);
    const given = await response.json();
    device = await openDevice(features);
    device.lost.then(({ message }) => { if (!closed) fail(new Error(`The graphics chip stopped drawing. ${message}`)); });
    device.addEventListener("uncapturederror", ({ error }) => fail(error));
    const format = navigator.gpu.getPreferredCanvasFormat(), context = canvas.getContext("webgpu");
    // The same numbers in the same color space as the Mac's.
    context.configure({ device, format, colorSpace: "display-p3", alphaMode: "opaque" });
    piece = await Piece.open(device, given, { format, progress: (share) => { status.textContent = `Loading ${Math.round(share * 100)}%`; } });
    if (closed) { piece.close(); return; }
    run(given, context);
  } catch (error) { if (!closed) fail(error); }

  function run(given, context) {
    let look, held = {}, time = 0, last = null, since = 0, busy = false, size = [1, 1], pace = new Pace();
    const seed = Math.random();
    const fit = () => {
      const most = device.limits.maxTextureDimension2D;
      [canvas.width, canvas.height] = size.map((n) => Math.max(1, Math.min(most, Math.round(n * pace.scale))));
    };
    new ResizeObserver(([entry]) => {
      const box = entry.devicePixelContentBoxSize?.[0];
      size = box ? [box.inlineSize, box.blockSize] : [entry.contentRect.width * devicePixelRatio, entry.contentRect.height * devicePixelRatio];
      pace = new Pace();
      fit();
    }).observe(canvas);

    // A preset that only repeats the shader's own look is not a second choice.
    const own = given.looks[0], named = given.looks.slice(1), same = (a, b) => JSON.stringify([a.values, a.drift]) === JSON.stringify([b.values, b.drift]);
    const choices = named.some((other) => same(own, other)) ? named : [{ ...own, name: named.length ? "Original" : null }, ...named];
    const choose = (next) => {
      look = next;
      held = {};
      pace = new Pace();
      fit();
      for (const item of looks.querySelectorAll("button")) item.ariaPressed = String(item.textContent === next.name);
    };
    if (choices.length > 1) looks.append(...choices.map((choice) => make("li", {}, make("button", { textContent: choice.name, onclick: () => choose(choice) }))));
    choose(choices.find(({ name }) => name === wanted) ?? choices.find((choice) => same(own, choice)));
    credit.append(...(given.credit ? [`${given.credit} · `] : []), make("a", { href: given.source, target: "_blank", textContent: "Source" }));
    status.hidden = true;
    wake();
    hands(given.hand, () => piece.values(look, held, time, seed), (values) => { held = { ...held, ...values }; });

    const tick = (now) => {
      frame = requestAnimationFrame(tick);
      // A tab that was hidden, or a page that hung, picks up where it was.
      const gap = Math.min(now - (last ?? now), 100);
      last = now;
      time += gap / 1000;
      if (gap > 0) pace.gaps.push(gap);
      since++;
      if (busy || since < pace.every) return;
      since = 0;
      busy = true;
      const begun = performance.now(), mine = pace;
      try { piece.draw(context.getCurrentTexture().createView(), { width: canvas.width, height: canvas.height, time, seed, look, held }); }
      catch (error) { fail(error); return; }
      device.queue.onSubmittedWorkDone().then(() => { busy = false; mine.costs.push(performance.now() - begun); });
      if (pace.check(now)) fit();
    };
    frame = requestAnimationFrame(tick);
  }

  /// Drag to turn, wheel or pinch to come closer, for a look that has them.
  function hands(ranges, now, set) {
    const by = (changes) => {
      const values = now();
      set(Object.fromEntries(Object.entries(changes).filter(([name]) => ranges[name]).map(([name, amount]) => [name, moved(ranges[name], values[name], amount)])));
    };
    const fingers = new Map(), spread = () => { const [a, b] = fingers.values(); return Math.hypot(a.x - b.x, a.y - b.y); };
    if (ranges.yaw || ranges.pitch) canvas.classList.add("turns");
    canvas.addEventListener("pointerdown", (event) => { canvas.setPointerCapture(event.pointerId); fingers.set(event.pointerId, { x: event.clientX, y: event.clientY }); canvas.classList.add("turning"); });
    canvas.addEventListener("pointermove", (event) => {
      const from = fingers.get(event.pointerId);
      if (!from) return;
      const to = { x: event.clientX, y: event.clientY }, before = fingers.size === 2 && spread();
      fingers.set(event.pointerId, to);
      if (before) { by({ magnify: Math.log2(spread() / before) }); return; }
      const scale = DEGREES / Math.min(canvas.clientWidth, canvas.clientHeight);
      by({ yaw: (to.x - from.x) * scale, pitch: (from.y - to.y) * scale });
    });
    for (const end of ["pointerup", "pointercancel"]) canvas.addEventListener(end, (event) => { fingers.delete(event.pointerId); if (!fingers.size) canvas.classList.remove("turning"); });
    if (ranges.magnify) canvas.addEventListener("wheel", (event) => {
      event.preventDefault();
      // A pinch on a trackpad arrives as a wheel with the control key down.
      by({ magnify: -event.deltaY * (event.deltaMode === WheelEvent.DOM_DELTA_LINE ? STOPS_A_LINE : event.ctrlKey ? 0.01 : STOPS_A_PIXEL) });
    }, { passive: false });
  }
}

for (const button of document.querySelectorAll("button[data-play]")) {
  const features = button.dataset.features?.split(" ") ?? [];
  const adapter = await navigator.gpu?.requestAdapter({ powerPreference: "high-performance" });
  if (!adapter || !features.every((name) => adapter.features.has(name))) {
    button.replaceWith(make("span", { className: "dim", textContent: "This browser can’t play it" }));
    continue;
  }
  document.head.append(make("style", { textContent: STYLE }));
  button.addEventListener("click", () => play(button));
  button.hidden = false;
}
