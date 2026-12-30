// A poster plays while the pointer is on it, or while it has the keyboard's
// focus. Its clip starts on the frame the poster is, so nothing jumps.
const still = matchMedia("(prefers-reduced-motion: reduce)");

for (const link of document.querySelectorAll(".posters a:has(img[data-clip])")) {
  const poster = link.querySelector("img[data-clip]");
  let video = null, soon = 0;
  const start = () => {
    if (video || still.matches) return;
    clearTimeout(soon);
    // Not for a pointer on its way across.
    soon = setTimeout(() => {
      const mine = video = Object.assign(document.createElement("video"), { muted: true, loop: true, playsInline: true, src: poster.dataset.clip });
      poster.after(mine);
      mine.addEventListener("playing", () => { if (mine === video) mine.className = "on"; }, { once: true });
      mine.play().catch((error) => { if (mine === video) throw error; });
    }, 100);
  };
  const stop = () => {
    clearTimeout(soon);
    if (!video) return;
    const mine = video, shown = getComputedStyle(mine).opacity !== "0";
    video = null;
    mine.className = "";
    if (shown) mine.addEventListener("transitionend", () => mine.remove(), { once: true });
    else mine.remove();
  };
  link.addEventListener("pointerenter", (event) => { if (event.pointerType === "mouse") start(); });
  link.addEventListener("pointerleave", () => { if (!link.matches(":focus-visible")) stop(); });
  link.addEventListener("focus", () => { if (link.matches(":focus-visible")) start(); });
  link.addEventListener("blur", () => { if (!link.matches(":hover")) stop(); });
}
