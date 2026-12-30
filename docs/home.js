// The homepage's screen. It plays each collection's clip in turn, or the one
// whose poster is under the pointer or has the keyboard's focus. That poster
// says what is playing and can pause it.
const FADE = 1.2; // seconds, as in the stylesheet
const stage = document.querySelector(".stage");
const strip = stage.querySelector(".strip");
const posters = [...strip.querySelectorAll("li[data-video]")];
const buttons = strip.querySelectorAll(".now button");
const ICONS = { Pause: "M7 5v10M13 5v10", Play: "M7 5v10l8.5-5z" };
let [front, back] = stage.querySelectorAll("video");
let current = posters[0], held = null, turn = 0, moved = false;
let paused = matchMedia("(prefers-reduced-motion: reduce)").matches;

function play(video) {
  // A browser saving power may refuse. The button then says what is true.
  video.play().catch((error) => { if (error.name === "NotAllowedError") setPaused(true); });
}
function setPaused(value) {
  paused = value;
  for (const button of buttons) {
    button.ariaLabel = paused ? "Play" : "Pause";
    button.querySelector("path").setAttribute("d", ICONS[button.ariaLabel]);
  }
  if (paused) front.pause(); else play(front);
}
async function show(poster) {
  const mine = ++turn;
  const { video, still } = poster.dataset;
  const picture = new Image();
  picture.src = still;
  await picture.decode();
  if (mine !== turn) return;
  // The new one fades in over the old one, which stays where it is.
  [front, back] = [back, front];
  front.className = "";
  front.poster = still;
  front.src = video;
  front.getBoundingClientRect();
  front.className = "on";
  back.className = "under";
  if (!paused) play(front);
  current.classList.remove("current");
  poster.classList.add("current");
  current = poster;
  if (!moved) follow();
}
// On a phone the posters run past the screen. The one that is playing comes
// into view, until someone moves them.
function follow() {
  const { left, right } = current.getBoundingClientRect(), margin = parseFloat(getComputedStyle(strip).paddingLeft);
  const by = left < margin ? left - margin : Math.max(0, right + margin - strip.clientWidth);
  if (by) strip.scrollBy({ left: by, behavior: "smooth" });
}
for (const event of ["touchmove", "wheel"]) strip.addEventListener(event, () => { moved = true; }, { passive: true, once: true });
const next = () => held ?? posters[(posters.indexOf(current) + 1) % posters.length];

for (const video of [front, back]) {
  let leaving = null;
  video.addEventListener("timeupdate", () => {
    if (video !== front || leaving === video.src || !(video.currentTime > video.duration - FADE)) return;
    leaving = video.src;
    show(next()).finally(() => { leaving = null; });
  });
  video.addEventListener("transitionend", () => { if (video === front) back.pause(); });
}
for (const poster of posters) {
  // Not for a pointer on its way across.
  const hold = () => { held = poster; setTimeout(() => { if (held === poster && poster !== current) show(poster); }, 150); };
  poster.addEventListener("pointerenter", (event) => { if (event.pointerType === "mouse") hold(); });
  poster.addEventListener("focusin", ({ target }) => { if (target.matches(":focus-visible")) hold(); });
  poster.addEventListener("pointerleave", () => { held = null; });
  poster.addEventListener("focusout", () => { held = null; });
}
for (const button of buttons) {
  button.addEventListener("click", () => setPaused(!paused));
  button.hidden = false;
}
setPaused(paused);
