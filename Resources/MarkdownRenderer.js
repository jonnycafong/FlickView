window.flickview = (function () {
  var fontScale = 1;
  var currentTheme = null;

  function post(message) {
    try { window.webkit.messageHandlers.flickview.postMessage(message); } catch (e) {}
  }

  // iOS 触屏字号缩放：对 #content 设内联字号（内联样式优先级高于样式表）
  function setFontScale(scale) {
    fontScale = scale;
    var el = document.getElementById('content');
    if (el) el.style.fontSize = (16 * fontScale) + 'px';
  }

  var fontScaleTimer = null;
  function applyFontScaleSoon() {
    if (fontScaleTimer) clearTimeout(fontScaleTimer);
    fontScaleTimer = setTimeout(function () {
      var el = document.getElementById('content');
      if (el && fontScale !== 1) el.style.fontSize = (16 * fontScale) + 'px';
    }, 120);
  }

  function applyTheme(t) {
    currentTheme = t;
    document.documentElement.setAttribute('data-theme', t);
    var dark = document.getElementById('hl-dark');
    var light = document.getElementById('hl-light');
    if (dark && light) {
      dark.disabled = (t === 'light');
      light.disabled = (t === 'dark');
    }
  }

  function setTheme(theme) {
    if (theme === currentTheme || !theme) return;
    applyTheme(theme);
    post({ type: 'themeChanged', theme: theme });
  }

  // 1F-A 点击翻页：纯文本区单击左/右半屏 → 上一/下一文件
  // 排除：双击（e.detail!==1）、位移>5px（文本选择/拖拽）、链接与任何控件
  var clickDownX = -1, clickDownY = -1;
  var clickPagingInstalled = false;
  function installClickPaging() {
    if (clickPagingInstalled) return;   // 幂等：render 多次不重复挂监听
    clickPagingInstalled = true;
    window.__flickviewClickPagingInstalled = true;
    document.addEventListener('mousedown', function (e) {
      clickDownX = e.clientX; clickDownY = e.clientY;
    }, true);
    document.addEventListener('click', function (e) {
      window.__flickviewLastClick = {
        detail: e.detail, target: (e.target && e.target.tagName) || '?',
        dx: e.clientX - clickDownX, dy: e.clientY - clickDownY
      };
      if (e.detail !== 1) return;                                   // 双击不算
      if (clickDownX >= 0) {
        var dx = e.clientX - clickDownX, dy = e.clientY - clickDownY;
        if (dx * dx + dy * dy > 25) return;                          // 位移>5px 不算
      }
      if (e.target.closest('a,button,input,textarea,select,.mermaid,[role="button"]')) return;
      var side = e.clientX < window.innerWidth / 2 ? 'left' : 'right';
      window.__flickviewLastClick.posted = side;
      post({ type: 'contentClick', side: side });
    }, true);
  }

  function render(content, theme) {
    window.__flickviewRendered = false;
    installClickPaging();
    try {
      // 主题：显式传入（主 app）优先；未传（QuickLook）跟随系统外观
      var t = theme || (window.matchMedia && window.matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark');
      applyTheme(t);
      var el = document.getElementById('content');

      // 1. Markdown → HTML（GFM 表格 / 任务列表）
      if (!window.DOMPurify || !DOMPurify.isSupported) {
        el.textContent = content;
      } else {
        var parsed = marked.parse(content, { gfm: true, breaks: false });
        el.replaceChildren(DOMPurify.sanitize(parsed, {
          USE_PROFILES: { html: true },
          RETURN_DOM_FRAGMENT: true,
          FORBID_TAGS: ['style', 'iframe', 'form', 'base', 'meta', 'link', 'video', 'audio', 'source', 'picture'],
          FORBID_ATTR: ['srcset', 'style'],
          ALLOW_DATA_ATTR: false
        }));
      }

      // 2. 代码高亮（mermaid 块除外；配色由 css 组切换）
      el.querySelectorAll('pre code').forEach(function (block) {
        if (/language-mermaid/.test(block.className)) return;
        try { hljs.highlightElement(block); } catch (e) {}
      });

      // 3. KaTeX 公式（pre/code 内忽略，避免误伤）
      renderMathInElement(el, {
        delimiters: [
          { left: '$$', right: '$$', display: true },
          { left: '\\[', right: '\\]', display: true },
          { left: '\\(', right: '\\)', display: false },
          { left: '$', right: '$', display: false }
        ],
        trust: false,
        maxExpand: 1000,
        ignoredTags: ['script', 'noscript', 'style', 'textarea', 'pre', 'code', 'option']
      });

      // Mermaid fenced blocks are shown as source in the public snapshot.
      window.__flickviewRendered = true;
      post({ type: 'renderDone' });
      applyFontScaleSoon();
    } catch (e) {
      window.__flickviewRenderError = String(e);
      post({ type: 'renderError', message: String(e) });
      window.__flickviewRendered = true;
    }
  }

  return { render: render, setTheme: setTheme, setFontScale: setFontScale };
})();
