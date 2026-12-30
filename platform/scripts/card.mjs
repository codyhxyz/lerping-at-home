import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

// The 1200x630 picture a shared link unfurls to: the whole poster at one side,
// the title and summary beside it. Drawn once on the maintainer's Mac, when a
// listing is seeded or approved, by the JavaScript canvas inside `sips`, which
// every Mac has.
const draw = (text) => `
const WIDTH = 1200, HEIGHT = 630, text = ${JSON.stringify(text)}, poster = sips.images[0];
const c = new Canvas(WIDTH, HEIGHT);
c.fillStyle = "#f7f5ef"; c.fillRect(0, 0, WIDTH, HEIGHT);
let left = 80;
if (poster) { c.drawImage(poster, 0, 0, 420, HEIGHT); left = 480; }
const room = WIDTH - 64 - left;
function lines(string, font, most) {
  c.font = font;
  const fits = (s) => c.measureText(s).width <= room, out = [];
  // A word longer than the line is cut by character.
  const words = string.split(/\\s+/).flatMap((word) => fits(word) ? [word] : Array.from(word));
  const glue = string.split(/\\s+/).every(fits) ? " " : "";
  for (const word of words) {
    const joined = out.length ? out[out.length - 1] + glue + word : word;
    if (out.length && fits(joined)) out[out.length - 1] = joined; else out.push(word);
  }
  if (out.length > most) {
    let last = out[most - 1];
    while (last && !fits(last + "\\u2026")) last = Array.from(last).slice(0, -1).join("");
    out.splice(most - 1, out.length, last + "\\u2026");
  }
  return out;
}
function write(rows, color, y, step) {
  c.fillStyle = color;
  for (const row of rows) { c.fillText(row, left, y); y += step; }
  return y;
}
let y = write(lines(text.title, "76px Georgia", 3), "#222522", 150, 84) - 84 + 64;
y = write(lines("By " + text.owner, "30px HelveticaNeue", 1), "#575d55", y, 40) + 14;
if (text.summary) write(lines(text.summary, "30px HelveticaNeue", 3), "#222522", y, 42);
write(lines("Lerping@Home \\u00b7 Screensavers for Mac", "28px HelveticaNeue-Bold", 1), "#222522", HEIGHT - 56, 0);
new Output(c, "card.jpg", "public.jpeg").addToQueue();
`;

export function makeCard({ title, summary, owner, poster }) {
  const dir = mkdtempSync(join(tmpdir(), "lerping-card-"));
  try {
    const script = join(dir, "card.js"), picture = join(dir, "poster.jpg");
    writeFileSync(script, draw({ title, summary, owner }));
    if (poster) writeFileSync(picture, poster);
    execFileSync("/usr/bin/sips", ["-j", script, ...(poster ? [picture] : []), "-o", dir + "/"], { stdio: ["ignore", "ignore", "pipe"] });
    return readFileSync(join(dir, "card.jpg"));
  } finally { rmSync(dir, { recursive: true, force: true }); }
}
