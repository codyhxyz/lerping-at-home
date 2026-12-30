// The homepage's screen. It plays each collection's clip in turn, or the one
// whose poster is under the pointer or has the keyboard's focus.
const FADE = 1.2; // seconds, as in the stylesheet
const stage = document.querySelector(".stage");
const posters = [...stage.querySelectorAll("a[data-video]")];
const caption = stage.querySelector(".playing");
const button = caption.querySelector("button");
let [front, back] = stage.querySelectorAll("video");
let current = posters[0], held = null, turn = 0;
let paused = matchMedia("(prefers-reduced-motion: reduce)").matches;

function play(video) {
  // A browser saving power may refuse. The button then says what is true.
  video.play().catch((error) => { if (error.name === "NotAllowedError") setPaused(true); });
}
function setPaused(value) {
  paused = value;
  button.textContent = paused ? "Play" : "Pause";
  if (paused) front.pause(); else play(front);
}
async function show(poster) {
  const mine = ++turn;
  const { video, still, name, href } = poster.dataset;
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
  const link = caption.querySelector("a");
  link.textContent = name;
  link.href = href;
}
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
  poster.addEventListener("focus", () => { if (poster.matches(":focus-visible")) hold(); });
  poster.addEventListener("pointerleave", () => { held = null; });
  poster.addEventListener("blur", () => { held = null; });
}
button.addEventListener("click", () => setPaused(!paused));
button.hidden = false;
setPaused(paused);
