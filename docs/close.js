// Escape closes a collection or a screensaver. It goes back to the page it was
// opened from, or, for someone who arrived from elsewhere, to what lists it.
const { up } = document.currentScript.dataset;
addEventListener("keydown", (event) => {
  // The player closes itself, and a held key should close one thing.
  if (event.key !== "Escape" || event.repeat || document.querySelector("dialog[open]") || event.target.matches?.("input")) return;
  event.preventDefault(); // Safari would leave full screen
  if (window.navigation?.canGoBack) history.back();
  else location.replace(up);
});
