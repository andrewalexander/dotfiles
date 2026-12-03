// Copied from my personal site (site/theme.js @ 1875446).
// Light/dark toggle. Load it in <head> (not deferred) so a saved choice is
// applied before the page paints. Without a saved choice the page follows the
// device's dark-mode setting (style.css). Without JavaScript there's no
// button, and the page still follows the device setting.
(function () {
  var root = document.documentElement;
  var KEY = "theme";
  function saved() { try { return localStorage.getItem(KEY); } catch (e) { return null; } }
  function current() {
    return root.dataset.theme ||
      (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");
  }

  var t = saved();
  if (t === "dark" || t === "light") root.dataset.theme = t;

  document.addEventListener("DOMContentLoaded", function () {
    var nav = document.querySelector("nav ul");
    if (!nav) return;
    var li = document.createElement("li");
    var b = document.createElement("button");
    b.type = "button";
    function label() {
      var dark = current() === "dark";
      b.textContent = dark ? "☀ Light" : "☾ Dark";
      b.setAttribute("aria-label", dark ? "Switch to light mode" : "Switch to dark mode");
    }
    b.addEventListener("click", function () {
      var next = current() === "dark" ? "light" : "dark";
      root.dataset.theme = next;
      try { localStorage.setItem(KEY, next); } catch (e) {}
      label();
    });
    label();
    li.appendChild(b);
    nav.appendChild(li);
  });
})();
