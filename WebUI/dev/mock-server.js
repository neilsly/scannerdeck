#!/usr/bin/env node
// Development-only mock of the ScannerDeck web API (docs/WEB_PLAN.md §2), for working on WebUI/
// without the app. Plain Node, no dependencies. Not embedded in the app.
//
//   node WebUI/dev/mock-server.js            # http://127.0.0.1:8642/  (localhost scope, no auth)
//   MOCK_LAN=1 node WebUI/dev/mock-server.js # requires access code "testcode"
//   PORT=9000 MOCK_SSE_FULL=1 ...            # MOCK_SSE_FULL makes /api/events return 503 (tests polling)
//   MOCK_AUDIO=none|denied|undetermined|stopped|old  # audio states (default: running); old = no audio routes (404)
//
// Live audio (docs/AUDIO_PLAN.md §3): synthetic speech-like bursts every few seconds over a −60 dBFS
// noise floor, streamed as PCM16LE mono 16 kHz from /api/audio/live (split at odd byte offsets on
// purpose). Dev-only helpers for tests: GET /dev/audio/kill (drops every live stream),
// GET /dev/audio/stall?ms=6000 (stops sending without closing), GET /dev/audio/running?on=0|1.
'use strict';

const http = require('http');
const fs = require('fs');
const path = require('path');

const PORT = Number(process.env.PORT || 8642);
const LAN = !!process.env.MOCK_LAN;
const SSE_FULL = !!process.env.MOCK_SSE_FULL;
const CODE = 'testcode';
const ROOT = path.join(__dirname, '..');
const CSP = "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; media-src 'self'; connect-src 'self'; frame-ancestors 'none'";

const iso = d => new Date(d).toISOString().replace(/\.\d{3}Z$/, 'Z');
const now = () => Date.now();

// ---- State ----------------------------------------------------------------

const SYSTEM = "Michigan's Public Safety Communications System (MPSCS)";
const SITE = 'Kent County Simulcast';
const state = {
  conn: 'connected', port: '/dev/cu.usbmodem1101', ports: ['/dev/cu.usbmodem1101', '/dev/cu.usbmodem2201'],
  usbSwitch: 'none', lastError: null, volume: 8, squelch: 3, signal: 3, hold: false, lastUpdate: now(),
  recording: true, busy: null, showStatusPackets: false,
};
let hits = [];
let consoleLines = [];
let seq = 0;
let pendingRuns = [
  { key: 'E:|BCDx36HP|discovery|A_RUN0003', runName: 'A_RUN0003', system: SYSTEM, site: SITE, systemType: 'P25 One Frequency',
    start: iso(now() - 9 * 3600e3), end: iso(now() - 1 * 3600e3), calls: 812, talkgroups: 64, clearTalkgroups: 51,
    encryptedTalkgroups: 13, partlyEncryptedTalkgroups: 2, clips: 233,
    callsPerHour: Array.from({ length: 8 }, (_, i) => ({ hour: iso(now() - (9 - i) * 3600e3), count: [40, 80, 120, 30, 10, 5, 60, 140][i] })) },
  { key: 'E:|BCDx36HP|discovery|A_RUN0004', runName: 'A_RUN0004', system: 'Grand Rapids "City" Trunk', site: '', systemType: 'Motorola',
    calls: 12, talkgroups: 4, clearTalkgroups: 4, encryptedTalkgroups: 0, partlyEncryptedTalkgroups: 0, clips: 3, callsPerHour: [] },
];
const clients = new Set();

// ---- Live audio -------------------------------------------------------------

const AUDIO_MODE = process.env.MOCK_AUDIO || 'running';
const AUDIO_RATE = 16000;
const AUDIO_MAX_LISTENERS = 8;
const audio = {
  available: AUDIO_MODE !== 'none', running: AUDIO_MODE === 'running',
  permission: AUDIO_MODE === 'denied' ? 'denied' : AUDIO_MODE === 'undetermined' ? 'undetermined' : 'granted',
  device: AUDIO_MODE === 'none' ? null : 'CUBILUX HLMS-C4 Line IN', recording: true, recordingCall: false,
  rms: -120, peak: -120, peakAt: 0, listeners: new Set(), stallUntil: 0, sample: 0, phase: 0, started: Date.now(),
};

/** Seconds into the 6.5 s cycle → is a call on the air, and how far into it. */
function callAt(sec) {
  const cycle = 6.5;
  const k = Math.floor(sec / cycle);
  const len = 1.8 + ((k * 7) % 5) * 0.4; // 1.8–3.4 s calls
  const t = sec - k * cycle - 0.6;
  return t >= 0 && t < len ? { t, len } : null;
}

function gauss() { return (Math.random() + Math.random() + Math.random() + Math.random() - 2) * 1.2247; } // ~N(0,1)

/** n samples of synthetic scanner audio as Int16 PCM, plus the block's RMS/peak (linear). */
function synthBlock(n) {
  const buf = Buffer.alloc(n * 2);
  let sum = 0;
  let peak = 0;
  for (let i = 0; i < n; i++) {
    const sec = audio.sample / AUDIO_RATE;
    let v = gauss() * 0.001; // −60 dBFS noise floor
    const call = callAt(sec);
    if (call) {
      const f0 = 115 + 35 * Math.sin(2 * Math.PI * 0.6 * sec) + 10 * Math.sin(2 * Math.PI * 3.1 * sec);
      audio.phase += 2 * Math.PI * f0 / AUDIO_RATE;
      let voiced = 0;
      for (let hm = 1; hm <= 10; hm++) voiced += Math.sin(hm * audio.phase) * (hm === 3 || hm === 4 ? 1.4 : 1) / hm;
      const syll = Math.max(0, Math.sin(2 * Math.PI * 4.2 * sec + Math.sin(2 * Math.PI * 0.9 * sec)));
      const ramp = Math.min(1, call.t / 0.03, (call.len - call.t) / 0.03);
      v += ramp * (0.36 * voiced * (0.25 + 0.75 * syll) + 0.03 * gauss());
      if (call.len - call.t < 0.15) v += 0.12 * gauss(); // squelch tail
    }
    v = Math.max(-1, Math.min(1, v));
    buf.writeInt16LE(Math.round(v * 32767), i * 2);
    sum += v * v;
    const a = Math.abs(v);
    if (a > peak) peak = a;
    audio.sample += 1;
  }
  return { buf, rms: Math.sqrt(sum / n), peak };
}

const dB = x => (x > 0 ? Math.max(-120, 20 * Math.log10(x)) : -120);
const round1 = x => Math.round(x * 10) / 10;

function audioStatus() {
  return {
    available: audio.available, running: audio.available && audio.running && audio.permission === 'granted',
    device: audio.device, level: { rms: round1(audio.rms), peak: round1(audio.peak) },
    listeners: audio.listeners.size, maxListeners: AUDIO_MAX_LISTENERS, recording: audio.recording,
    recordingCall: audio.recording && audio.recordingCall, permission: audio.permission,
    error: audio.available && !audio.running && audio.permission === 'granted' ? 'The audio input was disconnected.' : undefined,
  };
}

// Produce audio in real time (20 ms ticks, catching up on timer jitter), ~100 ms per network chunk.
let audioOut = [];
let audioOutLen = 0;
setInterval(() => {
  const running = audioStatus().running;
  const due = Math.floor((Date.now() - audio.started) / 1000 * AUDIO_RATE);
  if (!running) { audio.sample = due; audio.rms = -120; audio.peak = -120; audio.recordingCall = false; return; }
  const n = Math.min(due - audio.sample, AUDIO_RATE);
  if (n <= 0) return;
  const block = synthBlock(n);
  // Meter like the app's AudioLevelMeter: fast attack, ~100 dB/s release, 1 s peak hold.
  const rms = dB(block.rms);
  const peak = dB(block.peak);
  audio.rms = rms >= audio.rms ? rms : Math.max(rms, audio.rms - 100 * n / AUDIO_RATE);
  if (peak >= audio.peak || Date.now() - audio.peakAt > 1000) { audio.peak = peak; audio.peakAt = Date.now(); }
  audio.recordingCall = !!callAt(audio.sample / AUDIO_RATE);
  audioOut.push(block.buf);
  audioOutLen += block.buf.length;
  if (audioOutLen < AUDIO_RATE * 2 / 10) return;
  const chunk = Buffer.concat(audioOut);
  audioOut = [];
  audioOutLen = 0;
  if (Date.now() < audio.stallUntil) return;
  for (const res of audio.listeners) {
    // Split at an odd offset so clients must carry a byte across chunks.
    const cut = 1 + 2 * Math.floor(Math.random() * (chunk.length / 2 - 1));
    res.write(chunk.subarray(0, cut));
    const rest = chunk.subarray(cut);
    setTimeout(() => { if (audio.listeners.has(res)) res.write(rest); }, 8); // separate reads in the browser
  }
}, 20);
setInterval(() => { if (clients.size) broadcast('audio', audioStatus()); }, 200);

/** A short 16 kHz WAV of the synthetic speech, for hits' clipURL. */
function speechWav(id) {
  const saved = { sample: audio.sample, phase: audio.phase };
  audio.sample = Math.round((0.6 + (parseInt(id.slice(-2), 16) % 5) * 6.5) * AUDIO_RATE);
  const block = synthBlock(Math.round(1.8 * AUDIO_RATE));
  Object.assign(audio, saved);
  const fmt = Buffer.alloc(24);
  fmt.write('fmt ', 0, 'latin1'); fmt.writeUInt32LE(16, 4); fmt.writeUInt16LE(1, 8); fmt.writeUInt16LE(1, 10);
  fmt.writeUInt32LE(AUDIO_RATE, 12); fmt.writeUInt32LE(AUDIO_RATE * 2, 16); fmt.writeUInt16LE(2, 20); fmt.writeUInt16LE(16, 22);
  const dh = Buffer.alloc(8); dh.write('data', 0, 'latin1'); dh.writeUInt32LE(block.buf.length, 4);
  const body = Buffer.concat([Buffer.from('WAVE', 'latin1'), fmt, dh, block.buf]);
  const riff = Buffer.alloc(8); riff.write('RIFF', 0, 'latin1'); riff.writeUInt32LE(body.length, 4);
  return Buffer.concat([riff, body]);
}

function hitClipURL() { return '/clips/aa' + require('crypto').randomBytes(7).toString('hex') + '.wav'; }

function log(direction, text) {
  seq += 1;
  const line = { seq, time: iso(now()), direction, text };
  consoleLines.push(line);
  if (consoleLines.length > 2000) consoleLines.shift();
  broadcast('console', { lines: [line] });
}

const CHANNELS = [
  ['Kent Co Sheriff', 'Kent Sheriff Disp', '3159'], ['GRPD', 'GRPD Dispatch 1', '1201'],
  ['Kent Co Fire', "Fire Tac 'B'", '3301'], ['MSP', 'MSP D6 Dispatch', '5001'],
];

function liveStatus() {
  const ch = CHANNELS[Math.floor(now() / 7000) % CHANNELS.length];
  const scanner = state.conn === 'connected' ? {
    mode: 'Trunk Scan', screen: 'trunk_scan', favoritesList: 'Home', system: SYSTEM, systemType: 'P25Standard',
    department: ch[0], site: SITE, channel: state.signal ? ch[1] : undefined, nameFromRR: false, frequency: '0853.2125MHz', tgid: state.signal ? ch[2] : undefined,
    unitID: state.signal ? '1234567' : undefined, rssi: '-82',
    signal: state.signal, volume: state.volume, squelch: state.squelch, hold: state.hold, onChannel: state.signal > 0, usbModePrompt: false,
    flags: { att: false, rec: false, mute: false, p25: 'P25 Phase I' }, displayText: ['Kent County Simulcast', 'ID Search  <>"&\''],
  } : undefined;
  const st = {
    serverTime: iso(now()),
    connection: {
      state: state.conn, port: state.port, ports: state.ports, model: state.conn === 'connected' ? 'SDS100' : '',
      firmware: state.conn === 'connected' ? 'Version 1.23.06' : '', lastUpdate: state.conn === 'connected' ? iso(state.lastUpdate) : undefined,
      usbSwitch: state.usbSwitch, canSwitchToMassStorage: state.usbSwitch === 'none' && state.conn === 'connected',
      canSwitchToSerial: state.usbSwitch === 'none' && state.conn !== 'connected',
    },
    ranges: { volume: { min: 0, max: 15 }, squelch: { min: 0, max: 15 } },
  };
  if (scanner) st.scanner = scanner;
  if (state.lastError) st.lastError = state.lastError;
  if (state.idSearchLost) st.idSearchLost = state.idSearchLost;
  return st;
}

function activityOverview() {
  return {
    recording: state.recording, busy: state.busy || undefined,
    systems: [
      { name: 'Grand Rapids "City" Trunk', rrProblem: 'No RadioReference system matched “Grand Rapids”.', sites: [{ name: '', calls: 12 }] },
      { name: SYSTEM, rr: { systemId: 1234, name: 'MPSCS' }, sites: [{ name: SITE, calls: 812, loggedSince: iso(now() - 3 * 86400e3) }, { name: 'Ottawa County', calls: 40, loggedSince: iso(now() - 86400e3) }] },
    ],
  };
}

function talkgroups(system, site) {
  const n = system === SYSTEM ? 40 : 3;
  const rows = [];
  for (let i = 0; i < n; i++) {
    const tgid = String(1000 + i * 37);
    const enc = i % 9 === 0 ? 'full' : i % 7 === 0 ? 'partial' : 'none';
    rows.push({
      tgid, name: i % 5 === 0 ? 'TGID ' + tgid : "Kent Co. Sheriff's \"Tac\" " + i, nameSource: i % 5 === 0 ? 'none' : 'radioreference',
      category: i % 5 === 0 ? '' : ['Law Dispatch', 'Fire-Tac', 'EMS', 'Public Works'][i % 4], encryption: enc,
      encryptionSource: 'radioreference', pattern: ['regular', 'visiting', 'learning'][i % 3],
      patternExplanation: 'Heard on 3 days', calls: 200 - i * 4, airtimeSeconds: 4000 - i * 90,
      firstHeard: iso(now() - 3 * 86400e3), lastHeard: iso(now() - i * 1800e3), distinctDays: 3, unitCount: 9,
      hourCounts: Array.from({ length: 24 }, (_, hh) => Math.max(0, Math.round(10 * Math.sin((hh + i) / 3)))),
      busiestHours: '7–9 AM', clipCount: enc === 'full' ? 0 : (i % 4) + 1, inFavorites: i % 3 === 0 ? true : i % 3 === 1 ? false : undefined,
    });
    if (rows[i].inFavorites === undefined) rows[i].inFavorites = false;
  }
  return { system, site, favoritesLoaded: true, talkgroups: rows };
}

function clipsFor(system, site, tgid) {
  const n = (Number(tgid) % 4) + 1;
  const clips = [];
  for (let i = 0; i < n; i++) {
    const id = (Number(tgid) * 16 + i).toString(16).padStart(16, '0');
    clips.push({ id, url: '/clips/' + id + '.wav', time: iso(now() - (n - i) * 600e3), durationSeconds: 1 + i * 0.4, run: 'A_RUN0002', sizeBytes: 30000, mime: 'audio/wav' });
  }
  return { system, site, tgid, name: "Kent Co. Sheriff's \"Tac\"", clips };
}

function makeWav(id) {
  const rate = 8000;
  const seconds = 1 + (parseInt(id.slice(-1), 16) % 4) * 0.4;
  const samples = Math.round(rate * seconds);
  const freq = 440 + (parseInt(id.slice(-2), 16) % 8) * 60;
  const data = Buffer.alloc(samples * 2);
  for (let i = 0; i < samples; i++) data.writeInt16LE(Math.round(8000 * Math.sin(2 * Math.PI * freq * i / rate)), i * 2);
  const list = Buffer.from('LIST\x0c\x00\x00\x00INFOunid\x00\x00\x00\x00', 'latin1');
  const fmt = Buffer.alloc(24);
  fmt.write('fmt ', 0, 'latin1'); fmt.writeUInt32LE(16, 4); fmt.writeUInt16LE(1, 8); fmt.writeUInt16LE(1, 10);
  fmt.writeUInt32LE(rate, 12); fmt.writeUInt32LE(rate * 2, 16); fmt.writeUInt16LE(2, 20); fmt.writeUInt16LE(16, 22);
  const dh = Buffer.alloc(8); dh.write('data', 0, 'latin1'); dh.writeUInt32LE(data.length, 4);
  const body = Buffer.concat([Buffer.from('WAVE', 'latin1'), list, fmt, dh, data]);
  const riff = Buffer.alloc(8); riff.write('RIFF', 0, 'latin1'); riff.writeUInt32LE(body.length, 4);
  return Buffer.concat([riff, body]);
}

function discoveryState() {
  return { cardMounted: true, busy: state.busy || undefined, conventionalRunCount: 1, runs: pendingRuns };
}

const favorites = {
  loaded: true, directory: '/Volumes/SDS100/BCDx36HP/favorites_lists', isDirty: false,
  lists: [{ id: 'L1', name: 'Home', filename: 'f_000001.hpd', systems: [
    { id: 'S1', name: SYSTEM, kind: 'trunk', systemType: 'P25Standard', avoided: false, siteCount: 1, departmentCount: 2, channelCount: 3 },
    { id: 'S2', name: 'Kent "Fire" Conventional', kind: 'conventional', systemType: 'Conventional', avoided: true, siteCount: 0, departmentCount: 1, channelCount: 1 },
  ] }],
};

function favDetail(list, sys) {
  const base = favorites.lists[0].systems.find(x => x.id === sys);
  if (list !== 'L1' || !base) return null;
  if (base.kind === 'trunk') {
    return Object.assign({}, base, {
      sites: [{ id: 'T1', name: SITE, avoided: false, latitude: '42.96', longitude: '-85.67', rangeMiles: '20', frequencies: [{ frequencyMHz: 853.2125, lcn: '' }, { frequencyMHz: 854.4375, lcn: '' }] }],
      departments: [
        { id: 'D1', name: 'Sheriff', avoided: false, channels: [
          { id: 'C1', name: 'Kent Sheriff Disp', avoided: false, kind: 'talkgroup', tgid: '3159', audioType: 'ALL', serviceType: 3, serviceTypeName: 'Law Dispatch' },
          { id: 'C2', name: "Sheriff's Tac <b>", avoided: true, kind: 'talkgroup', tgid: '3160', audioType: 'Digital', serviceType: 4, serviceTypeName: 'Law Tac' }] },
        { id: 'D2', name: 'Fire', avoided: false, channels: [
          { id: 'C3', name: 'Fire Disp', avoided: false, kind: 'talkgroup', tgid: '3301', audioType: 'ALL', serviceType: 5, serviceTypeName: 'Fire Dispatch' }] },
      ],
    });
  }
  return Object.assign({}, base, { sites: [], departments: [{ id: 'D3', name: 'Fire', avoided: false, channels: [
    { id: 'C4', name: 'Fireground', avoided: false, kind: 'channel', frequencyMHz: 154.43, modulation: 'FM', tone: 'TONE=C110.9', serviceType: 5, serviceTypeName: 'Fire Dispatch' }] }] });
}

// ---- HTTP -----------------------------------------------------------------

function send(res, status, body, headers) {
  const h = Object.assign({ 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', Connection: 'close' }, headers || {});
  if (body === undefined || status === 204) { res.writeHead(status, h); res.end(); return; }
  const data = Buffer.isBuffer(body) ? body : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body));
  if (!h['Content-Type']) h['Content-Type'] = 'application/json; charset=utf-8';
  h['Content-Length'] = data.length;
  res.writeHead(status, h);
  res.end(data);
}
const err = (res, status, code, message) => send(res, status, { error: { code, message } });

function authed(req) {
  if (!LAN) return true;
  if ((req.headers.authorization || '').toLowerCase() === 'bearer ' + CODE) return true; // as the app (scannerdeck-mcp)
  const cookie = req.headers.cookie || '';
  return cookie.split(/;\s*/).some(c => c === 'scannerdeck_code=' + CODE);
}

function broadcast(name, data) {
  const chunk = 'event: ' + name + '\ndata: ' + JSON.stringify(data) + '\n\n';
  for (const c of clients) c.write(chunk);
}

const STATIC = { '/': 'index.html', '/index.html': 'index.html', '/app.js': 'app.js', '/app.css': 'app.css', '/icon.svg': 'icon.svg' };
const MIME = { html: 'text/html; charset=utf-8', js: 'text/javascript; charset=utf-8', css: 'text/css; charset=utf-8', svg: 'image/svg+xml' };

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://x');
  const p = url.pathname;
  const q = k => url.searchParams.get(k);

  if (req.method === 'GET' && STATIC[p]) {
    if (q('code') != null) {
      const ok = q('code').trim().toLowerCase() === CODE;
      return send(res, 302, undefined, Object.assign({ Location: '/' }, ok ? { 'Set-Cookie': 'scannerdeck_code=' + CODE + '; Path=/; HttpOnly; SameSite=Lax' } : {}));
    }
    const f = STATIC[p];
    const extra = { 'Content-Type': MIME[f.split('.').pop()], 'Cache-Control': 'no-cache' };
    if (f === 'index.html') extra['Content-Security-Policy'] = CSP;
    return send(res, 200, fs.readFileSync(path.join(ROOT, f)), extra);
  }

  let body = '';
  req.on('data', c => { body += c; });
  req.on('end', () => {
    let json = {};
    if (req.method === 'POST') {
      if (!(req.headers['content-type'] || '').startsWith('application/json')) return err(res, 415, 'unsupported_media_type', 'POST requires application/json');
      try { json = JSON.parse(body || 'null'); } catch (e) { return err(res, 400, 'bad_request', 'Malformed JSON'); }
      if (json == null || typeof json !== 'object') return err(res, 400, 'bad_request', 'Body must be an object');
    }
    route(req, res, p, q, json);
  });
});

function route(req, res, p, q, json) {
  const M = req.method;
  if (p === '/api/session' && M === 'GET') return send(res, 200, { authenticated: authed(req), authRequired: LAN, scope: LAN ? 'lan' : 'localhost', appVersion: 'dev' });
  if (p === '/api/session' && M === 'POST') {
    if (!LAN) return send(res, 204);
    if (String(json.code || '').trim().toLowerCase() === CODE) return send(res, 204, undefined, { 'Set-Cookie': 'scannerdeck_code=' + CODE + '; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax' });
    return err(res, 401, 'unauthorized', 'Wrong code');
  }
  if (p === '/api/session/logout' && M === 'POST') return send(res, 204, undefined, { 'Set-Cookie': 'scannerdeck_code=; Path=/; Max-Age=0' });
  if ((p.startsWith('/api/') || p.startsWith('/clips/')) && !authed(req)) {
    return err(res, 401, 'unauthorized', 'Access code required. Open the link shown in ScannerDeck ▸ Settings ▸ Web Access, or enter the code.');
  }

  if (p === '/api/events' && M === 'GET') {
    if (SSE_FULL) return err(res, 503, 'unavailable', 'Too many event streams');
    res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', Connection: 'keep-alive' });
    res.write('retry: 3000\n\n');
    res.write('event: status\ndata: ' + JSON.stringify(liveStatus()) + '\n\n');
    res.write('event: discovery\ndata: ' + JSON.stringify(discoveryState()) + '\n\n');
    clients.add(res);
    res.on('close', () => clients.delete(res));
    return;
  }
  if (AUDIO_MODE !== 'old') {
    if (p === '/api/audio' && M === 'GET') return send(res, 200, audioStatus());
    if (p === '/api/audio/record' && M === 'POST') {
      if (typeof json.enabled !== 'boolean') return err(res, 400, 'bad_request', '"enabled" must be true or false.');
      if (!audio.available) return err(res, 409, 'audio_unavailable', 'No audio input is set up.');
      audio.recording = json.enabled;
      broadcast('audio', audioStatus());
      return send(res, 200, audioStatus());
    }
    if (p === '/api/audio/live' && (M === 'GET' || M === 'HEAD')) {
      const st = audioStatus();
      if (!st.running) {
        const msg = !st.available ? 'No audio input is set up in ScannerDeck.'
          : st.permission !== 'granted' ? 'ScannerDeck isn’t allowed to use the audio input.' : 'Audio capture isn’t running.';
        return err(res, 409, 'audio_not_running', msg);
      }
      const headers = { 'Content-Type': 'audio/L16;rate=16000;channels=1', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', Connection: 'close' };
      if (M === 'HEAD') { res.writeHead(200, headers); return res.end(); }
      if (audio.listeners.size >= AUDIO_MAX_LISTENERS) return err(res, 503, 'unavailable', 'Too many listeners. Close another ScannerDeck tab and try again.');
      res.writeHead(200, headers);
      res.flushHeaders();
      audio.listeners.add(res);
      res.on('close', () => audio.listeners.delete(res));
      return;
    }
  }
  if (p === '/dev/audio/kill') { for (const r of audio.listeners) r.destroy(); audio.listeners.clear(); return send(res, 204); }
  if (p === '/dev/audio/stall') { audio.stallUntil = Date.now() + Number(q('ms') || 6000); return send(res, 204); }
  if (p === '/dev/audio/running') {
    audio.running = q('on') !== '0';
    if (!audio.running) { for (const r of audio.listeners) r.end(); audio.listeners.clear(); }
    broadcast('audio', audioStatus());
    return send(res, 204);
  }
  if (p === '/api/status' && M === 'GET') return send(res, 200, liveStatus());
  if (p === '/api/scanner/ports/refresh' && M === 'POST') return send(res, 200, liveStatus());
  if (p === '/api/scanner/connect' && M === 'POST') { if (json.port) state.port = json.port; state.conn = 'connected'; pushStatus(); return send(res, 200, liveStatus()); }
  if (p === '/api/scanner/disconnect' && M === 'POST') { state.conn = 'disconnected'; pushStatus(); return send(res, 200, liveStatus()); }
  if (p === '/api/scanner/key' && M === 'POST') {
    if (state.conn !== 'connected') return err(res, 409, 'not_connected', 'The scanner isn’t connected.');
    log('sent', 'KEY,' + json.key + ',' + (json.long ? 'L' : 'P'));
    if (json.key === 'function') { state.lastError = 'Mock error: the "Func" key isn\'t mocked <b>bold</b>'; pushStatus(); }
    return send(res, 204);
  }
  if ((p === '/api/scanner/volume' || p === '/api/scanner/squelch') && M === 'POST') {
    if (state.conn !== 'connected') return err(res, 409, 'not_connected', 'The scanner isn’t connected.');
    state[p.split('/').pop()] = json.value | 0; log('sent', (p.endsWith('volume') ? 'VOL,' : 'SQL,') + json.value); pushStatus(); return send(res, 204);
  }
  if (p === '/api/scanner/usb-mode' && M === 'POST') {
    if (json.mode === 'serial') return err(res, 409, 'favorites_unsaved', 'Favorites have unsaved edits.');
    state.usbSwitch = 'toMassStorage'; pushStatus();
    setTimeout(() => { state.usbSwitch = 'none'; state.conn = 'disconnected'; pushStatus(); }, 4000);
    return send(res, 202, liveStatus());
  }
  if (p === '/api/scanner/id-search' && M === 'POST') {
    state.idSearchLost = null; pushStatus(); return send(res, 200, liveStatus());
  }
  // Dev only: simulate the scanner dropping out of ID Search.
  if (p === '/api/dev/id-search-lost' && M === 'POST') {
    state.idSearchLost = "Michigan's Public Safety Communications System (MPSCS)"; pushStatus(); return send(res, 204);
  }
  if (p === '/api/errors/dismiss' && M === 'POST') { state.lastError = null; pushStatus(); return send(res, 204); }
  if (p === '/api/hits' && M === 'GET') {
    const f = searchNormalize(q('q') || '');
    const m = hits.filter(x => !f || [x.system, x.department, x.channel, x.tgid, x.frequency, x.unitID, x.transcript].some(v => v && searchNormalize(v).includes(f)));
    return send(res, 200, { total: hits.length, matched: m.length, hits: m.slice(0, Number(q('limit') || 500)) });
  }
  if (p === '/api/hits.csv' && M === 'GET') return send(res, 200, 'start,duration_s,system\n', { 'Content-Type': 'text/csv; charset=utf-8', 'Content-Disposition': 'attachment; filename="scanner-hits.csv"' });
  if (p === '/api/hits/clear' && M === 'POST') { hits = []; broadcast('hits_cleared', {}); return send(res, 204); }
  if (p === '/api/console' && M === 'GET') {
    const after = q('after');
    const limit = Number(q('limit') || 500);
    const lines = after != null ? consoleLines.filter(l => l.seq > Number(after)).slice(0, limit) : consoleLines.slice(-limit);
    return send(res, 200, { lines, lastSeq: seq, showStatusPackets: state.showStatusPackets });
  }
  if (p === '/api/console/send' && M === 'POST') {
    const c = String(json.command || '').trim();
    if (!c || /[\x00-\x1f]/.test(c)) return err(res, 400, 'bad_request', 'Invalid command');
    if (state.conn !== 'connected') return err(res, 409, 'not_connected', 'The scanner isn’t connected.');
    log('sent', c); setTimeout(() => log('received', c.split(',')[0] + ',OK'), 150); return send(res, 204);
  }
  if (p === '/api/console/clear' && M === 'POST') { consoleLines = []; broadcast('console_cleared', {}); return send(res, 204); }
  if (p === '/api/console/options' && M === 'POST') { state.showStatusPackets = !!json.showStatusPackets; return send(res, 204); }
  if (p === '/api/activity' && M === 'GET') return send(res, 200, activityOverview());
  if (p === '/api/activity/talkgroups' && M === 'GET') {
    if (q('system') == null || q('site') == null) return err(res, 400, 'bad_request', 'system and site are required');
    if (q('site') === 'nope') return err(res, 404, 'not_found', 'No calls');
    return send(res, 200, talkgroups(q('system'), q('site')));
  }
  if (p === '/api/activity/recording' && M === 'POST') { state.recording = !!json.enabled; broadcast('activity', activityOverview()); return send(res, 204); }
  if (p === '/api/discovery' && M === 'GET') return send(res, 200, discoveryState());
  if (p === '/api/discovery/rescan' && M === 'POST') return send(res, 200, discoveryState());
  if (p === '/api/discovery/import' && M === 'POST') {
    if (state.busy) return err(res, 409, 'busy', 'Busy');
    const keys = Array.isArray(json.keys) ? json.keys : [];
    if (!keys.length) return err(res, 400, 'bad_request', 'keys required');
    state.busy = 'Copying clips…'; broadcast('discovery', discoveryState());
    setTimeout(() => {
      const imported = pendingRuns.filter(r => keys.includes(r.key));
      pendingRuns = pendingRuns.filter(r => !keys.includes(r.key));
      state.busy = null;
      const last = imported[imported.length - 1];
      broadcast('discovery', discoveryState());
      send(res, 200, { imported: imported.map(r => r.key), notFound: keys.filter(k => !imported.some(r => r.key === k)), errors: [],
        lastImported: last ? { system: last.system, site: last.site } : undefined, state: discoveryState() });
    }, 2000);
    return;
  }
  if (p === '/api/clips' && M === 'GET') {
    if (q('system') == null || q('site') == null || q('tgid') == null) return err(res, 400, 'bad_request', 'missing');
    return send(res, 200, clipsFor(q('system'), q('site'), q('tgid')));
  }
  const cm = /^\/clips\/([0-9a-f]{16})\.wav$/.exec(p);
  if (cm && (M === 'GET' || M === 'HEAD')) {
    const wav = cm[1].startsWith('aa') ? speechWav(cm[1]) : makeWav(cm[1]);
    const range = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range || '');
    const base = { 'Content-Type': 'audio/wav', 'Accept-Ranges': 'bytes', 'Cache-Control': 'private, max-age=86400' };
    if (range) {
      let a = range[1] === '' ? wav.length - Number(range[2]) : Number(range[1]);
      let b = range[1] === '' || range[2] === '' ? wav.length - 1 : Math.min(Number(range[2]), wav.length - 1);
      if (a >= wav.length) { res.writeHead(416, { 'Content-Range': 'bytes */' + wav.length }); return res.end(); }
      a = Math.max(0, a);
      const part = wav.subarray(a, b + 1);
      return send(res, 206, M === 'HEAD' ? undefined : part, Object.assign(base, { 'Content-Range': 'bytes ' + a + '-' + b + '/' + wav.length }));
    }
    return send(res, 200, M === 'HEAD' ? undefined : wav, base);
  }
  if (p === '/api/favorites' && M === 'GET') return send(res, 200, favorites);
  const fm = /^\/api\/favorites\/lists\/([^/]+)\/systems\/([^/]+)$/.exec(p);
  if (fm && M === 'GET') {
    const d = favDetail(decodeURIComponent(fm[1]), decodeURIComponent(fm[2]));
    return d ? send(res, 200, d) : err(res, 404, 'not_found', 'Unknown favorites id');
  }
  if (p.startsWith('/api/')) return err(res, 404, 'not_found', 'Unknown route');
  return send(res, 404, 'Not found', { 'Content-Type': 'text/plain; charset=utf-8' });
}

function pushStatus() { broadcast('status', liveStatus()); }

// Sample on-device transcripts (real SpeechTranscriber output on Kent County clips: rough on purpose).
const TRANSCRIPTS = [
  'Engine 3 med 0 district 7 at 237 Jefferson Avenue southeast. Respond on channel one.',
  'Your door to file a police report on an accident. 1350',
  '10 4. 1333.',
  'Go ahead. Patients turned over life, you can show off Port Sheldon units clear and available.',
  '501 central be at the court. 501 out at court 1030.',
  'Do you have a door or entrance for us to go to? We don\'t see anybody.',
  'Transfer pick up is at 1600 so will you be able to take that?',
];
function sampleTranscript() { return TRANSCRIPTS[Math.floor(Math.random() * TRANSCRIPTS.length)]; }
function searchNormalize(s) {
  return String(s).normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
}

// Simulated traffic.
setInterval(() => {
  state.lastUpdate = now();
  state.signal = Math.floor(now() / 3000) % 3 === 0 ? 0 : 1 + Math.floor(Math.random() * 5);
  if (state.conn === 'connected') pushStatus();
}, 1000);
let openHit = null;
setInterval(() => {
  if (state.conn !== 'connected') return;
  if (openHit && Math.random() < 0.6) {
    openHit.end = iso(now()); openHit.durationSeconds = (Date.parse(openHit.end) - Date.parse(openHit.start)) / 1000;
    if (audio.recording && audioStatus().running && !openHit.clipURL && Math.random() < 0.7) {
      openHit.clipURL = hitClipURL();
      // The transcript follows the clip a moment later, as an update (most calls have speech).
      const hit = openHit;
      if (Math.random() < 0.65) setTimeout(() => { hit.transcript = sampleTranscript(); broadcast('hit', { op: 'update', hit }); }, 1200);
    }
    broadcast('hit', { op: 'update', hit: openHit });
    return;
  }
  const ch = CHANNELS[Math.floor(Math.random() * CHANNELS.length)];
  openHit = { id: require('crypto').randomUUID(), start: iso(now()), end: iso(now()), durationSeconds: 0, system: SYSTEM,
    department: ch[0], channel: ch[1], frequency: '853.2125', tgid: ch[2], unitID: '12345', site: SITE };
  hits.unshift(openHit);
  if (hits.length > 5000) hits.pop();
  broadcast('hit', { op: 'insert', hit: openHit });
  log('received', 'GSI,<XML>,<ScannerInfo Mode="Trunk Scan" ...>');
}, 2500);
setInterval(() => { for (const c of clients) c.write(': ping\n\n'); }, 15000);

for (let i = 0; i < 30; i++) {
  const ch = CHANNELS[i % CHANNELS.length];
  hits.push({ id: 'seed-' + i, start: iso(now() - (i + 1) * 60e3), end: iso(now() - (i + 1) * 60e3 + 4000), durationSeconds: 4,
    system: SYSTEM, department: ch[0], channel: ch[1], frequency: '853.2125', tgid: ch[2], unitID: i % 2 ? '' : '777', site: SITE,
    clipURL: i % 3 === 0 ? hitClipURL() : undefined, transcript: i % 3 === 0 && i % 2 === 0 ? TRANSCRIPTS[i % TRANSCRIPTS.length] : undefined });
}
log('info', 'Mock server started');

server.listen(PORT, '127.0.0.1', () => console.log('Mock ScannerDeck on http://127.0.0.1:' + PORT + '/' + (LAN ? ' (code: ' + CODE + ')' : '')));
