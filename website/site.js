// Shared by every page: the theme toggle, the menu and the floating nav.
// The pages under /nl/ are in Dutch; the labels set here follow the page's language.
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

  // Phones: the links open inside the pill, as on wavesweb.nl. Escape, a click or
  // focus elsewhere, a chosen link and a wider screen close it.
  var nav = document.querySelector(".nav");
  var menuButton = nav.querySelector("[data-nav-toggle]");
  var menuLabels = root.lang === "nl" ? ["Menu openen", "Menu sluiten"] : ["Open menu", "Close menu"];
  var menuOpen = false;
  function setMenu(open) {
    menuOpen = open;
    nav.classList.toggle("nav-open", open);
    menuButton.setAttribute("aria-expanded", open ? "true" : "false");
    menuButton.setAttribute("aria-label", menuLabels[open ? 1 : 0]);
  }
  menuButton.addEventListener("click", function () { setMenu(!menuOpen); });
  document.getElementById("nav-menu").addEventListener("click", function (e) {
    if (e.target.closest("a")) setMenu(false);
  });
  document.addEventListener("keydown", function (e) {
    if (e.key === "Escape" && menuOpen) { setMenu(false); menuButton.focus(); }
  });
  document.addEventListener("pointerdown", function (e) {
    if (menuOpen && !nav.contains(e.target)) setMenu(false);
  });
  nav.addEventListener("focusout", function (e) {
    if (menuOpen && e.relatedTarget && !nav.contains(e.relatedTarget)) setMenu(false);
  });
  matchMedia("(max-width: 859px)").addEventListener("change", function (e) { if (!e.matches) setMenu(false); });

  // The pill moves out of the way while reading down and comes back on the way
  // up, as on wavesweb.nl. Keyboard focus always brings it back. Reduced motion
  // keeps it in place.
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  var last = window.scrollY;
  window.addEventListener("scroll", function () {
    var y = window.scrollY;
    if (Math.abs(y - last) < 6) return;
    root.classList.toggle("nav-away", !menuOpen && y > last && y > 160);
    last = y;
  }, { passive: true });
  nav.addEventListener("focusin", function () { root.classList.remove("nav-away"); });
})();

// The questions on both homepages and both FAQ pages: a button opens and closes its own
// answer. The state is aria-expanded; styles.css does the rest.
document.querySelectorAll(".faq-question").forEach(function (button) {
  button.addEventListener("click", function () {
    button.setAttribute("aria-expanded", button.getAttribute("aria-expanded") === "true" ? "false" : "true");
  });
});

// Homepage: the four steps in the hero and the bookmarks in the interview card.
// Tabs with the arrow keys, Home and End.
document.querySelectorAll("[data-steps]").forEach(function (root) {
  var tabs = Array.prototype.slice.call(root.querySelectorAll('[role="tab"]'));
  function select(tab) {
    tabs.forEach(function (t) {
      var on = t === tab;
      t.setAttribute("aria-selected", on ? "true" : "false");
      t.tabIndex = on ? 0 : -1;
      t.getAttribute("aria-controls").split(" ").forEach(function (id) {
        document.getElementById(id).hidden = !on;
      });
    });
  }
  tabs.forEach(function (t, i) {
    t.addEventListener("click", function () { select(t); });
    t.addEventListener("keydown", function (e) {
      var n = {
        ArrowRight: i + 1, ArrowDown: i + 1, ArrowLeft: i - 1, ArrowUp: i - 1,
        Home: 0, End: tabs.length - 1
      }[e.key];
      if (n === undefined) return;
      e.preventDefault();
      n = tabs[(n + tabs.length) % tabs.length];
      select(n);
      n.focus();
    });
  });
});

// Homepage: the hero's other captures (of the theme in use) are fetched and decoded
// once the page has loaded, so the first switch fades as smoothly as the next ones.
window.addEventListener("load", function () {
  document.querySelectorAll(".steps img").forEach(function (img) {
    if (getComputedStyle(img).display === "none") return;
    img.loading = "eager";
    if (img.decode) img.decode().catch(function () {});
  });
});

// Homepage: the recording card. Its lines roll and its clock runs while it is on
// screen, until the visitor presses Stop. Reduced motion starts it stopped.
(function () {
  var root = document.querySelector("[data-rec]");
  if (!root || !("IntersectionObserver" in window)) return;
  var button = root.querySelector("[data-rec-toggle]");
  var time = root.querySelector("[data-rec-time]");
  var seconds = 724, timer = null, seen = false;
  var labels = document.documentElement.lang === "nl"
    ? ["Zet de bewegende lijnen stil", "Laat de lijnen bewegen"]
    : ["Stop the moving lines", "Let the lines move"];
  var wanted = !matchMedia("(prefers-reduced-motion: reduce)").matches;
  function update() {
    var on = wanted && seen;
    root.toggleAttribute("data-on", on);
    button.setAttribute("aria-label", labels[wanted ? 0 : 1]);
    clearInterval(timer);
    if (on) timer = setInterval(function () {
      seconds += 1;
      time.textContent = Math.floor(seconds / 60) + ":" + String(seconds % 60).padStart(2, "0");
    }, 1000);
  }
  button.addEventListener("click", function () { wanted = !wanted; update(); });
  new IntersectionObserver(function (entries) {
    seen = entries[entries.length - 1].isIntersecting;
    update();
  }).observe(root);
  update();
})();

// Homepage: the Live card. Its first sentence always stands there; the words after it come
// in one by one, once, when the card comes into view. That takes under five seconds, and then
// it stands still. Reduced motion shows everything at once.
(function () {
  var root = document.querySelector("[data-live]");
  if (!root || !("IntersectionObserver" in window)) return;
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  var count = 0;
  root.querySelectorAll("[data-words]").forEach(function (part) {
    var words = part.textContent.split(" ");
    part.textContent = "";
    words.forEach(function (text, i) {
      var word = document.createElement("span");
      word.className = "word";
      word.style.setProperty("--i", count++);
      word.textContent = text;
      part.append(i ? " " : "", word);
    });
  });
  root.setAttribute("data-live", "wait");
  var observer = new IntersectionObserver(function (entries) {
    if (!entries[entries.length - 1].isIntersecting) return;
    root.setAttribute("data-live", "on");
    observer.disconnect();
  }, { threshold: 0.4 });
  observer.observe(root);
})();
