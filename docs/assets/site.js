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

    // 首页“界面”一节：点深浅、点主题色，下面两张截图跟着换（中英文两套图都换，显示哪套由语言决定）
    var looks = document.getElementById("looks");
    if (looks) {
      var state = { mode: "light", accent: "whale" };
      var src = function (img, accent, mode) {
        return "assets/looks/" + img.getAttribute("data-looks-page") + "-" + accent + "-" + mode +
          (img.getAttribute("lang") === "en" ? "-en" : "") + ".jpg";
      };
      var update = function () {
        looks.querySelectorAll("img[data-looks-page]").forEach(function (img) {
          var next = src(img, state.accent, state.mode);
          if (img.getAttribute("src") === next) return;
          img.classList.add("swapping");
          img.onload = function () { img.classList.remove("swapping"); };
          img.setAttribute("src", next);
        });
        looks.querySelectorAll("button[data-mode]").forEach(function (b) { b.setAttribute("aria-pressed", String(b.dataset.mode === state.mode)); });
        looks.querySelectorAll("button[data-accent]").forEach(function (b) { b.setAttribute("aria-pressed", String(b.dataset.accent === state.accent)); });
      };
      looks.addEventListener("click", function (e) {
        var b = e.target.closest("button[data-mode], button[data-accent]");
        if (!b) return;
        if (b.dataset.mode) state.mode = b.dataset.mode;
        if (b.dataset.accent) state.accent = b.dataset.accent;
        update();
      });
      // ?looks=peach-dark 这样的链接直接打开某个主题色和深浅
      var q = new URLSearchParams(location.search).get("looks");
      if (q) {
        var parts = q.split("-");
        if (looks.querySelector('button[data-accent="' + parts[0] + '"]')) state.accent = parts[0];
        if (parts[1] === "dark" || parts[1] === "light") state.mode = parts[1];
        update();
      }
      // 鼠标移到色块上先把那一组图下载下来，点的时候换得快
      looks.addEventListener("mouseover", function (e) {
        var b = e.target.closest("button[data-accent], button[data-mode]");
        if (!b) return;
        var accent = b.dataset.accent || state.accent, mode = b.dataset.mode || state.mode;
        looks.querySelectorAll("img[data-looks-page]").forEach(function (img) { new Image().src = src(img, accent, mode); });
      });
    }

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
