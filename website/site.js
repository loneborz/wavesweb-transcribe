// Shared by every page: the theme toggle, the menu and the floating nav.
// /nl/ is the homepage in Dutch; the labels set here follow the page's language.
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
  matchMedia("(max-width: 767px)").addEventListener("change", function (e) { if (!e.matches) setMenu(false); });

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

// Use cases: a word with an explanation. The browser's popover keeps it above the
// card and closes it on Escape; here it opens on hover, keyboard focus and tap, and
// gets its place, always in view: under the word, or above it when there is no room.
// On wide screens it goes above first, from the word's left edge, so it keeps off the
// picture and the text under the title.
document.querySelectorAll("[data-tip]").forEach(function (word) {
  var tip = document.getElementById(word.getAttribute("popovertarget"));
  if (!tip || !tip.showPopover) return;
  var timer = null, mouse = false, byKey = false;
  function isOpen() { return tip.matches(":popover-open"); }
  function show() {
    clearTimeout(timer);
    if (isOpen()) return;
    tip.showPopover();
    var r = word.getBoundingClientRect(), w = tip.offsetWidth, h = tip.offsetHeight;
    var wide = matchMedia("(min-width: 1100px)").matches;
    var left = Math.min(Math.max(wide ? r.left : r.left + (r.width - w) / 2, 16), document.documentElement.clientWidth - w - 16);
    var above = (wide || r.bottom + 14 + h > window.innerHeight) && r.top - 10 - h > 0;
    tip.style.left = left + window.scrollX + "px";
    tip.style.top = (above ? r.top - 10 - h : r.bottom + 14) + window.scrollY + "px";
  }
  function hide() { clearTimeout(timer); byKey = false; if (isOpen()) tip.hidePopover(); }
  function enter(e) { if (e.pointerType === "mouse") { mouse = true; show(); } }
  // A moment to move from the word to the text.
  function leave(e) {
    if (e.pointerType !== "mouse") return;
    mouse = false;
    clearTimeout(timer);
    timer = setTimeout(function () { if (!byKey) hide(); }, 200);
  }
  [word, tip].forEach(function (el) {
    el.addEventListener("pointerenter", enter);
    el.addEventListener("pointerleave", leave);
  });
  word.addEventListener("focus", function () { if (word.matches(":focus-visible")) { show(); byKey = true; } });
  word.addEventListener("blur", function () { if (!mouse) hide(); });
  word.addEventListener("click", function (e) {
    e.preventDefault();
    if (!isOpen()) show(); else if (!mouse) hide();   // a click on a hovered word keeps it open
  });
  document.addEventListener("pointerdown", function (e) {
    if (!word.contains(e.target) && !tip.contains(e.target)) hide();
  });
  tip.addEventListener("toggle", function () { word.setAttribute("aria-expanded", isOpen() ? "true" : "false"); if (!isOpen()) byKey = false; });
  window.addEventListener("resize", hide);
});

// Journal guides: a Copy button in every command block. Without JavaScript or the
// clipboard there is no button, and a click still selects the whole command.
document.querySelectorAll(".cmd").forEach(function (block) {
  if (!navigator.clipboard) return;
  var code = block.querySelector("code");
  var button = document.createElement("button");
  var timer = null;
  button.type = "button";
  button.textContent = "Copy";
  button.setAttribute("aria-live", "polite");
  button.addEventListener("click", function () {
    navigator.clipboard.writeText(code.textContent).then(function () {
      button.textContent = "Copied";
      clearTimeout(timer);
      timer = setTimeout(function () { button.textContent = "Copy"; }, 1500);
    }, function () { getSelection().selectAllChildren(code); });   // refused: select it instead
  });
  block.appendChild(button);
});
