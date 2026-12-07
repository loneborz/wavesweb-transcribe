// Shared by the homepage and the Journal: the theme toggle and the floating nav.
(function () {
  var root = document.documentElement;
  var button = document.querySelector("[data-theme-toggle]");
  var meta = document.querySelector('meta[name="theme-color"]');

  function sync() {
    var dark = root.getAttribute("data-theme") === "dark";
    button.setAttribute("aria-pressed", dark ? "true" : "false");
    meta.content = dark ? "#171214" : "#f3f0ea";
  }
  button.addEventListener("click", function () {
    var next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
    // Switch with transitions off, so the change lands at once.
    root.classList.add("theme-switching");
    root.setAttribute("data-theme", next);
    getComputedStyle(root).colorScheme;
    root.classList.remove("theme-switching");
    try { localStorage.setItem("lt-theme", next); } catch (e) {}
    sync();
  });
  sync();

  // The pill moves out of the way while reading down and comes back on the way
  // up, as on wavesweb.nl. Keyboard focus always brings it back. Reduced motion
  // keeps it in place.
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  var nav = document.querySelector(".nav");
  var last = window.scrollY;
  window.addEventListener("scroll", function () {
    var y = window.scrollY;
    if (Math.abs(y - last) < 6) return;
    root.classList.toggle("nav-away", y > last && y > 160);
    last = y;
  }, { passive: true });
  nav.addEventListener("focusin", function () { root.classList.remove("nav-away"); });
})();
