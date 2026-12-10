// 语言切换：?lang=en / ?lang=zh > 上次选择 > 浏览器语言
(function () {
  var root = document.documentElement;
  var titles = { zh: root.getAttribute("data-title-zh"), en: root.getAttribute("data-title-en") };

  function apply(lang, persist) {
    root.setAttribute("data-lang", lang);
    root.setAttribute("lang", lang === "zh" ? "zh-CN" : "en");
    if (titles[lang]) document.title = titles[lang];
    document.querySelectorAll(".lang-switch button").forEach(function (b) {
      b.setAttribute("aria-pressed", String(b.dataset.lang === lang));
    });
    if (persist) {
      try { localStorage.setItem("pomelo-lang", lang); } catch (e) {}
      var url = new URL(location.href);
      url.searchParams.set("lang", lang);
      history.replaceState(null, "", url);
    }
  }

  document.addEventListener("DOMContentLoaded", function () {
    apply(root.getAttribute("data-lang") || "zh", false);
    document.querySelectorAll(".lang-switch button").forEach(function (b) {
      b.addEventListener("click", function () { apply(b.dataset.lang, true); });
    });

    // 跨页链接带上当前语言
    document.querySelectorAll("a[data-keep-lang]").forEach(function (a) {
      a.addEventListener("click", function () {
        var url = new URL(a.href, location.href);
        url.searchParams.set("lang", root.getAttribute("data-lang"));
        a.href = url.pathname + url.search + url.hash;
      });
    });

    // 指南目录：高亮当前章节
    var links = Array.prototype.slice.call(document.querySelectorAll(".toc a[href^='#']"));
    if (!links.length || !("IntersectionObserver" in window)) return;
    var map = {};
    links.forEach(function (l) { map[l.getAttribute("href").slice(1)] = l; });
    var observer = new IntersectionObserver(function (entries) {
      entries.forEach(function (e) {
        if (e.isIntersecting && map[e.target.id]) {
          links.forEach(function (l) { l.classList.remove("active"); });
          map[e.target.id].classList.add("active");
        }
      });
    }, { rootMargin: "-80px 0px -70% 0px" });
    Object.keys(map).forEach(function (id) {
      var el = document.getElementById(id);
      if (el) observer.observe(el);
    });
  });
})();
