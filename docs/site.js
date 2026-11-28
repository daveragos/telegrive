// Telegrive's website. No tracking and no cookies; the only request it makes
// on its own is to GitHub, to find the latest release.
(function () {
  'use strict';

  var root = document.documentElement;
  var platform = root.getAttribute('data-platform') || 'desktop';
  var os = root.getAttribute('data-os') || '';
  var $ = function (sel, ctx) { return (ctx || document).querySelector(sel); };
  var $$ = function (sel, ctx) { return Array.prototype.slice.call((ctx || document).querySelectorAll(sel)); };

  function store(kind, key, value) {
    try {
      var s = window[kind];
      if (value === undefined) return s.getItem(key);
      s.setItem(key, value);
    } catch (e) {}
    return null;
  }

  // The address to hand to other people: this page when it is served, the
  // canonical address when it is opened from disk.
  function pageUrl(hash) {
    var base = /^https?:$/.test(location.protocol)
      ? location.origin + location.pathname.replace(/index\.html$/, '')
      : ($('link[rel="canonical"]') || {}).href || '';
    return base + (hash || '');
  }

  // ── Theme ──────────────────────────────────────────────────────────────

  var THEMES = ['light', 'dark'];
  var THEME_NAMES = { light: 'Light', dark: 'Dark' };
  var THEME_BG = { light: '#f6f7f9', dark: '#111317' };

  function applyTheme(theme, remember) {
    root.setAttribute('data-theme', theme);
    if (remember) store('localStorage', 'telegrive-theme', theme);
    var meta = $('meta[name="theme-color"]');
    if (meta) meta.setAttribute('content', THEME_BG[theme]);
    $$('[data-theme-pick]').forEach(function (tile) {
      tile.setAttribute('aria-checked', String(tile.getAttribute('data-theme-pick') === theme));
    });
    var next = THEMES[(THEMES.indexOf(theme) + 1) % THEMES.length];
    $$('[data-theme-cycle]').forEach(function (btn) {
      btn.setAttribute('aria-label', 'Theme: ' + THEME_NAMES[theme] + '. Switch to ' + THEME_NAMES[next]);
    });
  }

  applyTheme(root.getAttribute('data-theme') || 'dark', false);

  $$('[data-theme-cycle]').forEach(function (btn) {
    btn.addEventListener('click', function () {
      var i = THEMES.indexOf(root.getAttribute('data-theme'));
      applyTheme(THEMES[(i + 1) % THEMES.length], true);
    });
  });
  $$('[data-theme-pick]').forEach(function (tile) {
    tile.addEventListener('click', function () {
      applyTheme(tile.getAttribute('data-theme-pick'), true);
    });
  });
  if (window.matchMedia) {
    var light = matchMedia('(prefers-color-scheme: light)');
    var follow = function (e) {
      if (!store('localStorage', 'telegrive-theme')) applyTheme(e.matches ? 'light' : 'dark', false);
    };
    if (light.addEventListener) light.addEventListener('change', follow);
    else if (light.addListener) light.addListener(follow);
  }

  // ── Header ─────────────────────────────────────────────────────────────

  var nav = $('[data-nav]');
  if (nav) {
    var onScroll = function () { nav.classList.toggle('scrolled', window.scrollY > 8); };
    window.addEventListener('scroll', onScroll, { passive: true });
    onScroll();
  }

  $$('[data-year]').forEach(function (el) { el.textContent = String(new Date().getFullYear()); });

  // ── Release ────────────────────────────────────────────────────────────
  // The latest release is looked up from GitHub, so a new version needs no
  // edit here. GitHub allows 60 lookups an hour per address, and visitors who
  // share one (a mobile carrier, an office) can run out; they get the release
  // below, so bump FALLBACK_VERSION when publishing.

  var REPO = 'daveragos/telegrive';
  var FALLBACK_VERSION = '1.2.2';

  function fallbackFile(abi, size) {
    var name = 'telegrive-' + FALLBACK_VERSION + '-' + abi + '.apk';
    return { name: name, url: DL + name, size: size };
  }
  function linuxFile(name, size) { return { name: name, url: DL + name, size: size }; }
  var DL = 'https://github.com/' + REPO + '/releases/download/v' + FALLBACK_VERSION + '/';
  var release = {
    version: FALLBACK_VERSION,
    url: 'https://github.com/' + REPO + '/releases/tag/v' + FALLBACK_VERSION,
    files: {
      arm64: fallbackFile('arm64-v8a', 59032898),
      v7a: fallbackFile('armeabi-v7a', 48769664),
      x86: fallbackFile('x86_64', 62645269),
      ipa: {
        name: 'telegrive-' + FALLBACK_VERSION + '.ipa',
        url: DL + 'telegrive-' + FALLBACK_VERSION + '.ipa',
        size: 25315780
      },
      dmg: {
        name: 'telegrive-' + FALLBACK_VERSION + '-macos.dmg',
        url: DL + 'telegrive-' + FALLBACK_VERSION + '-macos.dmg',
        size: 72397824
      },
      deb: linuxFile('telegrive_' + FALLBACK_VERSION + '_amd64.deb', 23513820),
      rpm: linuxFile('telegrive-' + FALLBACK_VERSION + '-1.x86_64.rpm', 32319889),
      pkg: linuxFile('telegrive-' + FALLBACK_VERSION + '-1-x86_64.pkg.tar.zst', 32089877),
      appimage: linuxFile('Telegrive-' + FALLBACK_VERSION + '-x64.AppImage', 148888056),
      linuxsums: linuxFile('SHA256SUMS-linux-x64.txt', 0),
      sums: { name: 'SHA256SUMS.txt', url: DL + 'SHA256SUMS.txt', size: 0 }
    }
  };
  var PATTERNS = {
    arm64: /arm64-v8a\.apk$/i,
    v7a: /armeabi-v7a\.apk$/i,
    x86: /x86_64\.apk$/i,
    ipa: /\.ipa$/i,
    dmg: /macos\.dmg$/i,
    deb: /_amd64\.deb$/i,
    rpm: /\.x86_64\.rpm$/i,
    pkg: /-x86_64\.pkg\.tar\.zst$/i,
    appimage: /-x64\.AppImage$/i,
    linuxsums: /^sha256sums-linux-x64\.txt$/i,
    sums: /^sha256sums\.txt$/i
  };

  function megabytes(bytes) { return Math.round(bytes / 1e6) + '\u00a0MB'; }

  function applyRelease() {
    $$('[data-dl]').forEach(function (a) {
      var f = release.files[a.getAttribute('data-dl')];
      if (f) a.href = f.url;
    });
    $$('[data-size]').forEach(function (el) {
      var f = release.files[el.getAttribute('data-size')];
      if (f && f.size) el.textContent = megabytes(f.size);
    });
    $$('[data-filename]').forEach(function (el) {
      var f = release.files[el.getAttribute('data-filename')];
      if (f) el.textContent = f.name;
    });
    $$('[data-version]').forEach(function (el) { el.textContent = release.version; });
    $$('[data-release-link]').forEach(function (a) { a.href = release.url; });
  }

  function readRelease(data) {
    if (!data || !data.tag_name || !data.assets) return null;
    var files = {};
    data.assets.forEach(function (asset) {
      Object.keys(PATTERNS).forEach(function (key) {
        if (!files[key] && PATTERNS[key].test(asset.name)) {
          files[key] = { name: asset.name, url: asset.browser_download_url, size: asset.size };
        }
      });
    });
    if (!files.arm64) return null;
    return { version: data.tag_name.replace(/^v/, ''), url: data.html_url, files: files };
  }

  function useRelease(found) {
    if (!found) return;
    Object.keys(release.files).forEach(function (key) {
      if (!found.files[key]) found.files[key] = release.files[key];
    });
    release = found;
    applyRelease();
  }

  // The header's Download fits the device: a Mac gets the disk image, an
  // iPhone the guide, since nothing downloads there, and Linux the guide that
  // picks its file.
  var headerDownload = $('.nav-actions .btn-primary');
  if (headerDownload && os === 'mac') {
    headerDownload.removeAttribute('data-download');
    headerDownload.setAttribute('data-dl', 'dmg');
  } else if (headerDownload && platform === 'ios') {
    headerDownload.removeAttribute('data-download');
    headerDownload.removeAttribute('data-dl');
    headerDownload.href = 'iphone.html';
  } else if (headerDownload && os === 'linux' && !/linux\.html$/.test(location.pathname)) {
    headerDownload.removeAttribute('data-download');
    headerDownload.removeAttribute('data-dl');
    headerDownload.href = 'linux.html';
  }

  applyRelease();

  (function lookUpRelease() {
    var cached = null;
    try { cached = JSON.parse(store('sessionStorage', 'telegrive-release') || 'null'); } catch (e) {}
    if (cached && Date.now() - cached.at < 10 * 60 * 1000) {
      useRelease(cached.release);
      return;
    }
    if (!window.fetch) return;
    var ctrl = window.AbortController ? new AbortController() : null;
    var timer = setTimeout(function () { if (ctrl) ctrl.abort(); }, 6000);
    fetch('https://api.github.com/repos/' + REPO + '/releases/latest', {
      headers: { Accept: 'application/vnd.github+json' },
      signal: ctrl ? ctrl.signal : undefined
    })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (data) {
        var found = readRelease(data);
        if (found) {
          store('sessionStorage', 'telegrive-release', JSON.stringify({ at: Date.now(), release: found }));
          useRelease(found);
        }
      })
      .catch(function () {})
      .then(function () { clearTimeout(timer); });
  })();

  // ── QR codes ───────────────────────────────────────────────────────────

  var qrLoading = null;
  function loadQr() {
    if (window.qrcode) return Promise.resolve();
    if (!qrLoading) {
      qrLoading = new Promise(function (resolve, reject) {
        var s = document.createElement('script');
        s.src = 'vendor/qrcode.js';
        s.onload = resolve;
        s.onerror = reject;
        document.head.appendChild(s);
      });
    }
    return qrLoading;
  }

  // A code opens this page at #install, or at the data-qr-hash it carries.
  function drawQrCodes() {
    if (!pageUrl()) return;
    loadQr().then(function () {
      $$('[data-qr]').forEach(function (el) {
        if (el.firstChild) return;
        var hash = el.getAttribute('data-qr-hash');
        var q = window.qrcode(0, 'M');
        q.addData(pageUrl(hash === null ? '#install' : hash));
        q.make();
        el.innerHTML = q.createSvgTag({ cellSize: 4, margin: 0, scalable: true });
      });
    }).catch(function () {});
  }

  if (platform === 'desktop' && $('[data-qr]')) drawQrCodes();

  // ── Download sheet ─────────────────────────────────────────────────────

  var sheet = $('#download-sheet');

  function openSheet(key) {
    if (!sheet || typeof sheet.showModal !== 'function') return;
    var f = release.files[key] || release.files.arm64;
    sheet.setAttribute('data-mode', platform);
    $('[data-sheet-title]', sheet).textContent = platform === 'ios'
      ? 'This file is for Android'
      : platform === 'desktop'
        ? 'Downloading to this computer'
        : 'Your download has started';
    $('[data-sheet-file]', sheet).textContent = f.name;
    $('[data-sheet-size]', sheet).textContent = megabytes(f.size);
    $('[data-sheet-again]', sheet).href = f.url;
    if (platform === 'desktop') drawQrCodes();
    if (!sheet.open) sheet.showModal();
  }

  document.addEventListener('click', function (e) {
    var a = e.target.closest && e.target.closest('a[data-download]');
    if (!a) return;
    var key = a.getAttribute('data-dl');
    // An APK is no use on an iPhone, so explain instead of downloading.
    if (platform === 'ios') {
      e.preventDefault();
      openSheet(key);
      return;
    }
    // Let the download start before the sheet takes focus.
    setTimeout(function () { openSheet(key); }, 250);
  });

  if (sheet) {
    $$('[data-close]', sheet).forEach(function (btn) {
      btn.addEventListener('click', function () { sheet.close(); });
    });
    sheet.addEventListener('click', function (e) {
      if (e.target !== sheet) return;
      var r = sheet.getBoundingClientRect();
      var inside = e.clientX >= r.left && e.clientX <= r.right && e.clientY >= r.top && e.clientY <= r.bottom;
      if (!inside) sheet.close();
    });
  }

  // ── Sharing ────────────────────────────────────────────────────────────

  var SHARE_TEXT = 'Telegrive turns your Telegram account into a drive, with photo backup. Free for Android, iPhone, Mac and Linux:';

  $$('[data-share-x]').forEach(function (a) {
    a.href = 'https://x.com/intent/post?text=' + encodeURIComponent(SHARE_TEXT) +
      '&url=' + encodeURIComponent(pageUrl());
  });

  // The clipboard where the browser lets the page write to it, and else a
  // selected copy of the text, as older browsers and some webviews need.
  function copyText(text) {
    if (navigator.clipboard && window.isSecureContext) {
      return navigator.clipboard.writeText(text).catch(function () { return copySelected(text); });
    }
    return copySelected(text);
  }

  function copySelected(text) {
    return new Promise(function (resolve, reject) {
      var t = document.createElement('textarea');
      t.value = text;
      t.setAttribute('readonly', '');
      t.style.position = 'fixed';
      t.style.opacity = '0';
      document.body.appendChild(t);
      t.select();
      try { document.execCommand('copy') ? resolve() : reject(); } catch (err) { reject(err); }
      document.body.removeChild(t);
    });
  }

  $$('[data-copy-link]').forEach(function (btn) {
    var label = $('span', btn);
    btn.addEventListener('click', function () {
      copyText(pageUrl()).then(function () {
        label.textContent = 'Link copied';
        setTimeout(function () { label.textContent = 'Copy link'; }, 2000);
      }, function () {
        window.prompt('Copy this link:', pageUrl());
      });
    });
  });

  // A command to paste somewhere, such as Terminal.
  $$('[data-copy-text]').forEach(function (btn) {
    var label = $('span', btn);
    var text = btn.getAttribute('data-copy-text');
    btn.addEventListener('click', function () {
      copyText(text).then(function () {
        label.textContent = 'Copied';
        setTimeout(function () { label.textContent = 'Copy'; }, 2000);
      }, function () {
        window.prompt('Copy this command:', text);
      });
    });
  });

  // ── iPhone guide ───────────────────────────────────────────────────────
  // One helper app's steps at a time. Without this script every guide shows,
  // one after another, and the tabs are links to them.

  var tabs = $$('.picker [role="tab"]');
  if (tabs.length) {
    var selectTab = function (tab) {
      tabs.forEach(function (t) {
        var on = t === tab;
        t.setAttribute('aria-selected', String(on));
        t.tabIndex = on ? 0 : -1;
        document.getElementById(t.getAttribute('aria-controls')).hidden = !on;
      });
    };
    var fromHash = function () {
      var id = location.hash.slice(1);
      return tabs.filter(function (t) { return t.getAttribute('aria-controls') === id; })[0];
    };
    selectTab(fromHash() || tabs[0]);
    tabs.forEach(function (tab, i) {
      tab.addEventListener('click', function (e) {
        e.preventDefault();
        selectTab(tab);
        // A link to this page then opens the same guide.
        if (window.history && history.replaceState) history.replaceState(null, '', '#' + tab.getAttribute('aria-controls'));
      });
      tab.addEventListener('keydown', function (e) {
        var step = e.key === 'ArrowRight' || e.key === 'ArrowDown' ? 1 : e.key === 'ArrowLeft' || e.key === 'ArrowUp' ? -1 : 0;
        if (!step) return;
        e.preventDefault();
        var next = tabs[(i + step + tabs.length) % tabs.length];
        next.click();
        next.focus();
      });
    });
    window.addEventListener('hashchange', function () {
      var tab = fromHash();
      if (tab) selectTab(tab);
    });
  }

  // Tapping one of the guide's screens shows it large. Without this script
  // the link opens the image on its own.

  var lightbox = $('[data-lightbox]');
  if (lightbox && typeof lightbox.showModal === 'function') {
    var lightboxImg = $('img', lightbox) || lightbox.appendChild(document.createElement('img'));
    document.addEventListener('click', function (e) {
      var a = e.target.closest && e.target.closest('a[data-zoom]');
      if (!a) return;
      e.preventDefault();
      var img = $('img', a);
      lightboxImg.width = img.width;
      lightboxImg.height = img.height;
      lightboxImg.alt = img.alt;
      lightboxImg.src = img.src;
      lightbox.showModal();
    });
    $$('[data-close]', lightbox).forEach(function (btn) {
      btn.addEventListener('click', function () { lightbox.close(); });
    });
    lightbox.addEventListener('click', function (e) {
      if (e.target === lightbox) lightbox.close();
    });
  }

  // ── The details line ───────────────────────────────────────────────────
  // As in Telegram, the line under the spoiler shows when it is tapped.

  $$('.spoiler').forEach(function (btn) {
    btn.addEventListener('click', function () {
      var shown = btn.getAttribute('aria-pressed') !== 'true';
      btn.setAttribute('aria-pressed', String(shown));
      btn.setAttribute('aria-label', shown ? 'Details line, shown. Hide it' : 'Details line, hidden. Show it');
    });
  });

  // ── Reveal on scroll ───────────────────────────────────────────────────
  // Only what starts below the fold is hidden, and only once the observer
  // exists, so nothing stays invisible if this script fails.

  if ('IntersectionObserver' in window &&
      !(window.matchMedia && matchMedia('(prefers-reduced-motion: reduce)').matches)) {
    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (!entry.isIntersecting) return;
        entry.target.classList.remove('pending');
        io.unobserve(entry.target);
      });
    }, { threshold: 0.1, rootMargin: '0px 0px -40px 0px' });
    $$('.reveal').forEach(function (el) {
      if (el.getBoundingClientRect().top < window.innerHeight) return;
      var index = Array.prototype.indexOf.call(el.parentNode.children, el);
      el.style.transitionDelay = (index % 3) * 60 + 'ms';
      el.classList.add('pending');
      io.observe(el);
    });
  }
})();
