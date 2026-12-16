function ziltInspector(zilt) {
  'use strict';

  var mounted = false;
  var active = false;
  var root = null;
  var shadow = null;
  var box = null;
  var tagLabel = null;
  var hint = null;
  var panel = null;
  var selected = null;
  var pickResolve = null;
  var sourceCache = null;

  function isElement(v) {
    return !!v && v.nodeType === 1;
  }

  function resolveTarget(target) {
    if (typeof target === 'string') {
      try { return document.querySelector(target); } catch (_) { return null; }
    }
    return isElement(target) ? target : null;
  }

  function round(n) {
    return Math.round(n * 100) / 100;
  }

  function px(v) {
    var n = parseFloat(v);
    return isFinite(n) ? n : 0;
  }

  function describePath(el) {
    var parts = [];
    var cur = el;
    while (cur && cur.nodeType === 1 && parts.length < 24) {
      var name = cur.tagName.toLowerCase();
      if (cur.id) {
        name += '#' + cur.id;
      } else if (cur.classList && cur.classList.length > 0) {
        name += '.' + Array.prototype.slice.call(cur.classList, 0, 2).join('.');
      }
      var parent = cur.parentElement;
      if (parent) {
        var same = 0;
        var idx = 0;
        for (var i = 0; i < parent.children.length; i++) {
          if (parent.children[i].tagName === cur.tagName) {
            same += 1;
            if (parent.children[i] === cur) idx = same;
          }
        }
        if (same > 1) name += ':nth-of-type(' + idx + ')';
      }
      parts.unshift(name);
      cur = parent;
    }
    return parts.join(' > ');
  }

  function startTagOf(html) {
    var quote = '';
    for (var i = 0; i < html.length; i++) {
      var ch = html.charAt(i);
      if (quote) {
        if (ch === quote) quote = '';
      } else if (ch === '"' || ch === "'") {
        quote = ch;
      } else if (ch === '>') {
        return html.slice(0, i + 1);
      }
    }
    return html.slice(0, 200);
  }

  function loadSource() {
    if (!sourceCache) {
      var href = String(location.href).split('#')[0];
      sourceCache = fetch(href, { cache: 'force-cache' })
        .then(function (r) { return r && r.ok ? r.text() : ''; })
        .catch(function () { return ''; });
    }
    return sourceCache;
  }

  function locateInSource(text, needle) {
    if (!text || !needle) return null;
    var at = text.indexOf(needle);
    if (at < 0) return null;
    var line = 1;
    var lineStart = 0;
    for (var i = 0; i < at; i++) {
      if (text.charCodeAt(i) === 10) { line += 1; lineStart = i + 1; }
    }
    return { line: line, column: at - lineStart + 1 };
  }

  function normalize(v) {
    return String(v == null ? '' : v).replace(/\s+/g, ' ').trim();
  }

  function accessibleName(el) {
    var name = normalize(el.getAttribute('aria-label'));
    if (!name) {
      var ids = normalize(el.getAttribute('aria-labelledby'));
      if (ids) {
        name = normalize(ids.split(' ').map(function (id) {
          var n = document.getElementById(id);
          return n ? (n.textContent || '') : '';
        }).join(' '));
      }
    }
    if (!name) {
      var tag = el.tagName;
      if (tag === 'INPUT') {
        var type = (el.getAttribute('type') || 'text').toLowerCase();
        if (type === 'submit' || type === 'button' || type === 'reset') name = normalize(el.value || el.getAttribute('title'));
      } else if (tag === 'IMG') {
        name = normalize(el.getAttribute('alt') || el.getAttribute('title'));
      } else {
        name = normalize(el.textContent || '');
      }
    }
    if (!name) name = normalize(el.getAttribute('title'));
    return name;
  }

  function isFocusable(el) {
    var tag = el.tagName;
    if (el.hasAttribute('disabled')) return false;
    if (el.hasAttribute('tabindex')) return Number(el.getAttribute('tabindex')) >= 0;
    if (tag === 'A') return el.hasAttribute('href');
    if (tag === 'BUTTON' || tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA' || tag === 'SUMMARY') {
      return tag !== 'INPUT' || (el.getAttribute('type') || '').toLowerCase() !== 'hidden';
    }
    return el.isContentEditable === true;
  }

  function hasLabel(el) {
    if (normalize(el.getAttribute('aria-label')) || normalize(el.getAttribute('aria-labelledby'))) return true;
    if (normalize(el.getAttribute('title'))) return true;
    if (el.closest && el.closest('label')) return true;
    if (el.id) {
      var labels = document.getElementsByTagName('label');
      for (var i = 0; i < labels.length; i++) {
        if (labels[i].htmlFor === el.id) return true;
      }
    }
    return false;
  }

  function a11yChecks(el) {
    var warnings = [];
    function add(code, severity, message) {
      warnings.push({ code: code, severity: severity, message: message });
    }
    var tag = el.tagName;

    if (tag === 'IMG') {
      if (!el.hasAttribute('alt')) add('img-alt', 'error', '<img> 缺少 alt 属性（装饰图可写 alt=""）');
      else if (!normalize(el.getAttribute('alt')) && el.getAttribute('role') !== 'presentation' && el.getAttribute('aria-hidden') !== 'true') {
        add('img-alt-empty', 'warn', '<img> 的 alt 为空但未标记装饰性（role="presentation" / aria-hidden="true"）');
      }
    }

    if (tag === 'BUTTON' || tag === 'A' || tag === 'SUMMARY') {
      if (!accessibleName(el)) add('control-name', 'error', tag.toLowerCase() + ' 缺少可访问名称（文本 / aria-label / aria-labelledby）');
    }
    if (tag === 'A' && !el.hasAttribute('href')) {
      add('link-no-href', 'warn', '<a> 没有 href（不可键盘聚焦；非链接请用 button/span）');
    }
    if (tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA') {
      var type = (el.getAttribute('type') || 'text').toLowerCase();
      if (!(tag === 'INPUT' && type === 'hidden') && !hasLabel(el)) {
        add('input-label', 'error', tag.toLowerCase() + ' 缺少关联 label / aria-label / title');
      }
      if (tag === 'INPUT' && (type === 'button' || type === 'submit' || type === 'reset') && !accessibleName(el)) {
        add('control-name', 'error', '按钮 input 缺少可访问名称');
      }
    }

    var ti = el.getAttribute('tabindex');
    if (ti !== null && Number(ti) > 0) {
      add('positive-tabindex', 'warn', 'tabindex=' + ti + ' 打乱自然焦点顺序（建议 0 或 -1）');
    }
    var hiddenAncestor = el.closest ? el.closest('[aria-hidden="true"]') : null;
    if (hiddenAncestor && isFocusable(el)) {
      add('aria-hidden-focus', 'error', 'aria-hidden="true" 容器内存在可聚焦元素');
    }
    if (/^H[1-6]$/.test(tag)) {
      var level = Number(tag.charAt(1));
      var headings = document.querySelectorAll('h1,h2,h3,h4,h5,h6');
      var prevLevel = 0;
      for (var i = 0; i < headings.length; i++) {
        if (headings[i] === el) break;
        prevLevel = Number(headings[i].tagName.charAt(1));
      }
      if (prevLevel && level > prevLevel + 1) {
        add('heading-skip', 'warn', '标题层级从 H' + prevLevel + ' 跳到 H' + level);
      }
    }
    return warnings;
  }

  function buildReport(el) {
    var rect = el.getBoundingClientRect();
    var cs = getComputedStyle(el);
    var openTag = startTagOf(el.outerHTML || '');
    var classes = el.classList ? Array.prototype.slice.call(el.classList) : [];
    return loadSource().then(function (text) {
      var pos = locateInSource(text, openTag);
      var snippet = normalize(openTag);
      if (snippet.length > 220) snippet = snippet.slice(0, 217) + '...';
      return {
        tag: el.tagName.toLowerCase(),
        id: el.id || null,
        classes: classes,
        path: describePath(el),
        layout: {
          rect: {
            x: round(rect.x), y: round(rect.y), width: round(rect.width), height: round(rect.height),
            top: round(rect.top), right: round(rect.right), bottom: round(rect.bottom), left: round(rect.left),
          },
          margin: { top: px(cs.marginTop), right: px(cs.marginRight), bottom: px(cs.marginBottom), left: px(cs.marginLeft) },
          padding: { top: px(cs.paddingTop), right: px(cs.paddingRight), bottom: px(cs.paddingBottom), left: px(cs.paddingLeft) },
          border: { top: px(cs.borderTopWidth), right: px(cs.borderRightWidth), bottom: px(cs.borderBottomWidth), left: px(cs.borderLeftWidth) },
          display: cs.display,
          position: cs.position,
          zIndex: cs.zIndex,
          overflow: cs.overflow,
          fontSize: cs.fontSize,
          color: cs.color,
          backgroundColor: cs.backgroundColor,
        },
        source: {
          url: location.href,
          line: pos ? pos.line : null,
          column: pos ? pos.column : null,
          snippet: snippet,
        },
        a11y: a11yChecks(el),
      };
    });
  }

  function style(el, css) {
    el.style.cssText = css;
    return el;
  }

  function makeEl(tag, css) {
    var el = document.createElement(tag);
    if (css) style(el, css);
    return el;
  }

  function ensureMounted() {
    if (mounted) return;
    mounted = true;
    root = document.createElement('div');
    root.id = '__zilt_inspector_root';
    style(root, 'position:fixed;left:0;top:0;width:0;height:0;pointer-events:none;z-index:2147483647;');
    shadow = root.attachShadow ? root.attachShadow({ mode: 'open' }) : root;

    box = makeEl('div', 'position:fixed;display:none;pointer-events:none;border:2px solid #3b82f6;background:rgba(59,130,246,0.14);box-sizing:border-box;border-radius:2px;z-index:2147483647;');
    tagLabel = makeEl('div', 'position:fixed;display:none;pointer-events:none;background:#111827;color:#f9fafb;font:11px/1.4 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;padding:2px 6px;border-radius:3px;white-space:nowrap;z-index:2147483647;');
    hint = makeEl('div', 'position:fixed;left:50%;bottom:18px;transform:translateX(-50%);display:none;pointer-events:none;background:#111827;color:#f9fafb;font:12px/1.5 system-ui,-apple-system,Segoe UI,sans-serif;padding:6px 12px;border-radius:999px;box-shadow:0 4px 16px rgba(0,0,0,.35);z-index:2147483647;');
    hint.textContent = '元素检查器：移动鼠标高亮，点击选择，Esc 关闭';
    panel = makeEl('div', 'position:fixed;right:12px;top:12px;width:360px;max-height:82vh;overflow:auto;display:none;pointer-events:auto;background:#0f172a;color:#e5e7eb;font:12px/1.55 system-ui,-apple-system,Segoe UI,sans-serif;padding:12px 14px;border-radius:10px;box-shadow:0 12px 32px rgba(0,0,0,.45);box-sizing:border-box;z-index:2147483647;');
    shadow.appendChild(box);
    shadow.appendChild(tagLabel);
    shadow.appendChild(hint);
    shadow.appendChild(panel);

    if (document.documentElement) {
      document.documentElement.appendChild(root);
    } else {
      document.addEventListener('DOMContentLoaded', function () {
        if (root && !root.parentNode && document.documentElement) document.documentElement.appendChild(root);
      }, { once: true });
    }
  }

  function setHighlight(el) {
    if (!el || !isElement(el)) {
      if (box) box.style.display = 'none';
      if (tagLabel) tagLabel.style.display = 'none';
      return;
    }
    var r = el.getBoundingClientRect();
    box.style.display = 'block';
    box.style.left = r.left + 'px';
    box.style.top = r.top + 'px';
    box.style.width = Math.max(1, r.width) + 'px';
    box.style.height = Math.max(1, r.height) + 'px';
    tagLabel.style.display = 'block';
    var desc = el.tagName.toLowerCase() + (el.id ? '#' + el.id : '');
    tagLabel.textContent = desc + '  ' + Math.round(r.width) + '×' + Math.round(r.height);
    tagLabel.style.left = Math.max(0, r.left) + 'px';
    tagLabel.style.top = Math.max(0, r.top - 22) + 'px';
  }

  function addRow(parent, label, value) {
    var row = makeEl('div', 'display:flex;gap:8px;margin:2px 0;');
    var k = makeEl('div', 'flex:0 0 72px;color:#94a3b8;');
    k.textContent = label;
    var v = makeEl('div', 'flex:1 1 auto;word-break:break-all;color:#e5e7eb;');
    v.textContent = value;
    row.appendChild(k);
    row.appendChild(v);
    parent.appendChild(row);
    return v;
  }

  function section(parent, title) {
    var h = makeEl('div', 'margin:10px 0 4px;font-weight:600;color:#93c5fd;font-size:12px;');
    h.textContent = title;
    parent.appendChild(h);
  }

  function renderPanel(rep) {
    panel.textContent = '';
    var head = makeEl('div', 'display:flex;align-items:center;justify-content:space-between;gap:8px;');
    var title = makeEl('div', 'font-weight:700;font-size:13px;color:#f9fafb;');
    title.textContent = 'Zilt 元素检查器';
    var closeBtn = makeEl('button', 'border:0;background:#1e293b;color:#e5e7eb;border-radius:6px;cursor:pointer;font-size:12px;padding:3px 8px;');
    closeBtn.type = 'button';
    closeBtn.textContent = '关闭';
    closeBtn.addEventListener('click', function () { api.close(); });
    head.appendChild(title);
    head.appendChild(closeBtn);
    panel.appendChild(head);

    section(panel, '元素');
    var name = '<' + rep.tag + '>';
    if (rep.id) name += '#' + rep.id;
    if (rep.classes && rep.classes.length) name += '.' + rep.classes.join('.');
    addRow(panel, '标识', name);
    addRow(panel, '路径', rep.path);

    section(panel, '布局');
    var r = rep.layout.rect;
    addRow(panel, '位置', 'x=' + r.x + '  y=' + r.y);
    addRow(panel, '尺寸', r.width + ' × ' + r.height);
    addRow(panel, 'margin', [rep.layout.margin.top, rep.layout.margin.right, rep.layout.margin.bottom, rep.layout.margin.left].join(' '));
    addRow(panel, 'padding', [rep.layout.padding.top, rep.layout.padding.right, rep.layout.padding.bottom, rep.layout.padding.left].join(' '));
    addRow(panel, 'border', [rep.layout.border.top, rep.layout.border.right, rep.layout.border.bottom, rep.layout.border.left].join(' '));
    addRow(panel, '布局', rep.layout.display + ' / ' + rep.layout.position + (rep.layout.zIndex !== 'auto' ? ' / z=' + rep.layout.zIndex : '') + ' / overflow=' + rep.layout.overflow);
    addRow(panel, '字体', rep.layout.fontSize + '  ' + rep.layout.color);

    section(panel, '源码位置');
    var src = rep.source;
    var loc = src.line != null ? (src.url + ':' + src.line + ':' + src.column) : (src.url + '（动态节点，未匹配静态源码）');
    addRow(panel, '位置', loc);
    var pre = makeEl('pre', 'margin:4px 0 0;padding:6px 8px;background:#020617;border-radius:6px;color:#cbd5e1;font:11px/1.5 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;white-space:pre-wrap;word-break:break-all;');
    pre.textContent = src.snippet || '';
    panel.appendChild(pre);

    section(panel, '无障碍告警');
    var a11y = rep.a11y || [];
    if (a11y.length === 0) {
      var okEl = makeEl('div', 'color:#86efac;');
      okEl.textContent = '未发现告警';
      panel.appendChild(okEl);
    } else {
      for (var i = 0; i < a11y.length; i++) {
        var w = a11y[i];
        var item = makeEl('div', 'margin:4px 0;padding:6px 8px;border-radius:6px;background:#1e293b;');
        var headEl = makeEl('div', 'font-weight:600;color:' + (w.severity === 'error' ? '#fca5a5' : '#fcd34d') + ';');
        headEl.textContent = (w.severity === 'error' ? '错误' : '告警') + ' · ' + w.code;
        var msgEl = makeEl('div', 'color:#cbd5e1;margin-top:2px;');
        msgEl.textContent = w.message;
        item.appendChild(headEl);
        item.appendChild(msgEl);
        panel.appendChild(item);
      }
    }
    panel.style.display = 'block';
    hint.style.display = 'none';
  }

  function onMove(e) {
    if (!active) return;
    var path = typeof e.composedPath === 'function' ? e.composedPath() : [];
    if (path.indexOf(root) >= 0) return;
    var el = document.elementFromPoint(e.clientX, e.clientY);
    if (!el || el === root) return;
    setHighlight(el);
  }

  function onScroll() {
    if (active && selected) setHighlight(selected);
  }

  function select(el) {
    selected = el;
    setHighlight(el);
    return buildReport(el).then(function (rep) {
      renderPanel(rep);
      return rep;
    });
  }

  function onClick(e) {
    if (!active) return;
    var path = typeof e.composedPath === 'function' ? e.composedPath() : [];
    if (path.indexOf(root) >= 0) return;
    var el = e.target;
    if (!isElement(el)) return;
    e.preventDefault();
    e.stopPropagation();
    var resolvePick = pickResolve;
    pickResolve = null;
    select(el).then(function (rep) {
      if (resolvePick) {
        resolvePick(rep);
        api.close();
      }
    }, function () {
      if (resolvePick) { resolvePick(null); api.close(); }
    });
  }

  function onKey(e) {
    if (!active) return;
    if (e.key === 'Escape') {
      e.preventDefault();
      e.stopPropagation();
      var resolvePick = pickResolve;
      pickResolve = null;
      api.close();
      if (resolvePick) resolvePick(null);
    }
  }

  function addListeners() {
    document.addEventListener('mousemove', onMove, true);
    document.addEventListener('click', onClick, true);
    document.addEventListener('keydown', onKey, true);
    window.addEventListener('scroll', onScroll, true);
  }

  function removeListeners() {
    document.removeEventListener('mousemove', onMove, true);
    document.removeEventListener('click', onClick, true);
    document.removeEventListener('keydown', onKey, true);
    window.removeEventListener('scroll', onScroll, true);
  }

  var api = {
    get active() { return active; },
    open: function () {
      if (active) return true;
      active = true;
      ensureMounted();
      addListeners();
      box.style.display = 'none';
      tagLabel.style.display = 'none';
      panel.style.display = 'none';
      hint.style.display = 'block';
      return true;
    },
    close: function () {
      if (!active && !root) return;
      active = false;
      selected = null;
      removeListeners();
      if (box) box.style.display = 'none';
      if (tagLabel) tagLabel.style.display = 'none';
      if (panel) panel.style.display = 'none';
      if (hint) hint.style.display = 'none';
      var resolvePick = pickResolve;
      pickResolve = null;
      if (resolvePick) resolvePick(null);
    },
    pick: function () {
      return new Promise(function (resolve) {
        if (pickResolve) {
          var old = pickResolve;
          pickResolve = null;
          old(null);
        }
        pickResolve = resolve;
        api.open();
      });
    },
    report: function (target) {
      var el = resolveTarget(target);
      if (!el) return Promise.reject(new Error('inspector: element not found'));
      return buildReport(el);
    },
    inspect: function (target) {
      var el = resolveTarget(target);
      if (!el) return Promise.reject(new Error('inspector: element not found'));
      ensureMounted();
      return select(el);
    },
  };
  return api;
}
