// ScannerDeck web interface.
// Plain browser JavaScript, no build step, no external resources. Talks to the JSON/SSE API
// described in docs/WEB_PLAN.md section 2. All text from the server is set with textContent;
// never innerHTML (system, site and favorites names contain quotes and apostrophes).
'use strict';

(function () {
  // ---------------------------------------------------------------------------
  // DOM helpers
  // ---------------------------------------------------------------------------

  const SVGNS = 'http://www.w3.org/2000/svg';
  const PROPS = new Set(['value', 'checked', 'selected', 'disabled', 'hidden', 'open', 'indeterminate']);

  function appendKids(el, kids) {
    for (const k of kids) {
      if (k == null || k === false || k === true) continue;
      if (Array.isArray(k)) appendKids(el, k);
      else if (k instanceof Node) el.appendChild(k);
      else el.appendChild(document.createTextNode(String(k)));
    }
  }

  /** Creates an element. props: class, text, on<event>, value/checked/..., any other attribute. */
  function h(tag, props, ...kids) {
    const el = document.createElement(tag);
    if (props) {
      for (const k of Object.keys(props)) {
        const v = props[k];
        if (v == null || v === false) continue;
        if (k === 'class') el.className = v;
        else if (k === 'text') el.textContent = String(v);
        else if (k.startsWith('on') && typeof v === 'function') el.addEventListener(k.slice(2), v);
        else if (PROPS.has(k)) el[k] = v;
        else if (k === 'style') throw new Error('inline styles are not allowed (CSP)');
        else el.setAttribute(k, v === true ? '' : String(v));
      }
    }
    appendKids(el, kids);
    return el;
  }

  /** Creates an SVG element (attributes only; colours come from app.css classes). */
  function s(tag, attrs, ...kids) {
    const el = document.createElementNS(SVGNS, tag);
    if (attrs) for (const k of Object.keys(attrs)) if (attrs[k] != null) el.setAttribute(k, String(attrs[k]));
    appendKids(el, kids);
    return el;
  }

  const ICONS = {
    play: 'M4 2.5v11l9-5.5z',
    stop: 'M3.5 3.5h9v9h-9z',
    pause: 'M4 2.5h3v11H4zM9 2.5h3v11H9z',
    refresh: 'M13 3v4H9l1.6-1.6A4.5 4.5 0 1 0 12.4 10h1.6A6 6 0 1 1 11.7 4.3z',
    lock: 'M5 7V5a3 3 0 0 1 6 0v2h1v7H4V7zm1.5 0h3V5a1.5 1.5 0 0 0-3 0z',
    lockOpen: 'M4 7h7V5a1.5 1.5 0 0 0-3 0H6.5a3 3 0 0 1 6 0v2H12v7H4z',
    check: 'M6.2 11.6 2.8 8.2l1.1-1.1 2.3 2.3 5.9-5.9 1.1 1.1z',
    chevron: 'M6 3.5 10.5 8 6 12.5 5 11.5 8.5 8 5 4.5z',
    back: 'M10 3.5 5.5 8l4.5 4.5 1-1L7.5 8 11 4.5z',
    rotL: 'M3 2v4.5h4.5L5.8 4.8A4.5 4.5 0 1 1 3.5 9H2a6 6 0 1 0 2.7-5.3z',
    rotR: 'M13 2v4.5H8.5l1.7-1.7A4.5 4.5 0 1 0 12.5 9H14a6 6 0 1 1-2.7-5.3z',
    push: 'M8 2a6 6 0 1 1 0 12A6 6 0 0 1 8 2zm0 1.5a4.5 4.5 0 1 0 0 9 4.5 4.5 0 0 0 0-9zM8 6a2 2 0 1 1 0 4 2 2 0 0 1 0-4z',
    sd: 'M5 1.5h6.5L13 3v11.5H3v-11zM6 3v2.5h1V3zm2 0v2.5h1V3zm2 0v2.5h1V3z',
    trash: 'M6 2h4v1h3v1.5H3V3h3zM4 5.5h8l-.7 9H4.7z',
    download: 'M7.25 2h1.5v6.2l2.2-2.2 1 1L8 11 4.05 7l1-1 2.2 2.2zM3 12.5h10V14H3z',
    speaker: 'M1.5 6h3L8.5 2.5v11L4.5 10h-3zM10.4 5.2a3.8 3.8 0 0 1 0 5.6l-1-1.1a2.3 2.3 0 0 0 0-3.4zM12.2 3.2a6.6 6.6 0 0 1 0 9.6l-1-1.1a5.1 5.1 0 0 0 0-7.4z',
  };

  function icon(name, cls) {
    return s('svg', { viewBox: '0 0 16 16', class: 'ico' + (cls ? ' ' + cls : ''), 'aria-hidden': 'true' },
      s('path', { d: ICONS[name] || '' }));
  }

  function clear(el) { while (el.firstChild) el.removeChild(el.firstChild); return el; }

  function setText(el, text) {
    const t = text == null ? '' : String(text);
    if (el.textContent !== t) el.textContent = t;
  }

  function show(el, on) { el.hidden = !on; }

  /** Coalesces repeated calls into one per animation frame (or 50 ms when frames are paused). */
  function coalesce(fn) {
    let queued = false;
    return function () {
      if (queued) return;
      queued = true;
      const run = () => { if (!queued) return; queued = false; fn(); };
      requestAnimationFrame(run);
      setTimeout(run, 120);
    };
  }

  function debounce(fn, ms) {
    let t = null;
    return function (...args) { clearTimeout(t); t = setTimeout(() => fn.apply(this, args), ms); };
  }

  const store = {
    get(key, fallback) {
      try { const v = localStorage.getItem('scannerdeck.' + key); return v == null ? fallback : JSON.parse(v); }
      catch (e) { return fallback; }
    },
    set(key, value) {
      try { localStorage.setItem('scannerdeck.' + key, JSON.stringify(value)); } catch (e) { /* private mode */ }
    },
  };

  // ---------------------------------------------------------------------------
  // Formatting
  // ---------------------------------------------------------------------------

  function parseDate(v) {
    if (v == null) return null;
    const d = new Date(v);
    return isNaN(d.getTime()) ? null : d;
  }

  function fmtTime(v) {
    const d = parseDate(v);
    return d ? d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit', second: '2-digit' }) : '—';
  }

  function fmtShortTime(v) {
    const d = parseDate(v);
    return d ? d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }) : '—';
  }

  function fmtDate(v) {
    const d = parseDate(v);
    return d ? d.toLocaleDateString([], { month: 'short', day: 'numeric', year: 'numeric' }) : '—';
  }

  function fmtDateTime(v) {
    const d = parseDate(v);
    return d ? d.toLocaleString([], { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' }) : '—';
  }

  /** Same as ActivityView.duration: "1h 05m" or "m:ss". */
  function fmtAirtime(sec) {
    const t = Math.round(Number(sec) || 0);
    if (t >= 3600) return Math.floor(t / 3600) + 'h ' + String(Math.floor((t % 3600) / 60)).padStart(2, '0') + 'm';
    return Math.floor(t / 60) + ':' + String(t % 60).padStart(2, '0');
  }

  function fmtSeconds(sec, digits) {
    if (sec == null || !isFinite(sec)) return '—';
    return Number(sec).toFixed(digits == null ? 1 : digits) + ' s';
  }

  function fmtMinSec(sec) {
    const t = Math.max(0, Math.round(sec));
    return Math.floor(t / 60) + ':' + String(t % 60).padStart(2, '0');
  }

  const rtf = (typeof Intl !== 'undefined' && Intl.RelativeTimeFormat) ? new Intl.RelativeTimeFormat([], { numeric: 'auto' }) : null;

  function fmtRelative(v) {
    const d = parseDate(v);
    if (!d) return '—';
    const diff = (d.getTime() - serverNow()) / 1000;
    const a = Math.abs(diff);
    const units = [[60, 'second', 1], [3600, 'minute', 60], [86400, 'hour', 3600], [604800, 'day', 86400],
      [2629800, 'week', 604800], [31557600, 'month', 2629800], [Infinity, 'year', 31557600]];
    for (const [limit, unit, div] of units) {
      if (a < limit) {
        if (!rtf) return fmtDateTime(d);
        return rtf.format(Math.round(diff / div), unit);
      }
    }
    return fmtDateTime(d);
  }

  function fmtMHz(n) {
    if (n == null || !isFinite(n)) return '';
    return Number(n).toFixed(4);
  }

  function plural(n, one, many) { return n + ' ' + (n === 1 ? one : (many || one + 's')); }

  // ---------------------------------------------------------------------------
  // Global state
  // ---------------------------------------------------------------------------

  const HIT_LIMIT = 500;
  const CONSOLE_MAX = 2000;

  const S = {
    session: null,          // GET /api/session
    status: null,           // LiveStatus
    clockOffset: 0,         // serverTime - Date.now()
    hits: [],               // newest first, at most HIT_LIMIT
    hitsTotal: 0,
    hitsLoaded: false,
    console: [],            // ascending seq
    lastSeq: 0,
    showStatusPackets: false,
    consoleLoaded: false,
    activity: null,         // ActivityOverview
    discovery: null,        // DiscoveryState
    favoritesMeta: null,    // { loaded, isDirty, directory }
    audio: null,            // AudioStatus (GET /api/audio, SSE audio); { unsupported: true } on older apps
  };

  function serverNow() { return Date.now() + S.clockOffset; }

  function connState() { return S.status ? S.status.connection.state : 'disconnected'; }
  function isConnected() { return connState() === 'connected'; }

  // Simple event bus: views subscribe through update(kind, data).
  const globalListeners = [];
  function emit(kind, data) {
    for (const fn of globalListeners) { try { fn(kind, data); } catch (e) { console.error(e); } }
    if (Router.view && Router.view.update) {
      try { Router.view.update(kind, data); } catch (e) { console.error(e); }
    }
  }

  // ---------------------------------------------------------------------------
  // API
  // ---------------------------------------------------------------------------

  class ApiError extends Error {
    constructor(status, code, message) {
      super(message);
      this.status = status;
      this.code = code;
    }
  }

  const DEFAULT_MESSAGES = {
    0: 'Can’t reach ScannerDeck. Is the app running with Web Access on?',
    401: 'Access code required.',
    403: 'Request refused.',
    404: 'Not found.',
    409: 'Not possible right now.',
    429: 'Too many attempts. Wait a minute, then try again.',
    503: 'ScannerDeck is busy. Try again shortly.',
  };

  function qs(params) {
    const p = new URLSearchParams();
    for (const k of Object.keys(params)) if (params[k] != null) p.set(k, String(params[k]));
    return p.toString();
  }

  /**
   * fetch wrapper. GET by default; POST when opts.method is POST or a body is given.
   * POSTs always send Content-Type: application/json with a JSON body ({} if none).
   * Resolves to parsed JSON, or null for 204/empty bodies. Rejects with ApiError.
   */
  async function api(path, opts) {
    opts = opts || {};
    const method = opts.method || (opts.body !== undefined ? 'POST' : 'GET');
    const init = { method, headers: { Accept: 'application/json' }, credentials: 'same-origin', cache: 'no-store' };
    if (method === 'POST') {
      init.headers['Content-Type'] = 'application/json';
      init.body = JSON.stringify(opts.body == null ? {} : opts.body);
    }
    let res;
    try {
      res = await fetch(path, init);
    } catch (e) {
      throw new ApiError(0, 'network', DEFAULT_MESSAGES[0]);
    }
    let data = null;
    if (res.status !== 204 && res.status !== 205) {
      const ct = res.headers.get('Content-Type') || '';
      if (ct.indexOf('json') >= 0) {
        try { data = await res.json(); } catch (e) { data = null; }
      } else {
        try { await res.text(); } catch (e) { /* ignore */ }
      }
    }
    if (!res.ok) {
      const err = data && data.error ? data.error : {};
      const e = new ApiError(res.status, err.code || ('http_' + res.status),
        err.message || DEFAULT_MESSAGES[res.status] || ('Request failed (' + res.status + ').'));
      if (res.status === 401 && !opts.noAuthPrompt) Auth.required(e.message);
      throw e;
    }
    return data;
  }

  function post(path, body) { return api(path, { method: 'POST', body: body == null ? {} : body }); }

  /** Runs an API promise, showing any error as a toast. Resolves to the value or undefined. */
  async function attempt(promise, errorPrefix) {
    try {
      return await promise;
    } catch (e) {
      if (e instanceof ApiError && e.status === 401) return undefined; // overlay is showing
      toast((errorPrefix ? errorPrefix + ': ' : '') + (e.message || String(e)), 'error');
      return undefined;
    }
  }

  // ---------------------------------------------------------------------------
  // Toasts
  // ---------------------------------------------------------------------------

  function toast(message, kind) {
    const box = document.getElementById('toasts');
    if (!box) return;
    const t = h('div', { class: 'toast ' + (kind || 'info'), role: kind === 'error' ? 'alert' : 'status' }, message);
    t.addEventListener('click', () => t.remove());
    box.appendChild(t);
    while (box.children.length > 4) box.firstChild.remove();
    setTimeout(() => { t.classList.add('leaving'); setTimeout(() => t.remove(), 300); }, kind === 'error' ? 6000 : 3500);
  }

  // ---------------------------------------------------------------------------
  // Data updates (shared by SSE and polling)
  // ---------------------------------------------------------------------------

  function applyStatus(st) {
    if (!st || !st.connection) return;
    S.status = st;
    const ids = document.getElementById('ids-chip');
    if (ids) ids.hidden = !st.idSearchLost;
    const t = parseDate(st.serverTime);
    if (t) S.clockOffset = t.getTime() - Date.now();
    emit('status', st);
  }

  function sortHits(list) {
    list.sort((a, b) => (a.start < b.start ? 1 : a.start > b.start ? -1 : 0));
  }

  function upsertHit(list, hit, cap) {
    const i = list.findIndex(x => x.id === hit.id);
    if (i >= 0) { list[i] = hit; return false; }
    if (list.length === 0 || hit.start >= list[0].start) list.unshift(hit);
    else { list.push(hit); sortHits(list); }
    if (cap && list.length > cap) list.length = cap;
    return true;
  }

  function applyHitEvent(d) {
    if (!d || !d.hit) return;
    const added = upsertHit(S.hits, d.hit, HIT_LIMIT);
    if (added && d.op === 'insert') S.hitsTotal += 1;
    emit('hit', d);
  }

  function applyHitsCleared() {
    S.hits = [];
    S.hitsTotal = 0;
    emit('hits_cleared');
  }

  async function loadHits(limit) {
    const data = await api('/api/hits?' + qs({ limit: limit || HIT_LIMIT }));
    if (!data) return;
    if (!limit || limit >= HIT_LIMIT) {
      S.hits = data.hits.slice();
    } else {
      // Polling: merge the newest few into what we have.
      if (data.total === 0) S.hits = [];
      else for (let i = data.hits.length - 1; i >= 0; i--) upsertHit(S.hits, data.hits[i], HIT_LIMIT);
    }
    S.hitsTotal = data.total;
    S.hitsLoaded = true;
    emit('hits_loaded');
  }

  function appendConsole(lines) {
    if (!lines || !lines.length) return [];
    const fresh = lines.filter(l => l.seq > S.lastSeq);
    if (!fresh.length) return [];
    for (const l of fresh) S.console.push(l);
    S.lastSeq = fresh[fresh.length - 1].seq;
    if (S.console.length > CONSOLE_MAX) S.console.splice(0, S.console.length - CONSOLE_MAX);
    emit('console', fresh);
    return fresh;
  }

  function applyConsoleCleared() {
    S.console = [];
    // Keep lastSeq: sequence numbers keep increasing after a clear.
    emit('console_cleared');
  }

  async function loadConsole() {
    const incremental = S.consoleLoaded && S.lastSeq > 0;
    const data = await api('/api/console?' + qs(incremental ? { after: S.lastSeq, limit: 2000 } : { limit: 500 }));
    if (!data) return;
    S.showStatusPackets = !!data.showStatusPackets;
    if (incremental && data.lastSeq < S.lastSeq) {
      // The app restarted (sequence went backwards): start over.
      S.console = []; S.lastSeq = 0; S.consoleLoaded = false;
      emit('console_cleared');
      return loadConsole();
    }
    if (!incremental) {
      S.console = data.lines.slice(-CONSOLE_MAX);
      S.lastSeq = data.lastSeq || (S.console.length ? S.console[S.console.length - 1].seq : 0);
      S.consoleLoaded = true;
      emit('console_reset');
    } else {
      appendConsole(data.lines);
      if (data.lastSeq > S.lastSeq) S.lastSeq = data.lastSeq;
    }
    emit('console_options');
  }

  function applyActivity(a) {
    if (!a) return;
    S.activity = a;
    emit('activity', a);
  }

  function applyDiscovery(d) {
    if (!d) return;
    S.discovery = d;
    emit('discovery', d);
  }

  async function loadStatus() { applyStatus(await api('/api/status')); }
  async function loadDiscovery() { applyDiscovery(await api('/api/discovery')); }
  async function loadActivity() { applyActivity(await api('/api/activity')); }

  // ---------------------------------------------------------------------------
  // Live link: one EventSource, with polling fallback
  // ---------------------------------------------------------------------------

  const SSE_HANDLERS = {
    status: applyStatus,
    hit: applyHitEvent,
    hits_cleared: applyHitsCleared,
    console: d => appendConsole(d && d.lines),
    console_cleared: applyConsoleCleared,
    activity: applyActivity,
    discovery: applyDiscovery,
    favorites: d => { S.favoritesMeta = d; emit('favorites', d); },
    audio: d => applyAudio(d),
  };

  const Link = {
    es: null,
    mode: 'idle',          // idle | connecting | sse | reconnecting | polling | offline
    errors: [],
    pollTimers: [],
    retryTimer: null,
    pollBusy: {},
    running: false,

    start() {
      this.running = true;
      if (typeof window.EventSource !== 'function') { this.startPolling(); return; }
      this.connect();
    },

    stop() {
      this.running = false;
      this.closeES();
      this.stopPolling();
      clearTimeout(this.retryTimer);
      this.retryTimer = null;
      this.errors = [];
    },

    closeES() {
      if (this.es) {
        this.es.onopen = null;
        this.es.onerror = null;
        try { this.es.close(); } catch (e) { /* ignore */ }
        this.es = null;
      }
    },

    connect() {
      if (!this.running) return;
      this.closeES();
      let es;
      try {
        es = new EventSource('/api/events');
      } catch (e) {
        this.startPolling();
        return;
      }
      this.es = es;
      if (this.mode !== 'polling') this.setMode('connecting');
      es.onopen = () => {
        if (this.es !== es) return;
        this.stopPolling();
        clearTimeout(this.retryTimer);
        this.retryTimer = null;
        this.setMode('sse');
        refreshAll();
      };
      es.onerror = () => { if (this.es === es) this.onError(es); };
      for (const name of Object.keys(SSE_HANDLERS)) {
        es.addEventListener(name, ev => {
          if (this.es !== es) return;
          let data;
          try { data = JSON.parse(ev.data); } catch (e) { return; }
          SSE_HANDLERS[name](data);
        });
      }
    },

    onError(es) {
      const now = Date.now();
      this.errors = this.errors.filter(t => now - t < 30000);
      this.errors.push(now);
      if (es.readyState === 2 /* CLOSED */) {
        // A 401 or 503 (or any non-stream response) closes EventSource for good.
        this.closeES();
        this.afterClosed();
        return;
      }
      // CONNECTING: the browser retries on its own (retry: 3000).
      if (this.errors.length >= 3) {
        this.closeES();
        this.startPolling();
      } else if (this.mode !== 'polling') {
        this.setMode('reconnecting');
      }
    },

    async afterClosed() {
      let sess = null;
      try {
        sess = await api('/api/session', { noAuthPrompt: true });
      } catch (e) {
        this.startPolling(); // probably offline; polling marks it and keeps trying
        return;
      }
      S.session = sess;
      if (sess && sess.authRequired && !sess.authenticated) {
        Auth.required();
        return;
      }
      this.startPolling(); // most likely 503: too many event streams
    },

    startPolling() {
      if (!this.running) return;
      if (!this.pollTimers.length) {
        this.stopPolling();
        this.setMode('polling');
        const every = (ms, fn, key) => {
          const tick = async () => {
            if (this.pollBusy[key] || document.hidden) return;
            this.pollBusy[key] = true;
            try {
              await fn();
              if (this.mode === 'offline') this.setMode('polling');
            } catch (e) {
              if (e instanceof ApiError && e.status === 0) this.setMode('offline');
            } finally {
              this.pollBusy[key] = false;
            }
          };
          this.pollTimers.push(setInterval(tick, ms));
          tick();
        };
        every(1000, loadStatus, 'status');
        every(3000, () => loadHits(50), 'hits');
        every(2000, () => (Router.name === 'console' ? loadConsole() : null), 'console');
        every(5000, () => (Router.name === 'discovery' ? loadDiscovery() : null), 'discovery');
        every(10000, () => (Router.name === 'activity' ? loadActivity() : null), 'activity');
        every(1000, () => (Router.name === 'live' && !(S.audio && S.audio.unsupported) ? loadAudio() : null), 'audio');
        if (!S.hitsLoaded) attempt(loadHits());
        if (Router.view && Router.view.refresh) Router.view.refresh();
      }
      // Try the event stream again every 60 s.
      clearTimeout(this.retryTimer);
      if (typeof window.EventSource === 'function') {
        this.retryTimer = setTimeout(() => { this.errors = []; this.connect(); }, 60000);
      }
    },

    stopPolling() {
      for (const t of this.pollTimers) clearInterval(t);
      this.pollTimers = [];
      this.pollBusy = {};
      if (this.mode === 'polling' || this.mode === 'offline') this.mode = 'idle';
    },

    setMode(mode) {
      this.mode = mode;
      const el = document.getElementById('link-state');
      if (!el) return;
      const labels = {
        idle: 'Idle', connecting: 'Connecting…', sse: 'Online', reconnecting: 'Reconnecting…',
        polling: 'Polling', offline: 'Offline', auth: 'Signed out',
      };
      el.className = 'link-state ' + mode;
      setText(el.querySelector('.link-label'), labels[mode] || mode);
      el.title = mode === 'polling'
        ? 'Live updates unavailable; refreshing every few seconds'
        : mode === 'sse' ? 'Receiving live updates' : 'Connection to ScannerDeck';
    },
  };

  /** Called on every stream open: refetch everything the stream might have missed. */
  function refreshAll() {
    attempt(loadStatus());
    attempt(loadHits());
    attempt(loadConsole());
    attempt(loadDiscovery());
    attempt(loadAudio());
    if (Router.view && Router.view.refresh) Router.view.refresh();
  }

  document.addEventListener('visibilitychange', () => {
    if (document.hidden || !Link.running) return;
    if (Link.mode === 'polling' || Link.mode === 'offline') {
      attempt(loadStatus());
      if (Router.view && Router.view.refresh) Router.view.refresh();
    } else if (!Link.es) {
      Link.connect();
    }
  });

  // ---------------------------------------------------------------------------
  // Auth overlay
  // ---------------------------------------------------------------------------

  const Auth = {
    showing: false,

    required(message) {
      if (this.showing) return;
      this.showing = true;
      Link.stop();
      if (LiveAudio.want) LiveAudio.stop();
      Link.setMode('auth');
      const overlay = document.getElementById('auth');
      setText(document.getElementById('auth-message'),
        message || 'Enter the access code shown in ScannerDeck ▸ Settings ▸ Web Access.');
      setText(document.getElementById('auth-error'), '');
      overlay.hidden = false;
      document.body.classList.add('locked');
      const input = document.getElementById('auth-code');
      setTimeout(() => { try { input.focus(); } catch (e) { /* ignore */ } }, 50);
    },

    hide() {
      this.showing = false;
      document.getElementById('auth').hidden = true;
      document.body.classList.remove('locked');
    },

    async submit(ev) {
      ev.preventDefault();
      const input = document.getElementById('auth-code');
      const btn = document.getElementById('auth-submit');
      const errEl = document.getElementById('auth-error');
      const code = input.value.trim();
      if (!code) { setText(errEl, 'Enter the access code.'); return; }
      btn.disabled = true;
      setText(errEl, '');
      try {
        await api('/api/session', { method: 'POST', body: { code }, noAuthPrompt: true });
        input.value = '';
        this.hide();
        boot();
      } catch (e) {
        if (e.status === 401) setText(errEl, 'That code isn’t right. Check ScannerDeck ▸ Settings ▸ Web Access.');
        else if (e.status === 429) setText(errEl, 'Too many attempts. Wait a minute, then try again.');
        else setText(errEl, e.message);
        input.select();
      } finally {
        btn.disabled = false;
      }
    },

    async logout() {
      await attempt(post('/api/session/logout'));
      Player.stop();
      this.required('Signed out. Enter the access code to sign in again.');
    },
  };

  // ---------------------------------------------------------------------------
  // Audio player: one shared <audio> element with a queue (Play All)
  // ---------------------------------------------------------------------------

  const Player = {
    audio: null,
    queue: [],             // Clip[]
    index: -1,
    key: null,             // what is playing: 'tg:<system>|<site>|<tgid>' for Play All, 'clip:<id>' for one
    title: '',
    blocked: false,        // the browser refused play() without a user gesture

    init() {
      this.audio = document.getElementById('audio');
      const a = this.audio;
      a.addEventListener('ended', () => this.advance());
      a.addEventListener('error', () => {
        if (!a.getAttribute('src')) return;
        const c = this.current();
        toast('Couldn’t play clip' + (c && c.time ? ' from ' + fmtTime(c.time) : '') + '.', 'error');
        this.advance();
      });
      a.addEventListener('play', () => this.render());
      a.addEventListener('pause', () => this.render());
      a.addEventListener('playing', () => { this.blocked = false; this.render(); });
      a.addEventListener('timeupdate', () => this.renderProgress());
      a.addEventListener('loadedmetadata', () => this.renderProgress());
      document.getElementById('player-play').addEventListener('click', () => this.togglePause());
      document.getElementById('player-next').addEventListener('click', () => this.advance());
      document.getElementById('player-stop').addEventListener('click', () => this.stop());
      if ('mediaSession' in navigator) {
        const ms = navigator.mediaSession;
        const set = (name, fn) => { try { ms.setActionHandler(name, fn); } catch (e) { /* unsupported */ } };
        set('play', () => this.togglePause(true));
        set('pause', () => { a.pause(); });
        set('stop', () => this.stop());
        set('nexttrack', () => this.advance());
      }
    },

    current() { return this.index >= 0 ? this.queue[this.index] || null : null; },
    isPlaying() { return this.key != null && !this.audio.paused; },
    isKey(key) { return this.key === key; },

    /** Call synchronously inside a tap handler before any await, so iOS lets us play later. */
    prime() {
      const a = this.audio;
      if (a.dataset.primed) return;
      a.dataset.primed = '1';
      try { a.load(); } catch (e) { /* ignore */ }
    },

    /** Starts a queue. Call from a user gesture (tap). */
    playQueue(clips, key, title) {
      const list = (clips || []).filter(c => c && c.url);
      if (!list.length) { toast('No clips to play.'); return; }
      this.queue = list;
      this.index = -1;
      this.key = key;
      this.title = title || 'Clips';
      document.getElementById('player').hidden = false;
      document.body.classList.add('has-player');
      this.advance();
    },

    advance() {
      if (!this.key) return;
      this.index += 1;
      if (this.index >= this.queue.length) { this.stop(); return; }
      const c = this.queue[this.index];
      const a = this.audio;
      a.src = c.url;
      this.blocked = false;
      const p = a.play();
      if (p && p.catch) {
        p.catch(err => {
          if (err && err.name === 'NotAllowedError') { this.blocked = true; this.render(); }
          // AbortError: superseded by a newer src; NotSupportedError is followed by an 'error' event.
        });
      }
      this.updateMediaSession();
      this.render();
    },

    togglePause(forcePlay) {
      const a = this.audio;
      if (!this.key) return;
      if (a.paused || forcePlay === true) {
        const p = a.play();
        if (p && p.catch) p.catch(() => { this.blocked = true; this.render(); });
      } else {
        a.pause();
      }
    },

    stop() {
      const a = this.audio;
      this.queue = [];
      this.index = -1;
      this.key = null;
      this.blocked = false;
      try { a.pause(); } catch (e) { /* ignore */ }
      a.removeAttribute('src');
      try { a.load(); } catch (e) { /* ignore */ }
      document.getElementById('player').hidden = true;
      document.body.classList.remove('has-player');
      if ('mediaSession' in navigator) { try { navigator.mediaSession.metadata = null; } catch (e) { /* ignore */ } }
      this.render();
    },

    updateMediaSession() {
      if (!('mediaSession' in navigator) || typeof window.MediaMetadata !== 'function') return;
      const c = this.current();
      try {
        navigator.mediaSession.metadata = new MediaMetadata({
          title: this.title,
          artist: c && c.time ? fmtDateTime(c.time) : 'ScannerDeck',
          album: 'Clip ' + (this.index + 1) + ' of ' + this.queue.length,
        });
      } catch (e) { /* ignore */ }
    },

    render() {
      const c = this.current();
      const playing = this.key != null && !this.audio.paused;
      const btn = document.getElementById('player-play');
      btn.classList.toggle('is-playing', playing);
      btn.setAttribute('aria-label', playing ? 'Pause' : 'Play');
      document.getElementById('player').classList.toggle('blocked', this.blocked);
      setText(document.getElementById('player-title'), this.key ? this.title : '');
      let sub = '';
      if (c) {
        sub = (this.queue.length > 1 ? 'Clip ' + (this.index + 1) + ' of ' + this.queue.length + ' · ' : '')
          + (c.time != null ? fmtDate(c.time) + ' ' + fmtTime(c.time) : 'Unknown time')
          + (c.durationSeconds != null ? ' · ' + fmtSeconds(c.durationSeconds) : '');
      }
      if (this.blocked) sub = 'Tap ▶ to start playback';
      setText(document.getElementById('player-sub'), sub);
      document.getElementById('player-next').disabled = !(this.key && this.index < this.queue.length - 1);
      this.renderProgress();
      emit('player');
    },

    renderProgress() {
      const bar = document.getElementById('player-bar');
      const a = this.audio;
      const d = a.duration;
      bar.value = d && isFinite(d) && d > 0 ? Math.min(1, a.currentTime / d) : 0;
    },
  };

  const clipListCache = new Map(); // key -> { at, data }

  function tgKey(system, site, tgid) { return 'tg:' + system + '|' + site + '|' + tgid; }

  async function fetchClips(system, site, tgid) {
    const data = await api('/api/clips?' + qs({ system, site, tgid }));
    clipListCache.set(tgKey(system, site, tgid), { at: Date.now(), data });
    return data;
  }

  /** Play-all toggle for a talkgroup, from a tap. Uses a cached list when fresh so play() stays in the gesture. */
  async function toggleTalkgroupClips(system, site, tgid, name) {
    const key = tgKey(system, site, tgid);
    if (Player.isKey(key)) { Player.stop(); return; }
    Player.prime();
    const cached = clipListCache.get(key);
    if (cached && Date.now() - cached.at < 60000) {
      Player.playQueue(cached.data.clips, key, cached.data.name || name);
      return;
    }
    const data = await attempt(fetchClips(system, site, tgid), 'Clips');
    if (!data) return;
    Player.playQueue(data.clips, key, data.name || name);
  }

  // ---------------------------------------------------------------------------
  // Live audio: GET /api/audio/live is raw PCM16LE mono 16 kHz (chunked, endless). It is read
  // with fetch() + ReadableStream and played through Web Audio: each ~50 ms of samples becomes
  // an AudioBufferSourceNode scheduled back to back, ~0.4 s ahead (the jitter buffer).
  // ---------------------------------------------------------------------------

  const AUDIO_RATE = 16000;
  const AUDIO_TARGET = 0.4;      // seconds queued ahead of the output (jitter buffer)
  const AUDIO_MAX = 1.2;         // more than this queued (clock drift, a burst after a stall): drop to AUDIO_TARGET
  const AUDIO_MIN_CHUNK = 800;   // samples per scheduled buffer (50 ms)
  const AUDIO_STALL_MS = 4000;   // no bytes for this long: reconnect
  const AUDIO_START_GRACE_MS = 1500; // the context may still be resuming this long after a tap
  const AUDIO_FROZEN_MS = 1000;  // on return to the page, no bytes for this long: the page was frozen, reconnect
  // iPhone/iPad (iPadOS reports itself as a Mac with touch).
  const IS_IOS = /iP(hone|ad|od)/.test(navigator.userAgent || '')
    || (/Macintosh/.test(navigator.userAgent || '') && navigator.maxTouchPoints > 1);
  const DB_FLOOR = -120;

  /** Runs fn, swallowing a throw or a rejected promise (stream cancel after abort rejects). */
  function quietly(fn) {
    try { const p = fn(); if (p && p.catch) p.catch(() => {}); } catch (e) { /* ignore */ }
  }

  function toDb(x) { return x > 0 ? Math.max(DB_FLOOR, 20 * Math.log10(x)) : DB_FLOOR; }

  const LiveAudio = {
    want: false,           // the user asked to listen
    state: 'idle',         // idle | connecting | buffering | playing | waiting | suspended | error
    message: '',
    ctx: null,
    gain: null,
    native16k: true,       // AudioContext.createBuffer accepts 16 kHz
    abort: null,
    gen: 0,                // bumps on every connect/stop; stale readers check it
    carry: -1,             // odd byte left over from the previous chunk
    pending: [],
    pendingLen: 0,
    nextTime: 0,           // AudioContext time where the next buffer starts (0 = not started)
    playStart: 0,          // AudioContext time the current run of buffers starts playing
    dropping: false,
    resampleCarry: null,   // last sample of the previous buffer (fallback resampler)
    retryTimer: null,
    retryDelay: 0,
    retryAt: 0,
    stallTimer: null,
    lastData: 0,
    connectedAt: 0,
    volume: Math.min(1, Math.max(0, Number(store.get('audio.volume', 0.8)) || 0)),
    level: { rms: DB_FLOOR, peak: DB_FLOOR, at: 0 },
    stats: {
      connects: 0, reconnects: 0, bytes: 0, chunks: 0, oddChunks: 0, scheduledSamples: 0, buffers: 0,
      underruns: 0, drops: 0, droppedSamples: 0, errors: 0, lastError: '', firstAudioMs: null,
    },
    startedAt: 0,

    /** Call synchronously from a tap/click: creates/resumes the AudioContext inside the gesture (iOS). */
    start() {
      if (!this.ensureContext()) return;
      this.want = true;
      this.retryDelay = 0;
      this.startedAt = performance.now();
      this.stats.firstAudioMs = null;
      this.connect();
    },

    /**
     * From a tap after the browser paused us (iOS call, Siri, another app, screen lock): resume
     * the context inside the gesture, then open a fresh stream (no backlog).
     */
    resume() {
      if (!this.ensureContext()) return;
      this.retryDelay = 0;
      this.startedAt = performance.now();
      this.connect();
    },

    stop() {
      this.want = false;
      this.gen += 1;
      if (this.abort) { try { this.abort.abort(); } catch (e) { /* ignore */ } }
      this.abort = null;
      clearTimeout(this.retryTimer);
      this.retryTimer = null;
      clearInterval(this.stallTimer);
      this.stallTimer = null;
      this.resetBuffer();
      if (this.ctx) {
        // Silence whatever is still scheduled: drop the old gain node, make a fresh one.
        try { this.gain.disconnect(); } catch (e) { /* ignore */ }
        this.makeGain();
        if (this.ctx.state === 'running') { const p = this.ctx.suspend(); if (p && p.catch) p.catch(() => {}); }
      }
      this.level = { rms: DB_FLOOR, peak: DB_FLOOR, at: 0 };
      this.setState('idle', '');
    },

    ensureContext() {
      const AC = window.AudioContext || window.webkitAudioContext;
      if (!AC) { this.setState('error', 'This browser can’t play live audio.'); return false; }
      // Safari 16.4+ (iOS): play even with the ring/silent switch on, like a media app. Set before
      // the context is created; older iOS mutes Web Audio in silent mode (the UI hints at it).
      try { if (navigator.audioSession && navigator.audioSession.type !== 'playback') navigator.audioSession.type = 'playback'; } catch (e) { /* ignore */ }
      if (!this.ctx) {
        try { this.ctx = new AC({ latencyHint: 'interactive' }); } catch (e) {
          try { this.ctx = new AC(); } catch (e2) { this.setState('error', 'Couldn’t start audio playback in this browser.'); return false; }
        }
        try { this.ctx.createBuffer(1, 1, AUDIO_RATE); this.native16k = true; } catch (e) { this.native16k = false; }
        this.makeGain();
        this.ctx.addEventListener('statechange', () => this.onContextState());
      }
      // Resume and play one silent sample inside the gesture; older iOS needs both.
      try { const p = this.ctx.resume(); if (p && p.catch) p.catch(() => {}); } catch (e) { /* ignore */ }
      try {
        const b = this.ctx.createBuffer(1, 1, this.ctx.sampleRate);
        const src = this.ctx.createBufferSource();
        src.buffer = b;
        src.connect(this.ctx.destination);
        src.start(0);
      } catch (e) { /* ignore */ }
      return true;
    },

    makeGain() {
      this.gain = this.ctx.createGain();
      this.gain.gain.value = this.volume;
      this.gain.connect(this.ctx.destination);
    },

    setVolume(v) {
      this.volume = Math.min(1, Math.max(0, v));
      store.set('audio.volume', this.volume);
      if (this.gain) {
        try { this.gain.gain.setTargetAtTime(this.volume, this.ctx.currentTime, 0.02); } catch (e) { this.gain.gain.value = this.volume; }
      }
    },

    onContextState() {
      if (!this.want || !this.ctx) return;
      if (this.ctx.state === 'running') {
        // Back from a pause, or the page was frozen: start a fresh stream rather than playing
        // whatever piled up in the socket meanwhile.
        if (this.state === 'suspended' || this.frozen()) this.connect();
      } else if (performance.now() - this.startedAt > AUDIO_START_GRACE_MS) {
        // 'suspended' (backgrounded, or no gesture) or 'interrupted' (iOS: call, Siri, another app).
        // A stale 'suspended' event right after a tap (the previous Stop's suspend()) is ignored;
        // the 100 ms check below catches a context that really never starts.
        this.pauseForBrowser();
      }
    },

    /**
     * The browser stopped our AudioContext: close the stream (nothing can play, and the server
     * would otherwise keep sending into a socket that piles up) and offer Resume.
     */
    pauseForBrowser() {
      if (!this.want || this.state === 'suspended') return;
      this.gen += 1;
      if (this.abort) { try { this.abort.abort(); } catch (e) { /* ignore */ } }
      this.abort = null;
      clearTimeout(this.retryTimer);
      this.retryTimer = null;
      clearInterval(this.stallTimer);
      this.stallTimer = null;
      this.resetBuffer();
      this.level = { rms: DB_FLOOR, peak: DB_FLOOR, at: 0 };
      const interrupted = this.ctx && this.ctx.state === 'interrupted';
      this.setState('suspended', interrupted
        ? 'Paused: a call or another app is using the audio. Tap Resume.'
        : 'Paused by the browser. Tap Resume.');
    },

    /** Connected, but no bytes for a while: the page was frozen (iOS background) or the link died. */
    frozen() {
      return (this.state === 'buffering' || this.state === 'playing')
        && performance.now() - this.lastData > AUDIO_FROZEN_MS;
    },

    /**
     * The page is visible again (visibilitychange, pageshow, focus). Resumes the context if the
     * browser allows it without a tap (a statechange then reconnects), reconnects a frozen
     * stream, and skips the backoff of a pending retry.
     */
    wake() {
      if (!this.want || !this.ctx) return;
      if (this.ctx.state !== 'running') {
        try { const p = this.ctx.resume(); if (p && p.catch) p.catch(() => {}); } catch (e) { /* ignore */ }
        return;
      }
      if (this.state === 'suspended' || this.state === 'waiting' || this.frozen()) {
        this.retryDelay = 0;
        this.connect();
      }
    },

    resetBuffer() {
      this.carry = -1;
      this.pending = [];
      this.pendingLen = 0;
      this.nextTime = 0;
      this.dropping = false;
      this.resampleCarry = null;
    },

    async connect() {
      clearTimeout(this.retryTimer);
      this.retryTimer = null;
      clearInterval(this.stallTimer);
      this.stallTimer = null;
      if (!this.want) return;
      const gen = ++this.gen;
      if (this.abort) { try { this.abort.abort(); } catch (e) { /* ignore */ } }
      const ac = typeof AbortController === 'function' ? new AbortController() : null;
      this.abort = ac;
      this.resetBuffer();
      if (this.stats.connects > 0) this.stats.reconnects += 1;
      this.stats.connects += 1;
      this.setState('connecting', '');
      let res;
      try {
        res = await fetch('/api/audio/live', {
          credentials: 'same-origin', cache: 'no-store', signal: ac ? ac.signal : undefined,
          headers: { Accept: 'audio/L16, application/json' },
        });
      } catch (e) {
        if (gen === this.gen) this.failed('network', DEFAULT_MESSAGES[0], 0);
        return;
      }
      if (gen !== this.gen) { if (res.body) quietly(() => res.body.cancel()); return; }
      if (!res.ok) {
        let msg = null;
        let code = null;
        try { const j = await res.json(); if (j && j.error) { msg = j.error.message; code = j.error.code; } } catch (e) { /* not JSON */ }
        if (gen !== this.gen) return;
        if (res.status === 401) { this.stop(); Auth.required(msg); return; }
        if (res.status === 404) { this.want = false; this.setState('error', 'This version of ScannerDeck has no live audio.'); return; }
        this.failed(code || 'http_' + res.status, msg || DEFAULT_MESSAGES[res.status] || 'Live audio failed (' + res.status + ').', res.status);
        return;
      }
      if (!res.body || typeof res.body.getReader !== 'function') {
        this.want = false;
        this.setState('error', 'This browser can’t stream live audio.');
        return;
      }
      const reader = res.body.getReader();
      this.lastData = performance.now();
      this.connectedAt = this.lastData;
      this.setState('buffering', '');
      this.stallTimer = setInterval(() => {
        if (gen !== this.gen) return;
        if (performance.now() - this.lastData > AUDIO_STALL_MS) {
          if (ac) { try { ac.abort(); } catch (e) { /* ignore */ } }
          quietly(() => reader.cancel());
          this.failed('stalled', 'No audio is arriving.', 0);
        }
      }, 1000);
      try {
        for (;;) {
          const r = await reader.read();
          if (gen !== this.gen) { quietly(() => reader.cancel()); return; }
          if (r.done) break;
          if (r.value && r.value.byteLength) this.onBytes(r.value);
        }
      } catch (e) {
        if (gen !== this.gen) return;
        this.failed('network', 'The audio connection dropped.', 0);
        return;
      }
      if (gen === this.gen) this.failed('ended', 'The audio stream ended.', 0);
    },

    /** Schedules a reconnect with backoff (0.5 s doubling to 10 s; slower when audio isn't running). */
    failed(code, message, status) {
      clearInterval(this.stallTimer);
      this.stallTimer = null;
      this.gen += 1; // ignore the old reader from here on
      if (this.abort) { try { this.abort.abort(); } catch (e) { /* ignore */ } this.abort = null; }
      this.stats.errors += 1;
      this.stats.lastError = code + ': ' + message;
      if (!this.want) return;
      const base = status === 409 || status === 503 ? 3000 : 500;
      this.retryDelay = Math.min(10000, Math.max(base, this.retryDelay * 2));
      this.retryAt = Date.now() + this.retryDelay;
      this.setState('waiting', message);
      this.retryTimer = setTimeout(() => this.connect(), this.retryDelay);
    },

    onBytes(u8) {
      const now = performance.now();
      this.lastData = now;
      if (now - this.connectedAt > 5000) this.retryDelay = 0; // healthy again: reset the backoff
      this.stats.bytes += u8.byteLength;
      this.stats.chunks += 1;
      let bytes = u8;
      if (this.carry >= 0) {
        const merged = new Uint8Array(u8.byteLength + 1);
        merged[0] = this.carry;
        merged.set(u8, 1);
        bytes = merged;
        this.carry = -1;
      }
      if (bytes.byteLength & 1) {
        this.stats.oddChunks += 1;
        this.carry = bytes[bytes.byteLength - 1];
      }
      const n = bytes.byteLength >> 1;
      if (!n) return;
      const out = new Float32Array(n);
      const dv = new DataView(bytes.buffer, bytes.byteOffset, n * 2);
      let sum = 0;
      let peak = 0;
      for (let i = 0; i < n; i++) {
        const v = dv.getInt16(i * 2, true) / 32768;
        out[i] = v;
        sum += v * v;
        const a = v < 0 ? -v : v;
        if (a > peak) peak = a;
      }
      this.meter(toDb(Math.sqrt(sum / n)), toDb(peak));
      this.pending.push(out);
      this.pendingLen += n;
      if (this.pendingLen >= AUDIO_MIN_CHUNK) this.flush();
    },

    /** Local meter while listening: fast attack, ~300 ms release, peak hold ~1 s. */
    meter(rms, peak) {
      const L = this.level;
      const t = performance.now();
      const dt = L.at ? Math.min(1, (t - L.at) / 1000) : 1;
      L.rms = rms >= L.rms ? rms : Math.max(rms, L.rms - 100 * dt); // release ~100 dB/s
      if (peak >= L.peak || t - (L.peakAt || 0) > 1000) { L.peak = peak; L.peakAt = t; }
      L.at = t;
    },

    flush() {
      const len = this.pendingLen;
      let data;
      if (this.pending.length === 1) data = this.pending[0];
      else {
        data = new Float32Array(len);
        let o = 0;
        for (const p of this.pending) { data.set(p, o); o += p.length; }
      }
      this.pending = [];
      this.pendingLen = 0;
      const ctx = this.ctx;
      if (!ctx || ctx.state !== 'running') {
        this.stats.drops += 1;
        this.stats.droppedSamples += len;
        return;
      }
      const now = ctx.currentTime;
      const ahead = this.nextTime - now;
      if (this.nextTime === 0 || ahead < 0.02) {
        // Start, or an underrun: queue up a fresh jitter buffer.
        if (this.nextTime !== 0) this.stats.underruns += 1;
        this.nextTime = now + AUDIO_TARGET;
        this.playStart = this.nextTime;
        this.resampleCarry = null;
        this.dropping = false;
        if (this.state !== 'buffering') this.setState('buffering', '');
      } else if (ahead > AUDIO_MAX) {
        this.dropping = true;
      }
      if (this.dropping) {
        if (ahead > AUDIO_TARGET) {
          this.stats.drops += 1;
          this.stats.droppedSamples += len;
          return;
        }
        this.dropping = false;
      }
      let buf;
      try {
        buf = this.native16k ? this.bufferNative(data) : this.bufferResampled(data);
      } catch (e) {
        this.native16k = false;
        buf = this.bufferResampled(data);
      }
      const src = ctx.createBufferSource();
      src.buffer = buf;
      src.connect(this.gain);
      // Detach finished nodes promptly (WebKit keeps connected nodes around longer).
      src.onended = () => { try { src.disconnect(); } catch (e) { /* ignore */ } };
      src.start(this.nextTime);
      this.nextTime += len / AUDIO_RATE;
      this.stats.buffers += 1;
      this.stats.scheduledSamples += len;
      if (this.stats.firstAudioMs == null) this.stats.firstAudioMs = Math.round(performance.now() - this.startedAt + AUDIO_TARGET * 1000);
    },

    bufferNative(data) {
      const buf = this.ctx.createBuffer(1, data.length, AUDIO_RATE);
      if (buf.copyToChannel) buf.copyToChannel(data, 0); else buf.getChannelData(0).set(data);
      return buf;
    },

    /** Linear interpolation to the context rate, for browsers that refuse 16 kHz buffers. */
    bufferResampled(data) {
      const rate = this.ctx.sampleRate;
      const ratio = AUDIO_RATE / rate;
      const outLen = Math.max(1, Math.round(data.length / ratio));
      const buf = this.ctx.createBuffer(1, outLen, rate);
      const ch = buf.getChannelData(0);
      const prev = this.resampleCarry == null ? data[0] : this.resampleCarry;
      for (let i = 0; i < outLen; i++) {
        const x = i * ratio - 1; // one sample of delay so the previous buffer's tail joins smoothly
        const i0 = Math.floor(x);
        const f = x - i0;
        const a = i0 < 0 ? prev : data[i0];
        const b = i0 + 1 < data.length ? data[i0 + 1] : data[data.length - 1];
        ch[i] = a + (b - a) * f;
      }
      this.resampleCarry = data[data.length - 1];
      return buf;
    },

    /** Seconds of audio queued ahead of the output. */
    queued() {
      if (!this.ctx || !this.nextTime) return 0;
      return Math.max(0, this.nextTime - this.ctx.currentTime);
    },

    /** Approximate delay from the stream to the speaker. */
    latency() {
      if (!this.ctx) return 0;
      return this.queued() + (this.ctx.baseLatency || 0) + (this.ctx.outputLatency || 0);
    },

    setState(state, message) {
      this.state = state;
      this.message = message || '';
      emit('live_audio');
    },

    /** For tests and troubleshooting: window.scannerDeckAudioDebug(). */
    debug() {
      return Object.assign({
        state: this.state, want: this.want, message: this.message,
        contextState: this.ctx ? this.ctx.state : null, contextRate: this.ctx ? this.ctx.sampleRate : null,
        native16k: this.native16k, queuedMs: Math.round(this.queued() * 1000), latencyMs: Math.round(this.latency() * 1000),
        levelRms: Math.round(this.level.rms * 10) / 10, levelPeak: Math.round(this.level.peak * 10) / 10,
        volume: this.volume, retryDelay: this.retryDelay,
      }, this.stats);
    },
  };
  window.scannerDeckAudioDebug = () => LiveAudio.debug();

  setInterval(() => {
    const A = LiveAudio;
    if (!A.want || !A.ctx) return;
    // While buffering, flip to 'playing' once the first scheduled audio reaches the output.
    if (A.state === 'buffering' && A.nextTime && A.ctx.currentTime >= A.playStart) A.setState('playing', '');
    // The context never started, or stopped without a statechange event (older WebKit).
    if (A.ctx.state !== 'running' && A.state !== 'suspended' && A.state !== 'error'
      && performance.now() - A.startedAt > AUDIO_START_GRACE_MS) A.pauseForBrowser();
  }, 100);

  document.addEventListener('visibilitychange', () => { if (!document.hidden) LiveAudio.wake(); });
  window.addEventListener('pageshow', () => LiveAudio.wake());
  window.addEventListener('focus', () => LiveAudio.wake());
  document.addEventListener('resume', () => LiveAudio.wake()); // Page Lifecycle: unfrozen (Chrome)
  // Any tap while the browser has us paused may resume the context (iOS only allows that inside a
  // gesture); the statechange to 'running' then reconnects. touchend is what iOS counts as a gesture.
  function resumeOnGesture(ev) {
    const A = LiveAudio;
    if (!A.want || !A.ctx || A.ctx.state === 'running') return;
    // Listen/Resume and the header chip handle their own taps. Resuming here first would let the
    // statechange relabel Resume as Stop before the click lands, and the click would then stop.
    const t = ev.target;
    if (t && t.closest && t.closest('.listen-btn, #audio-chip')) return;
    A.ensureContext();
  }
  document.addEventListener('touchend', resumeOnGesture, { capture: true, passive: true });
  document.addEventListener('click', resumeOnGesture, true);

  /** Server-side audio status (GET /api/audio, SSE `audio`). null = not loaded, { unsupported: true } = old app. */
  function applyAudio(a) {
    if (!a) return;
    S.audio = a;
    emit('audio', a);
  }

  async function loadAudio() {
    try {
      applyAudio(await api('/api/audio'));
    } catch (e) {
      if (e instanceof ApiError && e.status === 404) applyAudio({ unsupported: true });
      else throw e;
    }
  }

  /** Plays a hit's clip (hit.clipURL) in the shared player, or stops it. Call from a tap. */
  function toggleHitClip(hit) {
    const key = 'hit:' + hit.id;
    if (Player.isKey(key)) { Player.stop(); return; }
    Player.playQueue([{ id: 'hit-' + hit.id, url: hit.clipURL, time: hit.start, durationSeconds: hit.durationSeconds }], key,
      hit.channel || (hit.tgid ? 'TGID ' + hit.tgid : hit.frequency) || 'Call');
  }

  /** "RR" tag for hits named from RadioReference (talkgroup not in favorites). */
  function rrTag(hit) {
    return hit && hit.nameFromRR
      ? h('span', { class: 'rr-tag', title: 'Not in your favorites: name from RadioReference' }, 'RR')
      : null;
  }

  function hitClipButton(hit) {
    if (!hit.clipURL) return null;
    const playing = Player.isKey('hit:' + hit.id);
    return h('button', {
      type: 'button', class: 'clip-btn hit-clip' + (playing ? ' playing' : ''), 'data-key': 'hit:' + hit.id,
      title: playing ? 'Stop' : 'Play recording', 'aria-label': playing ? 'Stop recording' : 'Play recording',
      onclick: ev => { ev.stopPropagation(); toggleHitClip(hit); },
    }, icon(playing ? 'stop' : 'play'));
  }

  function refreshHitClipButtons(root) {
    for (const b of root.querySelectorAll('.hit-clip')) {
      const playing = Player.isKey(b.dataset.key);
      if (b.classList.contains('playing') === playing) continue;
      b.classList.toggle('playing', playing);
      clear(b).appendChild(icon(playing ? 'stop' : 'play'));
      b.title = playing ? 'Stop' : 'Play recording';
      b.setAttribute('aria-label', playing ? 'Stop recording' : 'Play recording');
    }
  }

  /** dBFS → 0…1 on the meter's −60…0 dB scale. */
  function meterFraction(db) { return Math.min(1, Math.max(0, (Number(db) + 60) / 60)); }

  /** The Live page's audio card: Listen, volume, level meter, Record calls, recording indicator. */
  function AudioCard() {
    const listenBtn = h('button', {
      type: 'button', class: 'btn primary listen-btn',
      onclick: () => {
        if (!LiveAudio.want) LiveAudio.start();
        else if (LiveAudio.state === 'suspended') LiveAudio.resume();
        else LiveAudio.stop();
      },
    });
    const stateEl = h('span', { class: 'audio-state', role: 'status' });
    const recCall = h('span', { class: 'rec-call', hidden: true, title: 'A call is being recorded' },
      h('span', { class: 'rec-dot', 'aria-hidden': 'true' }), 'Recording call');
    const deviceEl = h('span', { class: 'audio-device' });
    const mask = h('div', { class: 'meter-mask' });
    const peakEl = h('div', { class: 'meter-peak' });
    const meterEl = h('div', { class: 'meter', role: 'meter', 'aria-label': 'Audio level', 'aria-valuemin': '-60', 'aria-valuemax': '0' },
      mask, peakEl);
    const meterVal = h('span', { class: 'meter-val mono' });
    const vol = h('input', { type: 'range', min: 0, max: 100, step: 1, value: Math.round(LiveAudio.volume * 100), 'aria-label': 'Listening volume' });
    const volOut = h('output', { class: 'level-val' }, String(Math.round(LiveAudio.volume * 100)));
    vol.addEventListener('input', () => { LiveAudio.setVolume(Number(vol.value) / 100); setText(volOut, vol.value); });
    const recToggle = h('input', { type: 'checkbox', class: 'switch', 'aria-label': 'Record calls' });
    recToggle.addEventListener('change', async () => {
      const want = recToggle.checked;
      recToggle.disabled = true;
      const r = await attempt(post('/api/audio/record', { enabled: want }), 'Recording');
      recToggle.disabled = false;
      if (r && r.permission !== undefined) applyAudio(r);
      else if (r === undefined) recToggle.checked = !want;
      else attempt(loadAudio());
    });
    const notice = h('div', { class: 'audio-notice', hidden: true });
    const card = h('section', { class: 'card audio-card', 'aria-label': 'Scanner audio', hidden: true },
      h('div', { class: 'card-title' }, h('span', null, 'Scanner Audio'), recCall),
      notice,
      h('div', { class: 'audio-row' }, listenBtn, stateEl),
      h('div', { class: 'meter-row' }, meterEl, meterVal),
      h('label', { class: 'level-row' }, h('span', { class: 'level-label' }, 'Listen'), vol, volOut),
      h('div', { class: 'audio-foot' }, h('label', { class: 'toggle' }, recToggle, 'Record calls'), deviceEl));

    let raf = 0;
    let shown = { rms: null, peak: null };

    function serverNotice(a) {
      if (!a) return null;
      if (a.available === false) return ['No audio input. Connect the scanner’s headphone output to the Mac (e.g. a USB audio interface) and choose it in ScannerDeck ▸ Settings ▸ Audio.', 'warn'];
      if (a.permission === 'denied' || a.permission === 'restricted') {
        return ['ScannerDeck isn’t allowed to use the audio input. On the Mac, allow ScannerDeck in System Settings ▸ Privacy & Security ▸ Microphone.', 'error'];
      }
      if (a.permission === 'undetermined') return ['Open ScannerDeck on the Mac and allow audio input to listen here.', 'warn'];
      if (!a.running) return ['Audio capture isn’t running in ScannerDeck' + (a.error ? ': ' + a.error : '.'), 'warn'];
      return null;
    }

    function render() {
      const a = S.audio;
      show(card, !(a && a.unsupported));
      if (a && a.unsupported) return;
      const want = LiveAudio.want;
      const paused = want && LiveAudio.state === 'suspended';
      clear(listenBtn);
      appendKids(listenBtn, [icon(want && !paused ? 'stop' : 'speaker'), paused ? 'Resume' : want ? 'Stop' : 'Listen']);
      listenBtn.classList.toggle('primary', !want || paused);
      listenBtn.classList.toggle('active', want && !paused);
      listenBtn.setAttribute('aria-pressed', want ? 'true' : 'false');
      const n = serverNotice(a);
      listenBtn.disabled = !want && !!(a && (a.available === false || !a.running));
      show(notice, !!n);
      if (n) { setText(notice, n[0]); notice.className = 'audio-notice ' + n[1]; }

      let text = '';
      let cls = '';
      switch (LiveAudio.state) {
        case 'connecting': text = 'Connecting…'; break;
        case 'buffering': text = 'Buffering…'; break;
        case 'playing':
          // Older iOS (no navigator.audioSession) mutes Web Audio when the ring switch is on silent.
          text = IS_IOS && !navigator.audioSession ? 'Live · No sound? Turn off Silent mode.' : 'Live';
          cls = 'ok';
          break;
        case 'waiting': {
          const left = Math.max(0, Math.ceil((LiveAudio.retryAt - Date.now()) / 1000));
          text = LiveAudio.message + (left > 0 ? ' Retrying in ' + left + ' s…' : ' Retrying…');
          cls = 'warn';
          break;
        }
        case 'suspended': text = LiveAudio.message; cls = 'warn'; break;
        case 'error': text = LiveAudio.message; cls = 'error'; break;
        default:
          text = a && a.running ? (a.listeners ? plural(a.listeners, 'listener') + ' on the web' : 'Tap Listen to hear the scanner here.') : '';
      }
      setText(stateEl, text);
      stateEl.className = 'audio-state ' + cls;
      recToggle.checked = !!(a && a.recording);
      recToggle.disabled = !a || a.available === false;
      show(recCall, !!(a && a.recording && a.recordingCall));
      setText(deviceEl, a && a.device ? a.device : '');
      deviceEl.title = a && a.device ? 'Audio input: ' + a.device : '';
      card.classList.toggle('listening', want);
      renderMeter();
      if (want && !raf) loop();
    }

    function currentLevel() {
      // While listening, meter what we hear (smooth, no extra traffic); else the server's level.
      if (LiveAudio.want && LiveAudio.level.at && performance.now() - LiveAudio.level.at < 1500) return LiveAudio.level;
      const a = S.audio;
      if (a && a.running && a.level) return a.level;
      return null;
    }

    function renderMeter() {
      const lv = currentLevel();
      const rms = lv ? meterFraction(lv.rms) : 0;
      const peak = lv ? meterFraction(lv.peak) : 0;
      if (shown.rms !== rms) { mask.style.width = ((1 - rms) * 100).toFixed(1) + '%'; shown.rms = rms; }
      if (shown.peak !== peak) { peakEl.style.left = (peak * 100).toFixed(1) + '%'; shown.peak = peak; }
      peakEl.hidden = !lv || peak <= 0;
      meterEl.setAttribute('aria-valuenow', lv ? String(Math.round(lv.rms)) : '-60');
      setText(meterVal, lv && lv.rms > -60 ? Math.round(lv.rms) + ' dB' : '—');
      meterEl.classList.toggle('idle', !lv);
    }

    function loop() {
      raf = requestAnimationFrame(() => {
        raf = 0;
        renderMeter();
        if (LiveAudio.want && !card.hidden) loop();
      });
    }

    const ticker = setInterval(() => { if (LiveAudio.state === 'waiting') render(); }, 1000);
    render();

    return {
      el: card,
      update(kind) {
        if (kind === 'audio' || kind === 'live_audio') render();
      },
      unmount() { clearInterval(ticker); if (raf) cancelAnimationFrame(raf); raf = 0; },
    };
  }

  /** Top-bar chip while listening, so it can be stopped from any page. */
  globalListeners.push(kind => {
    if (kind !== 'live_audio') return;
    const chip = document.getElementById('audio-chip');
    if (!chip) return;
    chip.hidden = !LiveAudio.want;
    chip.classList.toggle('warn', LiveAudio.state === 'waiting' || LiveAudio.state === 'suspended' || LiveAudio.state === 'error');
    chip.title = !LiveAudio.want ? '' : LiveAudio.state === 'suspended'
      ? 'Listening is paused. Click to stop.' : 'Listening to the scanner. Click to stop.';
  });

  // ---------------------------------------------------------------------------
  // Shared UI pieces
  // ---------------------------------------------------------------------------

  function signalBars(level) {
    const svg = s('svg', { viewBox: '0 0 29 18', class: 'signal', role: 'img', 'aria-label': 'Signal ' + level + ' of 5' });
    for (let i = 1; i <= 5; i++) {
      const height = 3 + i * 3;
      svg.appendChild(s('rect', { x: (i - 1) * 6, y: 18 - height, width: 4, height, rx: 1, class: i <= level ? 'on' : 'off' }));
    }
    return svg;
  }

  function badge(text, color, title) {
    return h('span', { class: 'badge ' + color, title: title || null }, text);
  }

  /** 24 tiny bars, one per hour (ActivityView.HourSparkline). */
  function hourSparkline(counts, title) {
    const peak = Math.max(1, ...counts.map(n => Number(n) || 0));
    const svg = s('svg', { viewBox: '0 0 96 16', class: 'spark', role: 'img', 'aria-label': title || 'Calls by hour of day' });
    if (title) svg.appendChild(s('title', null, title));
    for (let i = 0; i < 24; i++) {
      const n = Number(counts[i]) || 0;
      const height = Math.max(1, (14 * n) / peak);
      svg.appendChild(s('rect', { x: i * 4, y: 16 - height, width: 3, height: height.toFixed(2), class: n > 0 ? 'on' : 'off' }));
    }
    return svg;
  }

  /** Bars for calls per hour of a Discovery run (DiscoveryImportView.HourBars). */
  function hourBars(points) {
    const counts = points.map(p => Number(p.count) || 0);
    const peak = Math.max(1, ...counts);
    const n = Math.max(1, counts.length);
    const w = n * 12;
    const svg = s('svg', { viewBox: '0 0 ' + w + ' 30', class: 'hourbars', preserveAspectRatio: 'none', role: 'img', 'aria-label': 'Calls per hour' });
    counts.forEach((c, i) => {
      const height = Math.max(2, (30 * c) / peak);
      const r = s('rect', { x: i * 12, y: 30 - height, width: 10, height: height.toFixed(2) });
      const p = points[i];
      r.appendChild(s('title', null, fmtShortTime(p.hour) + ': ' + plural(c, 'call')));
      svg.appendChild(r);
    });
    return svg;
  }

  function emptyState(title, text, ...actions) {
    return h('div', { class: 'empty' },
      h('div', { class: 'empty-title' }, title),
      text ? h('p', null, text) : null,
      actions.length ? h('div', { class: 'empty-actions' }, actions) : null);
  }

  function spinner() { return h('span', { class: 'spinner', 'aria-hidden': 'true' }); }

  function button(label, onclick, cls, extra) {
    return h('button', Object.assign({ type: 'button', class: 'btn' + (cls ? ' ' + cls : ''), onclick }, extra || {}), label);
  }

  /** Adds data-label to cells so narrow screens can show "Label value" stacked rows. */
  function td(label, content, cls) {
    return h('td', { 'data-label': label, class: cls || null }, content);
  }

  async function switchUSB(mode) {
    if (mode === 'massStorage' &&
        !window.confirm('Reboot the scanner into SD Card mode? Live control stops until it returns to serial mode.')) return;
    try {
      const st = await post('/api/scanner/usb-mode', { mode });
      if (st && st.connection) applyStatus(st);
    } catch (e) {
      if (e.status === 401) return;
      if (e.code === 'favorites_unsaved') {
        toast('Favorites have unsaved edits on the Mac. Save or discard them in ScannerDeck first.', 'error');
      } else {
        toast(e.message, 'error');
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Live view
  // ---------------------------------------------------------------------------

  const KEY_LONG_MS = 600;

  function LiveView(root) {
    let chosenPort = null;
    let longMode = false;
    const levelEditing = { volume: 0, squelch: 0 };

    // Connection bar
    const portSel = h('select', { class: 'port-select', 'aria-label': 'Serial port', onchange: () => { chosenPort = portSel.value || null; } });
    const refreshBtn = h('button', {
      type: 'button', class: 'btn icon-only', title: 'Rescan serial ports', 'aria-label': 'Rescan serial ports',
      onclick: async () => { const st = await attempt(post('/api/scanner/ports/refresh')); if (st) applyStatus(st); },
    }, icon('refresh'));
    const connectBtn = button('Connect', onConnect, 'primary connect-btn');
    const usbBox = h('div', { class: 'usb-box' });
    const liveTag = h('span', { class: 'live-tag' });
    const bar = h('div', { class: 'conn-bar' },
      h('div', { class: 'conn-port' }, portSel, refreshBtn), connectBtn, usbBox, h('div', { class: 'spacer' }), liveTag);

    // Error banner
    const errorText = h('span', { class: 'banner-text' });
    const errorBanner = h('div', { class: 'banner error', hidden: true }, errorText,
      button('Dismiss', async () => { await attempt(post('/api/errors/dismiss')); }, 'small'));

    // ID Search went back to ID Scan on its own
    const idsText = h('span', { class: 'banner-text' });
    const idsOnBtn = button('Turn Back On', async () => {
      idsOnBtn.disabled = true;
      try { await attempt(post('/api/scanner/id-search', { enabled: true, lost: true })); } finally { idsOnBtn.disabled = false; }
    }, 'small');
    const idsBanner = h('div', { class: 'banner warn', hidden: true }, idsText, idsOnBtn,
      button('Keep Off', async () => { await attempt(post('/api/scanner/id-search', { keepOff: true })); }, 'small'));

    const promptBanner = h('div', { class: 'banner info', hidden: true },
      h('span', { class: 'banner-text' }, 'The scanner is asking which USB mode to use.'),
      button('SD Card Mode', () => switchUSB('massStorage'), 'small'),
      button('Serial Mode', () => switchUSB('serial'), 'small'));

    // Display
    const modeEl = h('div', { class: 'disp-mode' });
    const flagsEl = h('div', { class: 'disp-flags' });
    const signalEl = h('div', { class: 'disp-signal' });
    const listEl = h('div', { class: 'disp-list' });
    const systemEl = h('div', { class: 'disp-system' });
    const deptEl = h('div', { class: 'disp-dept' });
    const chanEl = h('div', { class: 'disp-channel' });
    const fieldsEl = h('div', { class: 'disp-fields' });
    const textEl = h('pre', { class: 'disp-text' });
    const display = h('section', { class: 'card display', 'aria-label': 'Scanner display' },
      h('div', { class: 'disp-head' }, modeEl, h('div', { class: 'spacer' }), flagsEl, signalEl),
      listEl, systemEl, deptEl, chanEl, fieldsEl, textEl);

    // Menu (shown in place of the display while the scanner is in its menu)
    const menuTitleEl = h('div', { class: 'menu-title' });
    const menuListEl = h('div', { class: 'menu-list', role: 'listbox', 'aria-label': 'Menu items' });
    const menuNoteEl = h('div', { class: 'menu-note' });
    let menuSig = '';
    let menuMoving = false;
    // Number entry (Set Hour, Set Year…): value, hint, digit pad, Accept / Cancel.
    const inputValueEl = h('div', { class: 'menu-input-value' });
    const inputHintEl = h('div', { class: 'menu-input-hint' });
    const inputPadEl = h('div', { class: 'menu-input-pad' });
    let inputKeysSig = '';
    const menuInputEl = h('div', { class: 'menu-input', hidden: true },
      h('div', { class: 'menu-input-row' }, inputValueEl, inputHintEl),
      inputPadEl,
      h('div', { class: 'menu-controls' },
        button('Accept', () => sendKey('enter', false), 'small primary', { title: 'Accept this value and go to the next field (E/Yes)' }),
        h('div', { class: 'spacer' }),
        button('Cancel', () => sendKey('menu', false), 'small', { title: 'Go back without saving this field (Menu key)' })),
      h('div', { class: 'hint' }, 'Type the digits; the value updates as the scanner takes them. Accept moves on (e.g. hour to minute); the scanner saves after the last field.'));
    const menuListControls = h('div', { class: 'menu-list-controls' },
      h('div', { class: 'menu-controls' },
        button('Up', () => sendKey('knobLeft', false), 'small', { title: 'Move up (knob left)' }),
        button('Down', () => sendKey('knobRight', false), 'small', { title: 'Move down (knob right)' }),
        button('Select', () => sendKey('enter', false), 'small primary', { title: 'Choose the highlighted item (E/Yes)' }),
        h('div', { class: 'spacer' }),
        button('Back', () => sendKey('menu', false), 'small', { title: 'Up one menu level without saving; leaves the menu from the top level' })),
      h('div', { class: 'hint' }, 'Tap an item to move to it, then Select. Selecting can change settings or start a mode, just like on the scanner.'));
    const menuCard = h('section', { class: 'card menu-card', hidden: true, 'aria-label': 'Scanner menu' },
      h('div', { class: 'disp-head' }, h('div', { class: 'disp-mode' }, 'MENU')),
      menuTitleEl, menuListEl, menuNoteEl, menuInputEl, menuListControls);

    /** Moves the selection with knob turns; doesn't press Select (that stays explicit). */
    async function moveMenuTo(menu, item) {
      if (menuMoving) return;
      const from = menu.items.findIndex(i => i.selected);
      const to = menu.items.indexOf(item);
      if (from < 0 || to < 0 || from === to) return;
      menuMoving = true;
      try {
        for (let n = Math.abs(to - from); n > 0; n--) await sendKey(to > from ? 'knobRight' : 'knobLeft', false);
      } finally { menuMoving = false; }
    }

    function renderMenu(info) {
      const menu = info && info.inMenu ? info.menu : null;
      show(menuCard, !!(info && info.inMenu));
      show(display, !(info && info.inMenu));
      if (!menu) return;
      setText(menuTitleEl, menu.title);
      const isInput = menu.input != null;
      show(menuInputEl, isInput);
      show(menuListControls, !isInput);
      show(menuListEl, !isInput);
      if (isInput) {
        setText(menuNoteEl, '');
        setText(inputValueEl, menu.value != null && menu.value !== '' ? menu.value : '–');
        setText(inputHintEl, menu.input.hint != null ? menu.input.hint : '');
        if (inputKeysSig !== menu.input.keys) {
          inputKeysSig = menu.input.keys;
          clear(inputPadEl);
          for (const ch of menu.input.keys.split('')) {
            const name = ch === '.' ? 'decimal' : ch;
            inputPadEl.appendChild(button(ch, () => sendKey(name, false), 'key digit', { title: 'Type ' + ch }));
          }
        }
        menuSig = '';
        return;
      }
      const sig = JSON.stringify([menu.loaded, menu.menuType, menu.value, menu.items]);
      if (sig === menuSig) return;
      menuSig = sig;
      const keepScroll = menuListEl.scrollTop;
      clear(menuListEl);
      if (!menu.loaded) {
        setText(menuNoteEl, 'Reading the menu from the scanner…');
      } else if (!menu.items.length) {
        setText(menuNoteEl, (menu.value != null ? menu.value + ' – ' : '') +
          'This screen isn\'t a list. Use the knob and keys on the Front Panel, or Back to leave it.');
      } else {
        setText(menuNoteEl, '');
        let selectedEl = null;
        for (const item of menu.items) {
          const row = h('button', { type: 'button', class: 'menu-item' + (item.selected ? ' selected' : ''),
            role: 'option', 'aria-selected': item.selected ? 'true' : 'false' },
            h('span', { class: 'menu-item-name' }, item.name),
            item.value != null ? h('span', { class: 'menu-item-value' + (/^on$/i.test(item.value) ? ' on' : /^off$/i.test(item.value) ? ' off' : '') }, item.value) : null);
          row.addEventListener('click', () => moveMenuTo(menu, item));
          if (item.selected) selectedEl = row;
          menuListEl.appendChild(row);
        }
        // Scroll only the list (scrollIntoView would also scroll the page, which made the
        // whole screen jump on phones each time the selection moved).
        menuListEl.scrollTop = keepScroll;
        if (selectedEl) {
          const top = selectedEl.offsetTop - menuListEl.offsetTop;
          const bottom = top + selectedEl.offsetHeight;
          if (top < menuListEl.scrollTop) menuListEl.scrollTop = top;
          else if (bottom > menuListEl.scrollTop + menuListEl.clientHeight) menuListEl.scrollTop = bottom - menuListEl.clientHeight;
        }
      }
    }

    // Levels
    function levelRow(name, label) {
      const input = h('input', { type: 'range', min: 0, max: 15, step: 1, value: 0, 'aria-label': label });
      const out = h('output', { class: 'level-val' }, '0');
      input.addEventListener('input', () => { levelEditing[name] = Date.now(); setText(out, input.value); });
      input.addEventListener('change', async () => {
        levelEditing[name] = Date.now();
        await attempt(post('/api/scanner/' + name, { value: Number(input.value) }), label);
      });
      return { input, out, row: h('label', { class: 'level-row' }, h('span', { class: 'level-label' }, label), input, out) };
    }
    const vol = levelRow('volume', 'Volume');
    const sql = levelRow('squelch', 'Squelch');
    const levels = h('section', { class: 'card levels' }, vol.row, sql.row);
    const audioCard = AudioCard();

    // Keypad
    const keys = [];
    function key(label, name, cls, title) {
      const b = h('button', { type: 'button', class: 'key' + (cls ? ' ' + cls : ''), title: title || label, 'aria-label': title || label });
      appendKids(b, [label]);
      let timer = null;
      let longFired = false;
      const cancel = () => { if (timer) { clearTimeout(timer); timer = null; } b.classList.remove('pressing'); };
      b.addEventListener('pointerdown', e => {
        if (e.button !== 0 || b.disabled) return;
        longFired = false;
        cancel();
        b.classList.add('pressing');
        timer = setTimeout(() => {
          timer = null;
          longFired = true;
          b.classList.remove('pressing');
          b.classList.add('long-fired');
          setTimeout(() => { b.classList.remove('long-fired'); longFired = false; }, 1000);
          if (navigator.vibrate) { try { navigator.vibrate(15); } catch (err) { /* ignore */ } }
          sendKey(name, true);
        }, KEY_LONG_MS);
      });
      b.addEventListener('pointerup', cancel);
      b.addEventListener('pointercancel', cancel);
      b.addEventListener('pointerleave', cancel);
      b.addEventListener('contextmenu', e => e.preventDefault());
      b.addEventListener('click', e => {
        if (longFired) { longFired = false; e.preventDefault(); return; }
        const long = e.altKey || longMode;
        if (longMode) setLongMode(false);
        sendKey(name, long);
      });
      keys.push(b);
      return b;
    }
    const longBtn = h('button', {
      type: 'button', class: 'btn small long-toggle', 'aria-pressed': 'false',
      title: 'Send the next key as a long press', onclick: () => setLongMode(!longMode),
    }, 'Long Press');
    function setLongMode(on) {
      longMode = on;
      longBtn.setAttribute('aria-pressed', on ? 'true' : 'false');
      longBtn.classList.toggle('active', on);
    }
    const keypad = h('section', { class: 'card keypad', 'aria-label': 'Front panel' },
      h('div', { class: 'card-title' }, 'Front Panel'),
      h('div', { class: 'key-row three' },
        key('System', 'system', 'func', 'System (press = hold on system)'),
        key('Dept', 'department', 'func', 'Department (press = hold on department)'),
        key('Channel', 'channel', 'func', 'Channel (press = hold on channel)')),
      h('div', { class: 'key-row four' },
        key('Menu', 'menu', 'func'), key('Func', 'function', 'func'),
        key('Avoid', 'avoid', 'func'), key('Replay', 'replay', 'func')),
      h('div', { class: 'key-row knob' },
        key(icon('rotL'), 'knobLeft', 'knob', 'Rotate knob left'),
        key(icon('push'), 'knobPush', 'knob', 'Push knob'),
        key(icon('rotR'), 'knobRight', 'knob', 'Rotate knob right')),
      h('div', { class: 'key-grid' },
        ['1', '2', '3', '4', '5', '6', '7', '8', '9'].map(d => key(d, d, 'digit')),
        key('.No', 'decimal', 'digit small-label', '. / No'),
        key('0', '0', 'digit'),
        key('E/Yes', 'enter', 'digit small-label', 'Enter / Yes')),
      h('div', { class: 'keypad-foot' },
        h('span', { class: 'hint' }, 'Hold a key for a long press'), longBtn));

    // Recent hits
    const recentBody = h('div', { class: 'recent-list' });
    const recent = h('section', { class: 'card recent' }, h('div', { class: 'card-title' }, 'Recent Activity',
      h('a', { href: '#/hits', class: 'card-link' }, 'Hit Log', icon('chevron'))), recentBody);

    // About / sign out
    const about = h('div', { class: 'about' });

    root.appendChild(h('div', { class: 'live' },
      bar, errorBanner, idsBanner, promptBanner,
      h('div', { class: 'live-grid' },
        h('div', { class: 'live-main' }, display, menuCard, levels, audioCard.el),
        keypad),
      recent, about));

    async function onConnect() {
      if (connState() === 'disconnected') {
        const port = portSel.value || null;
        const st = await attempt(post('/api/scanner/connect', port ? { port } : {}), 'Connect');
        if (st) applyStatus(st);
      } else {
        const st = await attempt(post('/api/scanner/disconnect'), 'Disconnect');
        if (st) applyStatus(st);
      }
    }

    async function sendKey(name, long) {
      if (!isConnected()) { toast('Connect the scanner first.', 'error'); return; }
      await attempt(post('/api/scanner/key', { key: name, long: !!long }), 'Key');
    }

    function renderStatus() {
      const st = S.status;
      const c = st ? st.connection : null;
      const state = c ? c.state : 'disconnected';
      const connected = state === 'connected';

      // Ports
      const ports = c ? c.ports : [];
      const want = chosenPort && ports.indexOf(chosenPort) >= 0 ? chosenPort : (c && c.port != null ? c.port : (ports[0] || ''));
      const sig = ports.join('\n');
      if (portSel.dataset.sig !== sig) {
        portSel.dataset.sig = sig;
        clear(portSel);
        if (!ports.length) portSel.appendChild(h('option', { value: '' }, 'No USB scanner found'));
        for (const p of ports) portSel.appendChild(h('option', { value: p }, p.replace(/^\/dev\//, '')));
      }
      if (portSel.value !== want && (want === '' || ports.indexOf(want) >= 0)) portSel.value = want;
      portSel.disabled = state !== 'disconnected' || !ports.length;
      refreshBtn.disabled = state !== 'disconnected';

      setText(connectBtn, state === 'disconnected' ? 'Connect' : state === 'connecting' ? 'Cancel' : 'Disconnect');
      connectBtn.classList.toggle('primary', state === 'disconnected');
      connectBtn.disabled = !c || c.usbSwitch !== 'none' || (state === 'disconnected' && !ports.length);

      // USB mode
      clear(usbBox);
      if (c && c.usbSwitch !== 'none') {
        usbBox.appendChild(h('span', { class: 'usb-wait' }, spinner(),
          c.usbSwitch === 'toMassStorage' ? 'Waiting for SD card…' : 'Waiting for serial port…'));
      } else if (c) {
        const sd = button('SD Card Mode', () => switchUSB('massStorage'), 'small', {
          title: 'Reboot into SD Card mode (mounts the card for Discovery import and favorites)', disabled: !c.canSwitchToMassStorage,
        });
        const ser = button('Serial Mode', () => switchUSB('serial'), 'small', {
          title: 'Reboot into Serial mode for Live control', disabled: !c.canSwitchToSerial,
        });
        usbBox.appendChild(h('span', { class: 'usb-label' }, 'USB'));
        usbBox.appendChild(sd);
        usbBox.appendChild(ser);
        if (c.massStorageUntil != null) usbBox.appendChild(h('span', { class: 'usb-until', 'data-until': c.massStorageUntil }));
      }
      tick();

      // Error
      show(errorBanner, !!(st && st.lastError != null && st.lastError !== ''));
      setText(errorText, st && st.lastError != null ? st.lastError : '');

      // ID Search warning
      show(idsBanner, !!(st && st.idSearchLost));
      setText(idsText, st && st.idSearchLost
        ? 'ID Search turned off on ' + st.idSearchLost + ': only talkgroups in your favorites are being heard.' : '');

      // Display
      const info = st ? st.scanner : null;
      show(promptBanner, !!(info && info.usbModePrompt));
      setText(modeEl, info ? info.mode : connected ? 'Waiting for status…' : state === 'connecting' ? 'Connecting…' : 'Disconnected');
      clear(flagsEl);
      clear(signalEl);
      if (info) {
        if (info.hold) flagsEl.appendChild(badge('HOLD', 'orange'));
        if (info.flags && info.flags.att) flagsEl.appendChild(badge('ATT', 'blue'));
        if (info.flags && info.flags.rec) flagsEl.appendChild(badge('REC', 'red'));
        if (info.flags && info.flags.p25 != null) flagsEl.appendChild(badge(info.flags.p25, 'purple'));
        if (info.flags && info.flags.mute) flagsEl.appendChild(badge('MUTE', 'gray'));
        signalEl.appendChild(signalBars(Math.max(0, Math.min(5, info.signal | 0))));
      }
      setText(listEl, info && info.favoritesList != null ? info.favoritesList : '');
      show(listEl, !!(info && info.favoritesList != null));
      setText(systemEl, info && info.system != null ? info.system : ' ');
      setText(deptEl, info && info.department != null ? info.department : ' ');
      setText(chanEl, info && info.channel != null ? info.channel + (info.nameFromRR ? ' · RR' : '')
        : info && info.tgid != null ? 'TGID ' + String(info.tgid).replace(/^[^:]*:/, '').trim() : ' ');
      chanEl.classList.toggle('active', !!(info && info.signal > 0));
      display.classList.toggle('offline', !connected);
      clear(fieldsEl);
      if (info) {
        const f = [['FREQ', info.frequency], ['TGID', info.tgid], ['UID', info.unitID], ['SITE', info.site], ['RSSI', info.rssi]];
        for (const [label, v] of f) {
          if (v == null) continue;
          fieldsEl.appendChild(h('div', { class: 'field' }, h('div', { class: 'field-label' }, label), h('div', { class: 'field-value' }, v)));
        }
      }
      const lines = info && info.displayText ? info.displayText : [];
      setText(textEl, lines.join('\n'));
      show(textEl, lines.length > 0);
      renderMenu(info);

      // Levels
      const ranges = st ? st.ranges : null;
      for (const [name, lv] of [['volume', vol], ['squelch', sql]]) {
        if (ranges && ranges[name]) { lv.input.min = ranges[name].min; lv.input.max = ranges[name].max; }
        lv.input.disabled = !connected;
        const v = info ? info[name] : null;
        if (v != null && Date.now() - levelEditing[name] > 1500 && document.activeElement !== lv.input) {
          lv.input.value = v;
          setText(lv.out, String(v));
        }
      }

      // Keys
      for (const k of keys) k.disabled = !connected;
      longBtn.disabled = !connected;
      keypad.classList.toggle('disabled', !connected);
    }

    function renderHits() {
      clear(recentBody);
      const list = S.hits.slice(0, 12);
      if (!list.length) {
        recentBody.appendChild(h('div', { class: 'muted pad' }, 'Transmissions will appear here while connected.'));
        return;
      }
      for (const hit of list) {
        recentBody.appendChild(h('div', { class: 'recent-row' },
          h('span', { class: 'r-time mono' }, fmtTime(hit.start)),
          h('span', { class: 'r-chan' }, hitClipButton(hit), hit.channel || '—', rrTag(hit)),
          h('span', { class: 'r-dept muted' }, hit.department),
          h('span', { class: 'r-id mono' }, hit.tgid ? hit.tgid : hit.frequency),
          h('span', { class: 'r-dur mono muted' }, Math.round(hit.durationSeconds || 0) + 's')));
      }
    }
    const renderHitsSoon = coalesce(renderHits);

    function renderAbout() {
      clear(about);
      const sess = S.session;
      if (!sess) return;
      about.appendChild(h('span', null, 'ScannerDeck ' + sess.appVersion));
      if (sess.scope === 'lan') {
        about.appendChild(h('span', null, ' · '));
        about.appendChild(h('button', { type: 'button', class: 'linklike', onclick: () => Auth.logout() }, 'Sign Out'));
      }
    }

    function tick() {
      const c = S.status ? S.status.connection : null;
      if (c && c.state === 'connected' && c.lastUpdate != null) {
        const age = Math.max(0, (serverNow() - parseDate(c.lastUpdate).getTime()) / 1000);
        const live = age < 3;
        liveTag.className = 'live-tag ' + (live ? 'ok' : 'stale');
        setText(liveTag, live ? 'Live' : 'Stale ' + Math.floor(age) + 's');
      } else if (c && c.state === 'connected') {
        liveTag.className = 'live-tag';
        setText(liveTag, c.model ? c.model + (c.firmware ? ' ' + c.firmware : '') : '');
      } else {
        liveTag.className = 'live-tag';
        setText(liveTag, '');
      }
      liveTag.title = c && c.model ? c.model + (c.firmware ? ' · firmware ' + c.firmware : '') : '';
      const until = usbBox.querySelector('.usb-until');
      if (until) {
        const left = (parseDate(until.dataset.until).getTime() - serverNow()) / 1000;
        setText(until, left > 0 ? 'Returns to serial in ' + fmtMinSec(left) : '');
      }
    }
    const ticker = setInterval(tick, 1000);

    renderStatus();
    renderHits();
    renderAbout();
    if (!S.audio) attempt(loadAudio());

    return {
      update(kind) {
        if (kind === 'status') renderStatus();
        else if (kind === 'hit' || kind === 'hits_cleared' || kind === 'hits_loaded') renderHitsSoon();
        else if (kind === 'session') renderAbout();
        else if (kind === 'player') refreshHitClipButtons(recentBody);
        audioCard.update(kind);
      },
      refresh() { if (!S.audio || !S.audio.unsupported) attempt(loadAudio()); },
      unmount() { clearInterval(ticker); audioCard.unmount(); },
    };
  }

  // ---------------------------------------------------------------------------
  // Hits view
  // ---------------------------------------------------------------------------

  /** Lowercase, accents dropped, each run of punctuation/space → one space ("10-4." → "10 4"). */
  function searchNormalize(s) {
    return String(s).normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLocaleLowerCase()
      .replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
  }

  /** Same rules as TextSearch.matches on the Mac: fields and transcript, ignoring case and punctuation. */
  function hitMatches(hit, q) {
    const raw = (q || '').trim();
    if (!raw) return true;
    const fields = [hit.system, hit.department, hit.channel, hit.tgid, hit.frequency, hit.unitID, hit.transcript];
    const needle = searchNormalize(raw);
    if (!needle) {
      const lower = raw.toLocaleLowerCase();
      return fields.some(v => v && String(v).toLocaleLowerCase().indexOf(lower) >= 0);
    }
    return fields.some(v => v && searchNormalize(v).indexOf(needle) >= 0);
  }

  /** The hit's transcript under its channel name, when it has one. */
  function hitTranscript(hit) {
    return hit && hit.transcript ? h('div', { class: 'hit-transcript', title: hit.transcript }, hit.transcript) : null;
  }

  function HitsView(root, params) {
    let q = params.get('q') || '';
    let filtered = null; // server results when q is set
    let matched = 0;

    const search = h('input', { type: 'search', class: 'search', placeholder: 'Filter hits & transcripts', value: q, 'aria-label': 'Filter hits and transcripts', enterkeyhint: 'search' });
    const csv = h('a', { class: 'btn', href: '/api/hits.csv', download: 'scanner-hits.csv' }, icon('download'), 'CSV');
    const clearBtn = button('Clear', async () => {
      if (!window.confirm('Clear the hit log? This also clears it in ScannerDeck on the Mac.')) return;
      await attempt(post('/api/hits/clear'), 'Clear');
    }, 'danger');
    const countEl = h('div', { class: 'subtitle' });
    const tbody = h('tbody');
    const table = h('table', { class: 'grid hits-table' },
      h('thead', null, h('tr', null,
        ['Time', 'Dur', 'System', 'Department', 'Channel', 'Freq', 'TGID', 'Unit ID', 'Site'].map(t => h('th', null, t)))),
      tbody);
    const emptyEl = h('div', { hidden: true });

    root.appendChild(h('div', { class: 'page' },
      h('div', { class: 'page-head' },
        h('div', null, h('h1', null, 'Hit Log'), countEl),
        h('div', { class: 'toolbar' }, search, csv, clearBtn)),
      h('div', { class: 'table-wrap' }, table), emptyEl));

    function rows() { return q ? (filtered || []) : S.hits; }

    function render() {
      const list = rows();
      clear(tbody);
      const frag = document.createDocumentFragment();
      for (const hit of list) {
        frag.appendChild(h('tr', null,
          td('Time', fmtTime(hit.start), 'c-time mono'),
          td('Dur', (Number(hit.durationSeconds) || 0).toFixed(1) + 's', 'c-dur mono'),
          td('System', hit.system, 'c-sys'),
          td('Department', hit.department, 'c-dept'),
          td('Channel', [hitClipButton(hit), hit.channel, rrTag(hit), hitTranscript(hit)], 'c-chan'),
          td('Freq', hit.frequency, 'c-freq mono'),
          td('TGID', hit.tgid, 'c-tgid mono'),
          td('Unit ID', hit.unitID, 'c-uid mono'),
          td('Site', hit.site, 'c-site')));
      }
      tbody.appendChild(frag);
      const total = S.hitsTotal;
      setText(countEl, q ? matched + ' of ' + plural(total, 'transmission') + ' match'
        + (list.length < matched ? ' (showing newest ' + list.length + ')' : '')
        : plural(total, 'transmission') + (list.length < total ? ' (showing newest ' + list.length + ')' : ''));
      clear(emptyEl);
      if (!list.length) {
        emptyEl.appendChild(q ? emptyState('No matching hits', 'Nothing in the hit log matches “' + q + '”.')
          : emptyState('No transmissions yet', 'Hits are logged while ScannerDeck is connected to the scanner.'));
      }
      show(emptyEl, !list.length);
      table.hidden = !list.length;
      csv.href = '/api/hits.csv' + (q ? '?' + qs({ q }) : '');
      clearBtn.disabled = total === 0;
    }
    const renderSoon = coalesce(render);

    async function fetchFiltered() {
      if (!q) { filtered = null; render(); return; }
      const want = q;
      const data = await attempt(api('/api/hits?' + qs({ limit: HIT_LIMIT, q })));
      if (!data || want !== q) return;
      filtered = data.hits.slice();
      matched = data.matched;
      S.hitsTotal = data.total;
      render();
    }

    const onSearch = debounce(() => {
      q = search.value.trim();
      history.replaceState(null, '', '#/hits' + (q ? '?' + qs({ q }) : ''));
      fetchFiltered();
    }, 300);
    search.addEventListener('input', onSearch);

    if (!S.hitsLoaded) attempt(loadHits());
    if (q) fetchFiltered(); else render();

    return {
      update(kind, d) {
        if (kind === 'hit') {
          if (q && filtered && hitMatches(d.hit, q)) {
            if (upsertHit(filtered, d.hit, HIT_LIMIT)) matched += 1;
          }
          renderSoon();
        } else if (kind === 'hits_cleared') {
          if (filtered) { filtered = []; matched = 0; }
          renderSoon();
        } else if (kind === 'hits_loaded') {
          renderSoon();
        } else if (kind === 'player') {
          refreshHitClipButtons(tbody);
        }
      },
      refresh() { if (q) fetchFiltered(); else attempt(loadHits()); },
    };
  }

  // ---------------------------------------------------------------------------
  // Activity view
  // ---------------------------------------------------------------------------

  const ENC_FILTERS = [
    ['showAll', 'Show encrypted'],
    ['hideFull', 'Hide fully encrypted'],
    ['hideAll', 'Hide all encrypted'],
  ];
  const PATTERN_RANK = { regular: 0, learning: 1, visiting: 2 };

  function ActivityView(root, params) {
    const prefs = Object.assign({ hideVisiting: false, enc: 'showAll', notInFav: false, sort: 'calls', dir: -1 },
      store.get('activity.prefs', {}));
    let system = params.get('system');
    let site = params.get('site');
    if (system == null) {
      const last = store.get('activity.last', null);
      if (last) { system = last.system; site = last.site; }
    }
    let data = null;       // talkgroups response
    let loadError = null;
    let loading = false;

    const pendingBanner = h('div', { class: 'banner info', hidden: true });
    const busyBanner = h('div', { class: 'banner busy', hidden: true });
    const sysSel = h('select', { 'aria-label': 'System', class: 'grow' });
    const siteSel = h('select', { 'aria-label': 'Site', class: 'grow' });
    const recToggle = h('input', { type: 'checkbox', class: 'switch', 'aria-label': 'Record calls' });
    const rrEl = h('div', { class: 'rr-line' });
    const subtitle = h('div', { class: 'subtitle' });

    const hideVisiting = h('input', { type: 'checkbox', checked: prefs.hideVisiting });
    const notInFav = h('input', { type: 'checkbox', checked: prefs.notInFav });
    const encSel = h('select', { 'aria-label': 'Encrypted talkgroups' },
      ENC_FILTERS.map(([v, l]) => h('option', { value: v, selected: prefs.enc === v }, l)));

    const thead = h('thead');
    const tbody = h('tbody');
    const table = h('table', { class: 'grid tg-table' }, thead, tbody);
    const bodyEl = h('div', { class: 'activity-body' });
    const countEl = h('span', { class: 'muted small' });

    root.appendChild(h('div', { class: 'page' },
      pendingBanner,
      h('div', { class: 'page-head' },
        h('div', null, h('h1', null, 'Site Activity'), subtitle),
        h('label', { class: 'toggle', title: 'Save every trunked call heard while connected' }, recToggle, h('span', null, 'Record'))),
      busyBanner,
      h('div', { class: 'pickers' },
        h('label', { class: 'picker' }, h('span', { class: 'picker-label' }, 'System'), sysSel),
        h('label', { class: 'picker' }, h('span', { class: 'picker-label' }, 'Site'), siteSel)),
      rrEl,
      h('div', { class: 'filters' },
        h('label', { class: 'check' }, hideVisiting, h('span', null, 'Hide visiting')),
        h('label', { class: 'check' }, notInFav, h('span', null, 'Not in favorites only')),
        encSel, h('div', { class: 'spacer' }), countEl),
      bodyEl));

    recToggle.addEventListener('change', async () => {
      const want = recToggle.checked;
      const r = await attempt(post('/api/activity/recording', { enabled: want }), 'Record');
      if (r === undefined) recToggle.checked = !want;
      else if (S.activity) S.activity.recording = want;
    });
    sysSel.addEventListener('change', () => {
      system = sysSel.value;
      const sys = currentSystem();
      site = sys && sys.sites.length ? sys.sites[0].name : null;
      select();
    });
    siteSel.addEventListener('change', () => { site = siteSel.value; select(); });
    const savePrefs = () => {
      prefs.hideVisiting = hideVisiting.checked;
      prefs.notInFav = notInFav.checked;
      prefs.enc = encSel.value;
      store.set('activity.prefs', prefs);
      renderTable();
    };
    hideVisiting.addEventListener('change', savePrefs);
    notInFav.addEventListener('change', savePrefs);
    encSel.addEventListener('change', savePrefs);

    function currentSystem() {
      const a = S.activity;
      return a ? a.systems.find(x => x.name === system) || null : null;
    }

    function pickDefaults() {
      const a = S.activity;
      if (!a || !a.systems.length) { system = null; site = null; return; }
      if (!a.systems.some(x => x.name === system)) { system = a.systems[0].name; site = null; }
      const sys = currentSystem();
      if (site == null || !sys.sites.some(x => x.name === site)) site = sys.sites.length ? sys.sites[0].name : null;
    }

    function select() {
      pickDefaults();
      if (system != null && site != null) {
        history.replaceState(null, '', '#/activity?' + qs({ system, site }));
        store.set('activity.last', { system, site });
      }
      renderHeader();
      data = null;
      loadError = null;
      loadTalkgroups();
    }

    function renderHeader() {
      const a = S.activity;
      recToggle.checked = !!(a && a.recording);
      recToggle.disabled = !a;

      // Busy
      clear(busyBanner);
      if (a && a.busy != null) {
        busyBanner.appendChild(spinner());
        busyBanner.appendChild(h('span', { class: 'banner-text' }, h('strong', null, a.busy), ' ',
          h('span', { class: 'muted' }, 'Talkgroup names, categories and encryption appear when it finishes.')));
      }
      show(busyBanner, !!(a && a.busy != null));

      // Pickers
      const sysSig = a ? a.systems.map(x => x.name).join('\n') : '';
      if (sysSel.dataset.sig !== sysSig) {
        sysSel.dataset.sig = sysSig;
        clear(sysSel);
        if (!a || !a.systems.length) sysSel.appendChild(h('option', { value: '' }, a ? 'Nothing logged yet' : 'Loading…'));
        if (a) for (const x of a.systems) sysSel.appendChild(h('option', { value: x.name }, x.name));
      }
      if (system != null) sysSel.value = system;
      sysSel.disabled = !a || !a.systems.length;
      const sys = currentSystem();
      const siteSig = sys ? sys.name + '\n' + sys.sites.map(x => x.name + ':' + x.calls).join('\n') : '';
      if (siteSel.dataset.sig !== siteSig) {
        siteSel.dataset.sig = siteSig;
        clear(siteSel);
        if (sys) {
          for (const x of sys.sites) {
            siteSel.appendChild(h('option', { value: x.name }, (x.name === '' ? '(unknown site)' : x.name) + ' — ' + plural(x.calls, 'call')));
          }
        }
      }
      if (site != null) siteSel.value = site;
      siteSel.disabled = !sys;

      // RadioReference line
      clear(rrEl);
      if (sys) {
        if (sys.rr != null) {
          rrEl.appendChild(h('span', { class: 'rr-ok', title: 'Names and encryption from RadioReference system ' + sys.rr.systemId },
            icon('check', 'green'), 'RadioReference: ', sys.rr.name));
        } else if (sys.rrProblem != null) {
          rrEl.appendChild(h('span', { class: 'rr-problem' }, '⚠ ', sys.rrProblem));
        } else {
          rrEl.appendChild(h('span', { class: 'muted' }, 'Not matched to RadioReference. Match it in ScannerDeck on the Mac to see names and categories.'));
        }
      }
      show(rrEl, !!sys);

      // Subtitle
      const siteInfo = sys ? sys.sites.find(x => x.name === site) : null;
      setText(subtitle, siteInfo ? plural(siteInfo.calls, 'call') + (siteInfo.loggedSince != null ? ' since ' + fmtDateTime(siteInfo.loggedSince) : '') : '');

      renderPending();
    }

    function renderPending() {
      const d = S.discovery;
      const n = d ? d.runs.length : 0;
      clear(pendingBanner);
      if (n > 0) {
        pendingBanner.appendChild(icon('sd'));
        pendingBanner.appendChild(h('span', { class: 'banner-text' }, plural(n, 'new Discovery run') + ' on the SD card'));
        pendingBanner.appendChild(h('a', { class: 'btn small', href: '#/discovery' }, 'Review & Import'));
      }
      show(pendingBanner, n > 0);
    }

    async function loadTalkgroups() {
      if (system == null || site == null) { renderTable(); return; }
      const want = system + '\n' + site;
      loading = true;
      if (!data) renderTable();
      try {
        const r = await api('/api/activity/talkgroups?' + qs({ system, site }));
        if (want !== system + '\n' + site) return;
        data = r;
        loadError = null;
      } catch (e) {
        if (want !== system + '\n' + site) return;
        if (e.status === 401) return;
        if (e.status === 404) { data = { system, site, favoritesLoaded: false, talkgroups: [] }; loadError = null; }
        else loadError = e.message;
      } finally {
        loading = false;
      }
      renderTable();
    }
    const reloadSoon = debounce(loadTalkgroups, 400);

    function filteredRows() {
      if (!data) return [];
      const favLoaded = !!data.favoritesLoaded;
      notInFav.disabled = !favLoaded;
      let rows = data.talkgroups.filter(r =>
        (!prefs.hideVisiting || r.pattern !== 'visiting')
        && (!prefs.notInFav || !favLoaded || r.inFavorites === false)
        && (prefs.enc === 'showAll' || (prefs.enc === 'hideFull' ? r.encryption !== 'full' : r.encryption === 'none')));
      const dir = prefs.dir;
      const key = prefs.sort;
      const val = r => {
        switch (key) {
          case 'tgid': return Number(r.tgid) || 0;
          case 'name': return r.name.toLocaleLowerCase();
          case 'category': return r.category.toLocaleLowerCase();
          case 'pattern': return PATTERN_RANK[r.pattern] == null ? 3 : PATTERN_RANK[r.pattern];
          case 'airtime': return r.airtimeSeconds;
          case 'lastHeard': return r.lastHeard;
          case 'clips': return r.clipCount;
          default: return r.calls;
        }
      };
      rows = rows.slice().sort((a, b) => {
        const x = val(a); const y = val(b);
        if (x < y) return -dir;
        if (x > y) return dir;
        return (b.calls - a.calls) || (Number(a.tgid) - Number(b.tgid));
      });
      return rows;
    }

    const COLUMNS = [
      ['tgid', 'TGID', 1], ['name', 'Name', 1], ['category', 'Category', 1], ['pattern', 'Pattern', -1],
      ['calls', 'Calls', -1], ['airtime', 'Airtime', -1], [null, 'Time of day'], ['clips', 'Clips', -1],
      ['lastHeard', 'Last heard', -1], [null, 'Favorites'],
    ];

    function renderHead() {
      clear(thead);
      const tr = h('tr');
      for (const [k, label, defDir] of COLUMNS) {
        if (!k) { tr.appendChild(h('th', null, label)); continue; }
        const active = prefs.sort === k;
        const th = h('th', { class: 'sortable' + (active ? ' sorted' : ''), 'aria-sort': active ? (prefs.dir > 0 ? 'ascending' : 'descending') : null },
          h('button', {
            type: 'button', class: 'th-btn', onclick: () => {
              if (prefs.sort === k) prefs.dir = -prefs.dir; else { prefs.sort = k; prefs.dir = defDir; }
              store.set('activity.prefs', prefs);
              renderTable();
            },
          }, label, active ? (prefs.dir > 0 ? ' ▲' : ' ▼') : ''));
        tr.appendChild(th);
      }
      thead.appendChild(tr);
    }

    function encIcon(r) {
      if (r.encryption === 'full') {
        return h('span', { class: 'enc full', title: 'Fully encrypted: activity only, no audio' + (r.encryptionSource === 'scanner' ? ' (reported by scanner)' : '') },
          icon('lock'));
      }
      if (r.encryption === 'partial') {
        return h('span', { class: 'enc partial', title: 'Partly encrypted' + (r.encryptionSource === 'scanner' ? ' (reported by scanner)' : '') },
          icon('lockOpen'));
      }
      return null;
    }

    function patternBadge(r) {
      const colors = { regular: 'green', visiting: 'purple', learning: 'gray' };
      return badge(String(r.pattern).toUpperCase(), colors[r.pattern] || 'gray', r.patternExplanation);
    }

    function clipCell(r) {
      if (!r.clipCount) return h('span', { class: 'faint' }, '—');
      const key = tgKey(data.system, data.site, r.tgid);
      const playing = Player.isKey(key);
      const btn = h('button', {
        type: 'button', class: 'clip-btn' + (playing ? ' playing' : ''), 'data-key': key,
        title: playing ? 'Stop' : 'Play ' + plural(r.clipCount, 'recorded clip'),
        'aria-label': playing ? 'Stop clips' : 'Play ' + plural(r.clipCount, 'clip'),
        onclick: () => toggleTalkgroupClips(data.system, data.site, r.tgid, r.name),
      }, icon(playing ? 'stop' : 'play'));
      const list = h('a', {
        class: 'clip-list', href: '#/clips?' + qs({ system: data.system, site: data.site, tgid: r.tgid }),
        title: 'List all clips',
      }, String(r.clipCount), icon('chevron'));
      return h('span', { class: 'clip-cell' }, btn, list);
    }

    function favCell(r) {
      if (r.inFavorites == null) return h('span', { class: 'faint', title: 'Load the SD card to compare with favorites' }, '—');
      if (r.inFavorites) return h('span', { class: 'fav-yes', title: 'Already in favorites' }, icon('check'));
      return h('span', { class: 'fav-new' }, 'New');
    }

    function renderTable() {
      clear(bodyEl);
      if (!S.activity) { bodyEl.appendChild(h('div', { class: 'loading' }, spinner(), 'Loading…')); return; }
      if (!S.activity.systems.length) {
        bodyEl.appendChild(emptyState('Find out what’s really active on your site',
          'RadioReference lists talkgroups for a whole system, not for each site. Run Discovery on the scanner overnight, then import what it heard from the SD card.',
          h('a', { class: 'btn primary', href: '#/discovery' }, 'Import from SD Card')));
        setText(countEl, '');
        return;
      }
      if (loadError) {
        bodyEl.appendChild(emptyState('Couldn’t load talkgroups', loadError, button('Try Again', loadTalkgroups)));
        return;
      }
      if (!data) { bodyEl.appendChild(h('div', { class: 'loading' }, spinner(), 'Loading talkgroups…')); return; }
      const rows = filteredRows();
      setText(countEl, rows.length === data.talkgroups.length ? plural(rows.length, 'talkgroup')
        : rows.length + ' of ' + plural(data.talkgroups.length, 'talkgroup'));
      if (!rows.length) {
        bodyEl.appendChild(emptyState(data.talkgroups.length ? 'No talkgroups match the filters' : 'No calls logged for this site', null));
        return;
      }
      renderHead();
      clear(tbody);
      const frag = document.createDocumentFragment();
      for (const r of rows) {
        const named = r.nameSource !== 'none';
        frag.appendChild(h('tr', { class: 'enc-' + r.encryption },
          td('TGID', r.tgid, 'c-tgid mono'),
          td('Name', h('span', { class: 'tg-name' + (named ? ' named' : '') }, h('span', { class: 'tg-name-text' }, r.name), encIcon(r)), 'c-name'),
          td('Category', r.category || '', 'c-cat'),
          td('Pattern', patternBadge(r), 'c-pattern'),
          td('Calls', String(r.calls), 'c-calls num'),
          td('Airtime', fmtAirtime(r.airtimeSeconds), 'c-air num'),
          td('Time of day', hourSparkline(r.hourCounts || [], r.busiestHours != null ? 'Busiest ' + r.busiestHours : 'Calls by hour'), 'c-spark'),
          td('Clips', clipCell(r), 'c-clips'),
          td('Last heard', h('span', { title: fmtDateTime(r.lastHeard) }, fmtRelative(r.lastHeard)), 'c-last muted'),
          td('Favorites', favCell(r), 'c-fav'),
          td('', plural(r.calls, 'call') + ' · ' + fmtAirtime(r.airtimeSeconds) + ' · ' + fmtRelative(r.lastHeard),
            'c-stats tg-meta')));
      }
      tbody.appendChild(frag);
      bodyEl.appendChild(h('div', { class: 'table-wrap' }, table));
      if (loading) bodyEl.appendChild(h('div', { class: 'muted small pad' }, 'Updating…'));
    }

    function refreshPlayButtons() {
      for (const b of tbody.querySelectorAll('.clip-btn')) {
        const playing = Player.isKey(b.dataset.key);
        if (b.classList.contains('playing') === playing) continue;
        b.classList.toggle('playing', playing);
        clear(b).appendChild(icon(playing ? 'stop' : 'play'));
        b.title = playing ? 'Stop' : 'Play clips';
      }
    }

    async function init() {
      renderHeader();
      renderTable();
      if (!S.activity) await attempt(loadActivity());
      if (!S.discovery) attempt(loadDiscovery());
      if (!S.activity) {
        clear(bodyEl).appendChild(emptyState('Couldn’t load Site Activity', null, button('Try Again', init)));
        return;
      }
      select();
    }
    init();

    return {
      update(kind) {
        if (kind === 'activity') { const before = system + '\n' + site; pickDefaults(); renderHeader(); if (before !== system + '\n' + site) select(); else reloadSoon(); }
        else if (kind === 'discovery') renderPending();
        else if (kind === 'player') refreshPlayButtons();
        else if (kind === 'favorites') reloadSoon();
      },
      refresh() { attempt(loadActivity()); },
    };
  }

  // ---------------------------------------------------------------------------
  // Clips view (one talkgroup)
  // ---------------------------------------------------------------------------

  function ClipsView(root, params) {
    const system = params.get('system') || '';
    const site = params.get('site') || '';
    const tgid = params.get('tgid') || '';
    const key = tgKey(system, site, tgid);
    let data = null;

    const titleEl = h('h1', null, 'TGID ' + tgid);
    const subEl = h('div', { class: 'subtitle' }, 'TGID ' + tgid + ' · ' + (site === '' ? system : site));
    const countEl = h('span', { class: 'muted' });
    const playAll = button('Play All', () => {
      if (Player.isKey(key)) { Player.stop(); return; }
      if (data) Player.playQueue(data.clips, key, data.name);
    }, 'primary');
    const body = h('div');
    const back = h('a', { class: 'back', href: '#/activity?' + qs({ system, site }) }, icon('back'), 'Site Activity');

    root.appendChild(h('div', { class: 'page' },
      back,
      h('div', { class: 'page-head' },
        h('div', null, titleEl, subEl),
        h('div', { class: 'toolbar' }, countEl, playAll)),
      body));

    function rowKey(c) { return 'clip:' + c.id; }

    function render() {
      clear(body);
      if (!data) { body.appendChild(h('div', { class: 'loading' }, spinner(), 'Loading clips…')); return; }
      setText(titleEl, data.name);
      document.title = data.name + ' – ScannerDeck';
      setText(countEl, plural(data.clips.length, 'clip'));
      playAll.disabled = !data.clips.length;
      if (!data.clips.length) { body.appendChild(emptyState('No clips for this talkgroup', 'Clips are copied to the Mac when a Discovery run is imported.')); return; }
      const tbody = h('tbody');
      data.clips.forEach((c, i) => {
        tbody.appendChild(h('tr', { 'data-id': c.id },
          td('', h('button', {
            type: 'button', class: 'clip-btn', 'aria-label': 'Play clip ' + (i + 1),
            onclick: () => {
              const cur = Player.current();
              if (cur && cur.id === c.id && Player.key) { Player.stop(); return; }
              Player.playQueue([c], rowKey(c), data.name);
            },
          }, icon('play')), 'c-play'),
          td('Date', c.time != null ? fmtDate(c.time) : '—', 'c-date'),
          td('Time', c.time != null ? fmtTime(c.time) : '—', 'c-time mono'),
          td('Length', fmtSeconds(c.durationSeconds), 'c-len mono'),
          td('Run', c.run, 'c-run muted')));
      });
      body.appendChild(h('div', { class: 'table-wrap' }, h('table', { class: 'grid clips-table' },
        h('thead', null, h('tr', null, ['', 'Date', 'Time', 'Length', 'Run'].map(t => h('th', null, t)))), tbody)));
      markPlaying();
    }

    function markPlaying() {
      const cur = Player.key ? Player.current() : null;
      const all = Player.isKey(key);
      setText(playAll, all ? 'Stop' : 'Play All');
      playAll.classList.toggle('primary', !all);
      for (const tr of body.querySelectorAll('tr[data-id]')) {
        const on = !!(cur && cur.id === tr.dataset.id);
        tr.classList.toggle('now-playing', on);
        const b = tr.querySelector('.clip-btn');
        if (b && b.classList.contains('playing') !== on) {
          b.classList.toggle('playing', on);
          clear(b).appendChild(icon(on ? 'stop' : 'play'));
        }
      }
    }

    async function load() {
      const d = await attempt(fetchClips(system, site, tgid), 'Clips');
      if (d) { data = d; render(); }
      else if (!data) { clear(body); body.appendChild(emptyState('Couldn’t load clips', null, button('Try Again', load))); }
    }

    render();
    load();

    return {
      update(kind) {
        if (kind === 'player') markPlaying();
        else if (kind === 'discovery' && data) { /* clip index may have changed after an import */ load(); }
      },
      refresh() { load(); },
    };
  }

  // ---------------------------------------------------------------------------
  // Discovery view
  // ---------------------------------------------------------------------------

  function DiscoveryView(root) {
    let importing = false;
    let result = null;

    const busyEl = h('div', { class: 'banner busy', hidden: true });
    const errorEl = h('div', { class: 'banner error', hidden: true });
    const resultEl = h('div', { hidden: true });
    const body = h('div', { class: 'runs' });
    const rescanBtn = button('Rescan Card', rescan, null, { title: 'Look for new Discovery runs on the mounted SD card' });
    const importAll = button('Import All', () => doImport(S.discovery ? S.discovery.runs.map(r => r.key) : []), 'primary');
    const note = h('p', { class: 'muted small' });

    root.appendChild(h('div', { class: 'page' },
      h('div', { class: 'page-head' },
        h('div', null, h('h1', null, 'Discovery Runs'), h('div', { class: 'subtitle' }, 'From the scanner’s SD card')),
        h('div', { class: 'toolbar' }, rescanBtn, importAll)),
      busyEl, errorEl, resultEl, body, note));

    async function rescan() {
      rescanBtn.disabled = true;
      const st = await attempt(post('/api/discovery/rescan'), 'Rescan');
      rescanBtn.disabled = false;
      if (st) applyDiscovery(st);
    }

    async function doImport(keys) {
      if (!keys.length || importing) return;
      importing = true;
      result = null;
      render();
      try {
        const r = await post('/api/discovery/import', { keys });
        result = r;
        if (r && r.state) applyDiscovery(r.state);
      } catch (e) {
        if (e.status !== 401) result = { error: e.code === 'busy' ? 'ScannerDeck is busy with another task. Try again when it finishes.' : e.message };
      } finally {
        importing = false;
        render();
      }
    }

    function runCard(run, busy) {
      const tgs = run.talkgroups;
      let range = run.runName;
      if (run.start != null && run.end != null) {
        const hours = (parseDate(run.end) - parseDate(run.start)) / 3600000;
        range = fmtDateTime(run.start) + ' – ' + fmtShortTime(run.end) + '  (' + hours.toFixed(1) + ' h, ' + run.runName + ')';
      }
      const stat = (value, label, title) => h('div', { class: 'stat', title: title || null },
        h('div', { class: 'stat-value' }, String(value)), h('div', { class: 'stat-label' }, label));
      return h('article', { class: 'card run' },
        h('div', { class: 'run-head' },
          h('div', null,
            h('div', { class: 'run-title' }, run.site === '' ? run.system : run.site),
            h('div', { class: 'muted small' }, run.system + (run.systemType ? ' · ' + run.systemType : ''))),
          button('Import', () => doImport([run.key]), 'primary', { disabled: busy })),
        h('div', { class: 'run-range' }, range),
        h('div', { class: 'stats' },
          stat(run.calls, 'calls'),
          stat(tgs, 'talkgroups'),
          stat(run.clearTalkgroups, 'clear', run.partlyEncryptedTalkgroups > 0 ? run.partlyEncryptedTalkgroups + ' sometimes encrypted' : null),
          stat(run.encryptedTalkgroups, 'encrypted'),
          stat(run.clips, 'clips')),
        run.callsPerHour && run.callsPerHour.length ? hourBars(run.callsPerHour) : null);
    }

    function render() {
      const d = S.discovery;
      const busy = importing || !!(d && d.busy != null);

      clear(busyEl);
      if (busy) {
        busyEl.appendChild(spinner());
        busyEl.appendChild(h('span', { class: 'banner-text' }, d && d.busy != null ? d.busy : 'Importing…'));
      }
      show(busyEl, busy);

      setText(errorEl, d && d.lastError != null ? d.lastError : '');
      show(errorEl, !!(d && d.lastError != null && d.lastError !== ''));

      clear(resultEl);
      if (result) {
        if (result.error) {
          resultEl.className = 'banner error';
          resultEl.appendChild(h('span', { class: 'banner-text' }, result.error));
        } else {
          const ok = result.imported.length;
          const parts = [];
          if (ok) parts.push('Imported ' + plural(ok, 'run') + '.');
          if (result.notFound.length) parts.push(plural(result.notFound.length, 'run') + ' no longer on the card.');
          if (!ok && !result.notFound.length && !result.errors.length) parts.push('Nothing was imported.');
          resultEl.className = 'banner ' + (result.errors.length ? 'error' : 'success');
          resultEl.appendChild(h('div', { class: 'banner-text' },
            h('div', null, parts.join(' ')),
            result.errors.map(e => h('div', { class: 'small' }, e))));
          if (result.lastImported != null) {
            resultEl.appendChild(h('a', {
              class: 'btn small', href: '#/activity?' + qs({ system: result.lastImported.system, site: result.lastImported.site }),
            }, 'Show in Activity'));
          }
        }
        resultEl.appendChild(button('×', () => { result = null; render(); }, 'small icon-only', { 'aria-label': 'Dismiss' }));
      }
      show(resultEl, !!result);

      clear(body);
      if (!d) {
        body.appendChild(h('div', { class: 'loading' }, spinner(), 'Loading…'));
      } else if (!d.runs.length) {
        const c = S.status ? S.status.connection : null;
        if (!d.cardMounted) {
          body.appendChild(emptyState('No SD card mounted',
            'Reboot the scanner into SD Card mode so ScannerDeck can read the Discovery runs it logged.',
            c && c.usbSwitch === 'toMassStorage' ? h('span', { class: 'muted' }, spinner(), 'Waiting for SD card…')
              : button('Reboot into SD Card Mode', () => switchUSB('massStorage'), 'primary', { disabled: !(c && c.canSwitchToMassStorage) })));
        } else {
          body.appendChild(emptyState('No new Discovery runs',
            'Runs that were already imported aren’t shown again. On the scanner: Menu → Discovery → Trunk Discovery, then come back and rescan.'));
        }
      } else {
        body.appendChild(h('p', { class: 'muted small intro' },
          'Importing adds a run to Site Activity and copies its audio clips to the Mac, so you can play them after ejecting the card. Nothing on the card is changed.'));
        for (const run of d.runs) body.appendChild(runCard(run, busy));
      }

      importAll.hidden = !(d && d.runs.length > 1);
      importAll.disabled = busy;
      rescanBtn.disabled = busy || !(d && d.cardMounted);
      setText(note, d && d.conventionalRunCount > 0
        ? plural(d.conventionalRunCount, 'Conventional Discovery run') + ' on the card aren’t supported yet.' : '');
    }

    render();
    attempt(loadDiscovery());

    return {
      update(kind) { if (kind === 'discovery' || kind === 'status') render(); },
      refresh() { attempt(loadDiscovery()); },
    };
  }

  // ---------------------------------------------------------------------------
  // Console view
  // ---------------------------------------------------------------------------

  function ConsoleView(root) {
    const out = h('div', { class: 'console-out', role: 'log', 'aria-live': 'off' });
    const input = h('input', {
      type: 'text', class: 'mono grow', placeholder: 'Remote command, e.g. MDL, VER, GSI, VOL,10',
      autocapitalize: 'characters', autocorrect: 'off', spellcheck: 'false', enterkeyhint: 'send', maxlength: 256,
      'aria-label': 'Command',
    });
    const sendBtn = h('button', { type: 'submit', class: 'btn primary' }, 'Send');
    const form = h('form', { class: 'console-form' }, input, sendBtn);
    const showPackets = h('input', { type: 'checkbox' });
    const history_ = [];
    let histIdx = -1;

    root.appendChild(h('div', { class: 'page console-page' },
      h('div', { class: 'page-head' },
        h('h1', null, 'Console'),
        h('div', { class: 'toolbar' },
          h('label', { class: 'check' }, showPackets, h('span', null, 'Status packets')),
          button('Clear', async () => { await attempt(post('/api/console/clear'), 'Clear'); }, null))),
      out, form));

    const ARROWS = { sent: '→', received: '←', info: '•' };

    function lineEl(l) {
      return h('div', { class: 'cl ' + l.direction },
        h('span', { class: 'cl-time' }, fmtTime(l.time)),
        h('span', { class: 'cl-dir' }, ARROWS[l.direction] || '•'),
        h('span', { class: 'cl-text' }, l.text));
    }

    function atBottom() { return out.scrollHeight - out.scrollTop - out.clientHeight < 40; }
    function toBottom() { out.scrollTop = out.scrollHeight; }

    function renderAll() {
      clear(out);
      const frag = document.createDocumentFragment();
      for (const l of S.console) frag.appendChild(lineEl(l));
      if (!S.console.length) frag.appendChild(h('div', { class: 'cl-empty' }, 'No console output yet.'));
      out.appendChild(frag);
      toBottom();
    }

    function append(lines) {
      const stick = atBottom();
      const empty = out.querySelector('.cl-empty');
      if (empty) empty.remove();
      const frag = document.createDocumentFragment();
      for (const l of lines) frag.appendChild(lineEl(l));
      out.appendChild(frag);
      while (out.childElementCount > CONSOLE_MAX) out.firstElementChild.remove();
      if (stick) toBottom();
    }

    function renderState() {
      const connected = isConnected();
      sendBtn.disabled = !connected;
      input.placeholder = connected ? 'Remote command, e.g. MDL, VER, GSI, VOL,10' : 'Connect the scanner to send commands';
      showPackets.checked = S.showStatusPackets;
    }

    form.addEventListener('submit', async ev => {
      ev.preventDefault();
      const command = input.value.trim();
      if (!command) return;
      if (/[\u0000-\u001f\u007f]/.test(command)) { toast('Commands can’t contain control characters.', 'error'); return; }
      sendBtn.disabled = true;
      try {
        await post('/api/console/send', { command });
        history_.push(command);
        histIdx = -1;
        input.value = '';
      } catch (e) {
        if (e.status !== 401) toast(e.code === 'not_connected' ? 'The scanner isn’t connected.' : e.message, 'error');
      } finally {
        renderState();
        input.focus();
      }
    });
    input.addEventListener('keydown', ev => {
      if (!history_.length) return;
      if (ev.key === 'ArrowUp') {
        histIdx = histIdx < 0 ? history_.length - 1 : Math.max(0, histIdx - 1);
        input.value = history_[histIdx];
        ev.preventDefault();
      } else if (ev.key === 'ArrowDown' && histIdx >= 0) {
        histIdx += 1;
        if (histIdx >= history_.length) { histIdx = -1; input.value = ''; } else input.value = history_[histIdx];
        ev.preventDefault();
      }
    });
    showPackets.addEventListener('change', async () => {
      const want = showPackets.checked;
      const r = await attempt(post('/api/console/options', { showStatusPackets: want }));
      if (r === undefined) showPackets.checked = !want;
      else S.showStatusPackets = want;
    });

    renderAll();
    renderState();
    attempt(loadConsole());

    return {
      update(kind, d) {
        if (kind === 'console') append(d);
        else if (kind === 'console_cleared' || kind === 'console_reset') renderAll();
        else if (kind === 'console_options' || kind === 'status') renderState();
      },
      refresh() { attempt(loadConsole()); },
    };
  }

  // ---------------------------------------------------------------------------
  // Favorites view (read-only)
  // ---------------------------------------------------------------------------

  function FavoritesView(root) {
    let fav = null;
    const detailCache = new Map(); // listId/systemId -> FavSystemDetail
    const openSystems = new Set();
    const body = h('div', { class: 'fav-body' });
    const subtitle = h('div', { class: 'subtitle' });
    const dirtyEl = h('div', { class: 'banner warn', hidden: true },
      h('span', { class: 'banner-text' }, 'Favorites have unsaved edits in ScannerDeck on the Mac. What you see here includes them.'));

    root.appendChild(h('div', { class: 'page' },
      h('div', { class: 'page-head' }, h('div', null, h('h1', null, 'Favorites'), subtitle),
        h('div', { class: 'toolbar' }, button('Reload', () => load(true)))),
      dirtyEl, body));

    async function load(force) {
      const r = await attempt(api('/api/favorites'), 'Favorites');
      if (!r) { if (!fav) { clear(body); body.appendChild(emptyState('Couldn’t load favorites', null, button('Try Again', () => load(true)))); } return; }
      if (force) detailCache.clear();
      // IDs are session UUIDs; drop stale cache entries.
      const valid = new Set();
      for (const l of r.lists) for (const sy of l.systems) valid.add(l.id + '/' + sy.id);
      for (const k of Array.from(detailCache.keys())) if (!valid.has(k)) detailCache.delete(k);
      for (const k of Array.from(openSystems)) if (!valid.has(k)) openSystems.delete(k);
      fav = r;
      render();
    }

    function chTable(dept, isTrunk) {
      const head = isTrunk ? ['Name', 'TGID', 'Audio', 'Service', ''] : ['Name', 'Frequency', 'Mode', 'Tone', 'Service', ''];
      const tbody = h('tbody');
      for (const c of dept.channels) {
        const avoid = c.avoided ? badge('AVOID', 'red') : null;
        const cells = c.kind === 'talkgroup' || isTrunk
          ? [td('Name', c.name, 'c-name'), td('TGID', c.tgid == null ? '' : c.tgid, 'mono'),
            td('Audio', c.audioType == null ? '' : c.audioType), td('Service', c.serviceTypeName, 'muted'), td('', avoid, 'c-avoid')]
          : [td('Name', c.name, 'c-name'), td('Frequency', c.frequencyMHz == null ? '' : fmtMHz(c.frequencyMHz), 'mono'),
            td('Mode', c.modulation == null ? '' : c.modulation), td('Tone', c.tone == null ? '' : c.tone, 'mono'),
            td('Service', c.serviceTypeName, 'muted'), td('', avoid, 'c-avoid')];
        tbody.appendChild(h('tr', { class: c.avoided ? 'avoided' : null }, cells));
      }
      return h('div', { class: 'table-wrap' }, h('table', { class: 'grid fav-table' },
        h('thead', null, h('tr', null, head.map(t => h('th', null, t)))), tbody));
    }

    function renderDetail(container, det) {
      clear(container);
      const isTrunk = det.kind === 'trunk';
      if (det.sites && det.sites.length) {
        const sites = h('details', { class: 'fav-node' }, h('summary', null, h('span', { class: 'node-title' }, 'Sites'),
          h('span', { class: 'muted small' }, ' ' + det.sites.length)));
        for (const st of det.sites) {
          const freqs = st.frequencies.map(f => fmtMHz(f.frequencyMHz) + (f.lcn ? ' (LCN ' + f.lcn + ')' : '')).join(', ');
          sites.appendChild(h('div', { class: 'fav-site' + (st.avoided ? ' avoided' : '') },
            h('div', { class: 'fav-site-name' }, st.name, st.avoided ? badge('AVOID', 'red') : null),
            h('div', { class: 'muted small' },
              [st.latitude && st.longitude ? st.latitude + ', ' + st.longitude : '', st.rangeMiles ? st.rangeMiles + ' mi' : '']
                .filter(Boolean).join(' · ')),
            freqs ? h('div', { class: 'mono small fav-freqs' }, freqs) : null));
        }
        container.appendChild(sites);
      }
      for (const dept of det.departments) {
        const d = h('details', { class: 'fav-node' + (dept.avoided ? ' avoided' : '') },
          h('summary', null, h('span', { class: 'node-title' }, dept.name), dept.avoided ? badge('AVOID', 'red') : null,
            h('span', { class: 'muted small' }, ' ' + plural(dept.channels.length, isTrunk ? 'talkgroup' : 'channel'))));
        let filled = false;
        d.addEventListener('toggle', () => {
          if (d.open && !filled) { filled = true; d.appendChild(dept.channels.length ? chTable(dept, isTrunk) : h('div', { class: 'muted small pad' }, 'Empty')); }
        });
        container.appendChild(d);
      }
      if (!det.departments.length && !(det.sites && det.sites.length)) container.appendChild(h('div', { class: 'muted small pad' }, 'Empty'));
    }

    async function loadDetail(list, sys, container) {
      const k = list.id + '/' + sys.id;
      if (detailCache.has(k)) { renderDetail(container, detailCache.get(k)); return; }
      clear(container).appendChild(h('div', { class: 'loading' }, spinner(), 'Loading…'));
      try {
        const det = await api('/api/favorites/lists/' + encodeURIComponent(list.id) + '/systems/' + encodeURIComponent(sys.id));
        detailCache.set(k, det);
        renderDetail(container, det);
      } catch (e) {
        if (e.status === 401) return;
        if (e.status === 404) { toast('Favorites changed on the Mac; reloading.'); load(true); return; }
        clear(container).appendChild(h('div', { class: 'muted small pad' }, e.message));
      }
    }

    function render() {
      clear(body);
      if (!fav) { body.appendChild(h('div', { class: 'loading' }, spinner(), 'Loading…')); return; }
      show(dirtyEl, !!fav.isDirty);
      setText(subtitle, fav.directory != null ? fav.directory : '');
      if (!fav.loaded) {
        const c = S.status ? S.status.connection : null;
        body.appendChild(emptyState('No SD card loaded',
          'ScannerDeck reads favorites from the scanner’s SD card. Reboot the scanner into SD Card mode, or insert its microSD card in a reader on the Mac.',
          c && c.canSwitchToMassStorage ? button('Reboot into SD Card Mode', () => switchUSB('massStorage'), 'primary') : null));
        return;
      }
      if (!fav.lists.length) { body.appendChild(emptyState('No favorites lists', null)); return; }
      for (const list of fav.lists) {
        const ld = h('details', { class: 'fav-list', open: true },
          h('summary', null, h('span', { class: 'node-title' }, list.name),
            h('span', { class: 'muted small' }, ' ' + list.filename + ' · ' + plural(list.systems.length, 'system'))));
        for (const sys of list.systems) {
          const k = list.id + '/' + sys.id;
          const container = h('div', { class: 'fav-children' });
          const counts = [plural(sys.siteCount, 'site'), plural(sys.departmentCount, 'department'),
            plural(sys.channelCount, sys.kind === 'trunk' ? 'talkgroup' : 'channel')];
          if (sys.kind !== 'trunk') counts.shift();
          const sd = h('details', { class: 'fav-system' + (sys.avoided ? ' avoided' : ''), open: openSystems.has(k) },
            h('summary', null,
              h('span', { class: 'node-title' }, sys.name),
              sys.avoided ? badge('AVOID', 'red') : null,
              h('span', { class: 'badge gray' }, sys.systemType || sys.kind),
              h('span', { class: 'muted small' }, ' ' + counts.join(' · '))),
            container);
          sd.addEventListener('toggle', () => {
            if (sd.open) { openSystems.add(k); loadDetail(list, sys, container); } else openSystems.delete(k);
          });
          if (sd.open) loadDetail(list, sys, container);
          ld.appendChild(sd);
        }
        body.appendChild(ld);
      }
    }

    const reloadSoon = debounce(() => load(false), 500);
    render();
    load(false);

    return {
      update(kind) {
        if (kind === 'favorites') { detailCache.clear(); reloadSoon(); }
        else if (kind === 'status' && fav && !fav.loaded) render();
      },
      refresh() { load(false); },
    };
  }

  // ---------------------------------------------------------------------------
  // Router
  // ---------------------------------------------------------------------------

  const VIEWS = {
    live: { title: 'Live', make: LiveView },
    hits: { title: 'Hit Log', make: HitsView },
    activity: { title: 'Site Activity', make: ActivityView },
    clips: { title: 'Clips', make: ClipsView, nav: 'activity' },
    discovery: { title: 'Discovery', make: DiscoveryView },
    console: { title: 'Console', make: ConsoleView },
    favorites: { title: 'Favorites', make: FavoritesView },
  };

  const Router = {
    name: null,
    view: null,
    root: null,

    parse() {
      let raw = location.hash.replace(/^#\/?/, '');
      const i = raw.indexOf('?');
      const name = (i < 0 ? raw : raw.slice(0, i)) || 'live';
      const params = new URLSearchParams(i < 0 ? '' : raw.slice(i + 1));
      return { name: VIEWS[name] ? name : 'live', params };
    },

    render() {
      const { name, params } = this.parse();
      if (this.view && this.view.unmount) { try { this.view.unmount(); } catch (e) { console.error(e); } }
      this.view = null;
      this.name = name;
      clear(this.root);
      const def = VIEWS[name];
      document.title = def.title + ' – ScannerDeck';
      const navName = def.nav || name;
      for (const a of document.querySelectorAll('.tabs a')) {
        const on = a.dataset.route === navName;
        a.classList.toggle('active', on);
        if (on) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current');
      }
      try {
        this.view = def.make(this.root, params) || null;
      } catch (e) {
        console.error(e);
        this.root.appendChild(emptyState('Something went wrong', String(e && e.message || e)));
      }
      window.scrollTo(0, 0);
    },
  };

  // Discovery count on the nav tab.
  globalListeners.push(kind => {
    if (kind !== 'discovery') return;
    const a = document.querySelector('.tabs a[data-route="discovery"]');
    if (!a) return;
    let b = a.querySelector('.tab-badge');
    const n = S.discovery ? S.discovery.runs.length : 0;
    if (n > 0) {
      if (!b) { b = h('span', { class: 'tab-badge' }); a.appendChild(b); }
      setText(b, String(n));
    } else if (b) b.remove();
  });

  // ---------------------------------------------------------------------------
  // Startup
  // ---------------------------------------------------------------------------

  let booted = false;

  function boot() {
    if (!booted) {
      booted = true;
      window.addEventListener('hashchange', () => Router.render());
      Router.render();
    } else if (Router.view && Router.view.refresh) {
      Router.view.refresh();
    }
    Link.start();
    attempt(loadStatus());
    attempt(loadHits());
    api('/api/session', { noAuthPrompt: true }).then(sess => { S.session = sess; emit('session'); }).catch(() => {});
  }

  async function start() {
    Router.root = document.getElementById('view');
    Player.init();
    document.getElementById('auth-form').addEventListener('submit', ev => Auth.submit(ev));
    const chip = document.getElementById('audio-chip');
    if (chip) chip.addEventListener('click', () => LiveAudio.stop());
    Link.setMode('connecting');

    let sess = null;
    for (;;) {
      try {
        sess = await api('/api/session', { noAuthPrompt: true });
        break;
      } catch (e) {
        Link.setMode('offline');
        if (!Router.root.firstChild || !Router.root.querySelector('.offline-msg')) {
          clear(Router.root).appendChild(h('div', { class: 'offline-msg' },
            emptyState('Can’t reach ScannerDeck', 'Make sure ScannerDeck is running on the Mac with Web Access turned on. Retrying…')));
        }
        await new Promise(r => setTimeout(r, 3000));
      }
    }
    clear(Router.root);
    S.session = sess;
    if (sess.authRequired && !sess.authenticated) {
      // Render the shell behind the overlay so routing is ready after sign-in.
      Auth.required();
      return;
    }
    boot();
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start);
  else start();
})();
