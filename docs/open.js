// Nothing tells a page that no app answered its link, so pressing the button
// also shows where to get one.
document.querySelector("[data-open]").addEventListener("click", () => { document.getElementById("unopened").hidden = false; });
