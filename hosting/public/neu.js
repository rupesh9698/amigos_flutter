// Light/dark switch shared by every page. Without a saved choice the page
// follows the phone or computer setting.
(function () {
  var root = document.documentElement;
  var media = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null;

  function isDark() {
    var t = root.dataset.theme;
    return t ? t === 'dark' : !!(media && media.matches);
  }
  function paint() {
    var dark = isDark();
    root.classList.toggle('is-dark', dark);
    var meta = document.querySelectorAll('meta[name="theme-color"]');
    meta.forEach(function (m) { m.setAttribute('content', dark ? '#26253d' : '#e8e9f3'); m.removeAttribute('media'); });
    document.querySelectorAll('.theme-toggle').forEach(function (b) {
      b.setAttribute('aria-pressed', dark ? 'true' : 'false');
      b.title = dark ? 'Switch to light' : 'Switch to dark';
    });
  }

  document.querySelectorAll('.theme-toggle').forEach(function (b) {
    b.addEventListener('click', function () {
      var next = isDark() ? 'light' : 'dark';
      root.dataset.theme = next;
      try { localStorage.setItem('amigos-theme', next); } catch (e) {}
      paint();
    });
  });
  if (media && media.addEventListener) media.addEventListener('change', paint);
  paint();
})();
