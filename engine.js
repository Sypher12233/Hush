// Hush engine: all decisions live here (scenes, fades, schedule, app rules, breaks).
// The native side only carries out the actions this returns. Runs in JavaScriptCore and in Node.
var E = (function () {
  'use strict';

  var LOOK0 = { warm: 0, dim: 0, whites: 0, contrast: 0, tint: 'none', tintAmt: 50, gray: false };

  var TINTS = {
    none: [1, 1, 1], rose: [1, 0.72, 0.80], amber: [1, 0.86, 0.60],
    green: [0.72, 1, 0.78], teal: [0.66, 0.93, 1], lavender: [0.86, 0.80, 1]
  };

  function look(o) { var r = {}, k; for (k in LOOK0) r[k] = LOOK0[k]; for (k in (o || {})) if (k in LOOK0) r[k] = o[k]; return r; }

  // dark: true/false switches macOS appearance, null leaves it alone.
  var BUILTIN = [
    { id: 'clear', name: 'Clear', hint: 'No filter', look: look(), dark: null },
    { id: 'softday', name: 'Soft day', hint: 'Takes the edge off whites', look: look({ warm: 7, whites: 30, contrast: 6 }), dark: null },
    { id: 'paper', name: 'Paper', hint: 'Long reading', look: look({ warm: 18, whites: 38, contrast: 24 }), dark: null },
    { id: 'reflect', name: 'Reflections', hint: 'Lifts blacks so glare shows less', look: look({ warm: 5, whites: 25, contrast: 60 }), dark: null },
    { id: 'evening', name: 'Evening', hint: 'Warm and lower', look: look({ warm: 38, whites: 40, dim: 12, contrast: 8 }), dark: null },
    { id: 'night', name: 'Late night', hint: 'Very warm, dark mode', look: look({ warm: 64, whites: 45, dim: 30, contrast: 10 }), dark: true },
    { id: 'ember', name: 'Ember', hint: 'Deep red, almost no blue', look: look({ warm: 100, whites: 40, dim: 50 }), dark: true },
    { id: 'relief', name: 'Relief', hint: 'For when light hurts', look: look({ warm: 15, whites: 70, dim: 35, contrast: 24, tint: 'rose', tintAmt: 55 }), dark: true }
  ];

  var DEFAULTS = {
    v: 2, welcomed: false, on: true, sceneId: 'clear', look: look(), custom: [],   // nothing changes on screen before the welcome page is done
    method: 'gamma', excluded: [],
    focus: { mode: 'off', strength: 55, size: 35, level: 'scene', held: false },   // level: how bright the focus is (scene, normal, extra). held: hidden until Hush is switched back on
    auto: { on: false, sun: false, lat: 51.48, lon: 0, fade: 20,
      blocks: [{ id: 'day', scene: 'softday', at: 420 }, { id: 'evening', scene: 'evening', at: 1080 }, { id: 'night', scene: 'night', at: 1320 }] },
    rules: [], breaks: { on: false, every: 20, secs: 20 },
    gentleWake: true, pinned: false, mini: false, bright: 'mirror', keys: false, dock: true, guard: true,
    quotes: { on: true, every: 1, size: 'm', top: false, hold: false, goal: '', done: 0, log: {}, start: 0, seen: 0, order: [], pos: 0, since: 0, own: [], hidden: [] }
  };

  var S, cur, from, to, t0 = 0, dur = 0, animating = false;
  var env = { displays: [], apps: [], front: null, caps: {}, sys: {}, screens: [] };
  var acts = [], dirty = true, cardDirty = true, cardQuick = true, needSave = false;
  var ruleHit = null, base = null, lastBlock = null;
  var comparing = false, pauseUntil = 0, wakeT = 0;
  var workMs = 0, lastStep = 0, breakEnd = 0, lastOut = null, lastPush = 0, grayOut = false;
  var glow = { lift: 0, extra: 0 }, glowFrom = glow, glowTo = glow, glowT = 0, lastAround = '', lastK = 1;
  var WAKE_MS = 14000, GLOW_MS = 600, EXTRA = 1.6;

  var api = { now: function () { return Date.now(); } };

  function clamp(v, a, b) { v = +v; if (!(v === v)) v = a; return v < a ? a : v > b ? b : v; }
  function clone(o) { return JSON.parse(JSON.stringify(o)); }
  function act(a) { acts.push(a); }

  // ---------- colour ----------
  function kelvinRaw(k) {
    var t = k / 100;
    var g = 99.4708025861 * Math.log(t) - 161.1195681661;
    var b = t <= 19 ? 0 : 138.5177312231 * Math.log(t - 10) - 305.0447927307;
    return [255, clamp(g, 0, 255), clamp(b, 0, 255)];
  }
  var REF = kelvinRaw(6500);
  // Even steps in mired feel even to the eye; even steps in kelvin do not.
  function warmToK(w) { var a = 1e6 / 6500, b = 1e6 / 1200; return 1e6 / (a + (b - a) * clamp(w, 0, 100) / 100); }
  function warmRGB(w) { return kelvinRaw(warmToK(w)).map(function (v, i) { return Math.min(1, v / REF[i]); }); }
  function tintRGB(name, amt) { var c = TINTS[name] || TINTS.none, a = clamp(amt, 0, 100) / 100; return c.map(function (v) { return 1 - (1 - v) * a; }); }

  // numeric form, so any look can fade into any other
  function vec(l) {
    var t = tintRGB(l.tint, l.tintAmt);
    return { warm: +l.warm, dim: +l.dim, whites: +l.whites, contrast: +l.contrast, tr: t[0], tg: t[1], tb: t[2] };
  }
  function mix(a, b, p) { var r = {}, k; for (k in a) r[k] = a[k] + (b[k] - a[k]) * p; return r; }

  // Extra: raises dark and middle tones. White is already as bright as the screen's own setting allows.
  function boost(x, e) { var p = 1 + (EXTRA - 1) * e; return p * x / (1 + (p - 1) * x); }
  function curve(v, mul, e) {
    var w = v.whites / 100, c = v.contrast / 100, d = (1 - 0.85 * v.dim / 100) * mul;
    var cap = 1 - 0.45 * w, k = 0.55 - 0.25 * w, p = (1 - k) / (cap - k);
    var kr = warmRGB(v.warm), ch = [kr[0] * v.tr, kr[1] * v.tg, kr[2] * v.tb];
    function f(x) {
      if (e) x = boost(x, e);
      if (x > k) { var t = (x - k) / (1 - k); x = k + (cap - k) * (p * t / (1 + (p - 1) * t)); }
      return (x * (1 - 0.30 * c) + 0.12 * c) * d;
    }
    // never let the settings stack into an unreadable black screen
    var peak = f(1) * Math.max(ch[0], ch[1], ch[2]);
    var fix = peak < 0.12 ? 0.12 / peak : 1;
    return { f: f, ch: ch.map(function (x) { return x * fix; }) };
  }
  function white(v, mul) { var c = curve(v, mul === undefined ? 1 : mul), y = c.f(1); return c.ch.map(function (m) { return Math.min(1, y * m); }); }
  function neutral(v, mul) { return mul > 0.999 && v.warm < 0.05 && v.dim < 0.05 && v.whites < 0.05 && v.contrast < 0.05 && v.tr > 0.999 && v.tg > 0.999 && v.tb > 0.999; }
  // What the focus shows: the scene without its dimming and softer whites. Warmth, tint and contrast stay.
  function lifted(v, n) { var r = mix(v, v, 0); r.dim *= 1 - n; r.whites *= 1 - n; return r; }
  // Lifting works on the whole screen, so the surroundings are darkened by this much to stay as they were.
  function around(v, mul, g) { return Math.min(1, Math.max.apply(null, white(v, mul)) / Math.max.apply(null, white(lifted(v, g.lift), mul)) * 0.5 / boost(0.5, g.extra)); }
  function tables(v, mul, e) {
    var c = curve(v, mul, e), out = [[], [], []];
    for (var i = 0; i < 256; i++) { var y = c.f(i / 255); for (var j = 0; j < 3; j++) out[j].push(+Math.min(1, y * c.ch[j]).toFixed(5)); }
    return out;
  }
  function overlayFor(v, mul) {
    var T = white(v, mul), m = Math.min(T[0], T[1], T[2]), a = clamp(1 - m, 0, 0.85);
    if (a < 0.004) return null;
    return { r: clamp((T[0] - (1 - a)) / a, 0, 1), g: clamp((T[1] - (1 - a)) / a, 0, 1), b: clamp((T[2] - (1 - a)) / a, 0, 1), a: a };
  }
  function stats(l) {
    var T = white(vec(l)).map(function (x) { return Math.pow(x, 2.2); });
    return { light: Math.round(100 * (0.2126 * T[0] + 0.7152 * T[1] + 0.0722 * T[2])), blueCut: Math.round(100 * (1 - T[2])), kelvin: Math.round(warmToK(l.warm) / 50) * 50 };
  }
  function swatch(l) { return 'rgb(' + white(vec(l)).map(function (x) { return Math.round(x * 255); }).join(',') + ')'; }

  // ---------- target handling ----------
  function filtering() { return S.on && !comparing && !(pauseUntil && api.now() < pauseUntil); }
  function target() { return vec(filtering() ? S.look : LOOK0); }
  function go(ms) {
    from = clone(cur); to = target(); t0 = api.now(); dur = Math.max(0, ms); animating = true; dirty = true;
    var g = filtering() && !!S.look.gray;
    if (g !== grayOut) { grayOut = g; act({ op: 'gray', on: g }); }
  }
  function scenes() { return BUILTIN.concat(S.custom); }
  function scene(id) { var a = scenes(); for (var i = 0; i < a.length; i++) if (a[i].id === id) return a[i]; return null; }
  function applyScene(id, ms, keepOn) {
    var s = scene(id); if (!s) return false;
    S.sceneId = id; S.look = look(s.look);
    if (!keepOn) { S.on = true; pauseUntil = 0; dropFocus(); }
    if (filtering()) act({ op: 'dark', on: s.dark === null || s.dark === undefined ? null : !!s.dark });  // null hands back what a scene changed
    if (typeof s.bright === 'number' && filtering()) act({ op: 'bright', value: s.bright });
    needSave = true; go(ms); return true;
  }
  function redraw() { lastOut = null; lastPush = 0; }   // resend without cutting a running fade short
  function manual() { base = null; }  // a hand-made change outlives the app rule that was active

  // ---------- schedule ----------
  function sun(date, lat, lon) {   // sunrise equation; minutes after local midnight, or null in polar day/night
    var rad = Math.PI / 180;
    var noon = new Date(date.getFullYear(), date.getMonth(), date.getDate(), 12);
    var n = Math.round(noon.getTime() / 864e5 + 2440587.5 - 2451545.0 + 0.0008);
    var J = n - lon / 360, M = (357.5291 + 0.98560028 * J) % 360;
    var C = 1.9148 * Math.sin(M * rad) + 0.02 * Math.sin(2 * M * rad) + 0.0003 * Math.sin(3 * M * rad);
    var L = (M + C + 180 + 102.9372) % 360;
    var tr = 2451545.0 + J + 0.0053 * Math.sin(M * rad) - 0.0069 * Math.sin(2 * L * rad);
    var sd = Math.sin(L * rad) * Math.sin(23.44 * rad), cd = Math.cos(Math.asin(sd));
    var ch = (Math.sin(-0.833 * rad) - Math.sin(lat * rad) * sd) / (Math.cos(lat * rad) * cd);
    if (ch > 1 || ch < -1) return null;
    var h = Math.acos(ch) / rad / 360;
    function m(j) { var d = new Date((j - 2440587.5) * 864e5); return d.getHours() * 60 + d.getMinutes(); }
    return { rise: m(tr - h), set: m(tr + h) };
  }
  function blocks() {
    var a = S.auto, b = clone(a.blocks), s = a.sun ? sun(new Date(api.now()), a.lat, a.lon) : null;
    if (s) b.forEach(function (x) { if (x.id === 'day') x.at = s.rise; if (x.id === 'evening') x.at = s.set; });
    return b.sort(function (x, y) { return x.at - y.at; });
  }
  function blockNow() {
    var d = new Date(api.now()), m = d.getHours() * 60 + d.getMinutes(), b = blocks(), r = b[b.length - 1];
    b.forEach(function (x) { if (x.at <= m) r = x; }); return r;
  }
  function runSchedule(quick) {
    if (!S.auto.on) { lastBlock = null; return; }
    var b = blockNow(); if (!b || b.id === lastBlock) return;
    var first = lastBlock === null; lastBlock = b.id;
    if (base) { var s = scene(b.scene); if (s) base = { sceneId: s.id, look: look(s.look) }; return; }
    applyScene(b.scene, quick || first ? 2500 : S.auto.fade * 60000, true);
  }

  // ---------- app rules ----------
  function checkRules() {
    var f = env.front, hit = null;
    if (f) S.rules.forEach(function (r) { if (r.bundle === f.bundle) hit = r; });
    var id = hit ? hit.bundle : null;
    if (id === ruleHit) return;
    ruleHit = id; dirty = true;
    if (hit) { if (!base) base = { sceneId: S.sceneId, look: look(S.look) }; applyScene(hit.scene, 900, true); }
    else if (base) { S.sceneId = base.sceneId; S.look = look(base.look); base = null; needSave = true; go(900); }
  }

  // ---------- quotes and hours ----------
  function lib() { return typeof QUOTES !== 'undefined' ? QUOTES : []; }
  // your own quotes borrow a look from the collection
  function dress(o, i) { var L = lib(), m = L[(i * 5 + 4) % L.length], r = clone(m); r.id = o.id; r.t = o.t; r.a = o.a || ''; r.s = ''; return r; }
  function allQuotes() {
    var Q = S.quotes, a = lib().concat(Q.own.map(dress)), v = a.filter(function (q) { return Q.hidden.indexOf(q.id) < 0; });
    return v.length ? v : a;
  }
  function shuffle(a, seed) {
    for (var i = a.length - 1; i > 0; i--) { seed = (seed * 1103515245 + 12345) & 0x7fffffff; var j = seed % (i + 1), t = a[i]; a[i] = a[j]; a[j] = t; }
    return a;
  }
  function quoteNow() {
    var Q = S.quotes, all = allQuotes(), by = {}; all.forEach(function (q) { by[q.id] = q; });
    var o = Q.order.filter(function (id) { return by[id]; });
    if (o.length !== Q.order.length) { var at = Q.order.slice(0, Q.pos).filter(function (id) { return by[id]; }).length; Q.order = o; Q.pos = Math.min(at, Math.max(0, o.length - 1)); }
    all.forEach(function (q) { if (Q.order.indexOf(q.id) < 0) Q.order.push(q.id); });
    return by[Q.order[Q.pos]] || all[0];
  }
  function turn(by, quick) {
    var Q = S.quotes; quoteNow(); var n = Q.order.length, last = Q.order[Q.pos];
    Q.pos += by;
    if (Q.pos >= n) { Q.order = shuffle(Q.order.slice(), Math.floor(api.now() / 1000) & 0xffffff); if (n > 1 && Q.order[0] === last) Q.order.push(Q.order.shift()); Q.pos = 0; }
    if (Q.pos < 0) Q.pos = n - 1;
    Q.since = api.now(); cardQuick = quick; cardDirty = needSave = dirty = true;
  }
  function dayKey(ms) { var d = new Date(ms); return d.getFullYear() + '-' + ('0' + (d.getMonth() + 1)).slice(-2) + '-' + ('0' + d.getDate()).slice(-2); }
  function addHours(h) {
    var Q = S.quotes, k = dayKey(api.now()), d = Math.max(-Q.done, h);
    Q.done = Math.round((Q.done + d) * 1000) / 1000; Q.log[k] = Math.round(Math.max(0, (Q.log[k] || 0) + d) * 1000) / 1000;
    Object.keys(Q.log).sort().slice(0, -60).forEach(function (x) { delete Q.log[x]; });
    cardDirty = needSave = dirty = true;
  }
  function pace() {   // average over the last 28 days, or since the first logged day if that is more recent
    var Q = S.quotes, now = api.now(), sum = 0, first = 0, i;
    for (i = 0; i < 28; i++) { var h = Q.log[dayKey(now - i * 864e5)]; if (h) { sum += h; first = i; } }
    if (!sum) return null; var week = sum / Math.max(7, first + 1) * 7;
    return { week: Math.round(week * 10) / 10, year: new Date(now + Math.max(0, 10000 - Q.done) / week * 7 * 864e5).getFullYear(), today: Math.round((Q.log[dayKey(now)] || 0) * 10) / 10 };
  }
  function sessionMin(now) { return S.quotes.start ? Math.floor((now - S.quotes.start) / 60000) : 0; }
  function cardView(now) {
    var q = clone(quoteNow()), Q = S.quotes, r = { q: q, quick: cardQuick, goal: Q.goal, done: Q.done, session: Q.start ? Math.max(1, sessionMin(now)) : 0 };
    cardQuick = false; return r;
  }
  function sendCard() { act({ op: 'card', on: S.quotes.on && S.welcomed, size: S.quotes.size, top: S.quotes.top }); }
  function endSession(now) { var Q = S.quotes, h = Math.min(12, (now - Q.start) / 36e5); Q.start = 0; if (h > 1 / 60) addHours(h); cardDirty = needSave = dirty = true; }

  // ---------- output ----------
  function wakeMul(now) {
    if (!wakeT) return 1;
    var p = (now - wakeT) / WAKE_MS; if (p >= 1) { wakeT = 0; return 1; }
    p = clamp(p, 0, 1); return 0.35 + 0.65 * p * p * (3 - 2 * p);
  }
  function focusMode() { return S.focus.held ? 'off' : S.focus.mode; }
  function runGlow(now) {   // true while the focus is changing brightness
    var f = S.focus, shown = focusMode() !== 'off', on = shown && filtering(), lift = shown && f.level !== 'scene' ? 1 : 0, extra = on && f.level === 'extra' && S.method === 'gamma' ? 1 : 0;
    if (lift !== glowTo.lift || extra !== glowTo.extra) { glowFrom = glow; glowTo = { lift: lift, extra: extra }; glowT = now; }
    if (glow === glowTo) return false;
    var p = clamp((now - glowT) / GLOW_MS, 0, 1);
    glow = p >= 1 ? glowTo : mix(glowFrom, glowTo, p * p * (3 - 2 * p));
    return true;
  }
  function emit(now) {
    var mul = wakeMul(now), ids = env.displays.filter(function (d) { return S.excluded.indexOf(d.name) < 0; }).map(function (d) { return d.id; });
    var k = +around(cur, mul, glow).toFixed(4), key = k + ':' + ids, darker = k < lastK, send = key !== lastAround;
    function sendAround() { if (send) act({ op: 'around', ids: ids, k: k }); }
    lastAround = key; lastK = k;
    if (darker) sendAround();         // always darken first, so nothing flashes
    paint(now, lifted(cur, glow.lift), mul, ids);
    if (!darker) sendAround();
  }
  function paint(now, v, mul, ids) {
    if (neutral(v, mul) && !glow.extra) { if (lastOut !== 'none') { act({ op: 'restore' }); lastOut = 'none'; } return; }
    if (S.method === 'overlay') {
      act({ op: 'overlay', ids: ids, color: overlayFor(v, mul), reset: lastOut !== 'overlay' }); lastOut = 'overlay';
    } else {
      var t = tables(v, mul, glow.extra); act({ op: 'gamma', ids: ids, r: t[0], g: t[1], b: t[2], reset: lastOut !== 'gamma' }); lastOut = 'gamma';
    }
    lastPush = now;
  }
  // Match mode: every screen follows the Mac's own display. Without one (lid closed) they simply move together.
  function follow() {
    if (S.bright !== 'mirror' || !S.welcomed) return;
    var src = null; env.screens.forEach(function (s) { if (s.kind === 'apple' && typeof s.bright === 'number' && (!src || s.builtin && !src.builtin)) src = s; });
    if (src) env.screens.forEach(function (s) { if (s !== src && typeof s.bright === 'number' && Math.abs(s.bright - src.bright) > 0.75) { s.bright = src.bright; act({ op: 'screen', key: s.key, ctl: 'bright', value: src.bright }); } });
  }
  function sendPrefs(ask) { act({ op: 'prefs', bright: S.welcomed ? S.bright : 'off', keys: S.keys, dock: S.dock, guard: S.guard, ask: !!ask }); }
  function sendFocus() {
    if (focusMode() === 'off' && (glow.lift || glow.extra)) { glow = glowTo = { lift: 0, extra: 0 }; emit(api.now()); }   // back to the scene before the dark surroundings go
    act({ op: 'focus', mode: focusMode(), strength: S.focus.strength / 100, size: S.focus.size / 100 });
  }
  function hold(v) { if (S.focus.held !== v && (!v || S.focus.mode !== 'off')) { S.focus.held = v; sendFocus(); needSave = dirty = true; } }
  function dropFocus() { if (S.focus.held) { S.focus.held = false; S.focus.mode = 'off'; } }   // a look picked while it was hidden: do not bring the darkness back
  function startBreak(now) { breakEnd = now + S.breaks.secs * 1000; workMs = 0; dirty = true; act({ op: 'break', secs: S.breaks.secs }); }

  // ---------- commands ----------
  var C = {
    look: function (a) {
      for (var k in a) if (k in LOOK0) S.look[k] = (k === 'tint') ? (TINTS[a[k]] ? a[k] : 'none') : (k === 'gray') ? !!a[k] : clamp(a[k], 0, 100);
      S.sceneId = null; S.on = true; pauseUntil = 0; dropFocus(); manual(); needSave = true; go(140);
    },
    nudge: function (a) { var o = {}; o[a.key] = clamp(S.look[a.key] + a.by, 0, 100); C.look(o); },
    scene: function (a) { manual(); applyScene(a.id, a.id === 'relief' ? 350 : 1100); },
    on: function (a) { S.on = a.value === undefined ? !(filtering() || focusMode() !== 'off') : !!a.value; pauseUntil = 0; hold(!S.on); needSave = true; go(S.on ? 700 : 1800); },
    pause: function (a) { pauseUntil = api.now() + clamp(a.min, 1, 600) * 60000; hold(true); go(1800); },
    compare: function (a) { if (comparing === !!a.value) return; comparing = !!a.value; go(450); },
    saveScene: function (a) {
      var n = String(a.name || '').trim().slice(0, 24); if (!n) return;
      var id = 'c' + api.now().toString(36) + S.custom.length;
      S.custom.push({ id: id, name: n, hint: 'Your scene', look: look(S.look), dark: a.dark === undefined ? null : a.dark, bright: a.bright === undefined ? null : a.bright });
      S.sceneId = id; needSave = dirty = true;
    },
    deleteScene: function (a) {
      S.custom = S.custom.filter(function (s) { return s.id !== a.id; });
      if (S.sceneId === a.id) S.sceneId = null;
      S.rules = S.rules.filter(function (r) { return r.scene !== a.id; });
      S.auto.blocks.forEach(function (b, i) { if (b.scene === a.id) b.scene = DEFAULTS.auto.blocks[i].scene; });
      needSave = dirty = true;
    },
    focus: function (a) {
      if (a.cycle) { var m = ['off', 'band', 'spot', 'window']; S.focus.mode = m[(m.indexOf(focusMode()) + 1) % 4]; S.focus.held = false; }
      if (a.mode) { S.focus.mode = a.mode; S.focus.held = false; }
      if (a.by && focusMode() !== 'off') a.strength = S.focus.strength + a.by;
      if (a.strength !== undefined) S.focus.strength = clamp(a.strength, 10, 95);
      if (a.size !== undefined) S.focus.size = clamp(a.size, 5, 100);
      if (/^(scene|normal|extra)$/.test(a.level || '')) S.focus.level = a.level;
      sendFocus(); needSave = dirty = true;
    },
    auto: function (a) {
      ['on', 'sun'].forEach(function (k) { if (a[k] !== undefined) S.auto[k] = !!a[k]; });
      if (a.lat !== undefined) S.auto.lat = clamp(a.lat, -90, 90);
      if (a.lon !== undefined) S.auto.lon = clamp(a.lon, -180, 180);
      if (a.fade !== undefined) S.auto.fade = clamp(a.fade, 0, 120);
      if (a.block) S.auto.blocks.forEach(function (b) { if (b.id === a.block) { if (a.scene && scene(a.scene)) b.scene = a.scene; if (a.at !== undefined) b.at = clamp(a.at, 0, 1439); } });
      if (S.auto.on && a.fade === undefined) lastBlock = null;
      needSave = dirty = true; runSchedule(true);
    },
    rule: function (a) {
      S.rules = S.rules.filter(function (r) { return r.bundle !== a.bundle; });
      if (a.scene && scene(a.scene)) S.rules.push({ bundle: a.bundle, name: a.name || a.bundle, scene: a.scene });
      if (ruleHit === a.bundle && a.scene) ruleHit = null;
      needSave = dirty = true; checkRules();
    },
    breaks: function (a) {
      if (a.on !== undefined) { S.breaks.on = !!a.on; workMs = 0; }
      if (a.every !== undefined) S.breaks.every = clamp(a.every, 5, 120);
      if (a.secs !== undefined) S.breaks.secs = clamp(a.secs, 10, 600);
      needSave = dirty = true;
    },
    breakNow: function () { startBreak(api.now()); },
    breakDone: function () { breakEnd = 0; workMs = 0; dirty = true; },
    exclude: function (a) { S.excluded = S.excluded.filter(function (n) { return n !== a.name; }); if (a.value) S.excluded.push(a.name); redraw(); needSave = dirty = true; },
    method: function (a) { S.method = a.value === 'overlay' ? 'overlay' : 'gamma'; act({ op: 'restore' }); redraw(); needSave = dirty = true; },
    set: function (a) { ['gentleWake', 'pinned', 'mini'].forEach(function (k) { if (a[k] !== undefined) S[k] = !!a[k]; }); needSave = dirty = true; act({ op: 'panel', pinned: S.pinned, mini: S.mini }); },
    prefs: function (a) { ['keys', 'dock', 'guard'].forEach(function (k) { if (a[k] !== undefined) S[k] = !!a[k]; });
      if (/^(mirror|single|off)$/.test(a.bright || '')) S.bright = a.bright;
      needSave = dirty = true; sendPrefs(a.keys === true || a.bright === 'single'); follow(); },
    screen: function (a) {   // key '*' moves every screen to the same level
      var v = clamp(a.value, 0, 100); if (S.bright === 'mirror' && S.welcomed && a.ctl === 'bright') a.key = '*';
      env.screens.forEach(function (s) { if ((a.key === '*' || s.key === a.key) && typeof s[a.ctl] === 'number') { s[a.ctl] = v; act({ op: 'screen', key: s.key, ctl: a.ctl, value: v }); } });
      dirty = true;
    },
    welcome: function (a) {   // the choices made on the welcome page, applied together
      S.welcomed = true; S.bright = a.match ? 'mirror' : S.bright === 'mirror' ? 'off' : S.bright; S.quotes.on = !!a.card; S.quotes.since = api.now();
      if (a.scene && a.scene !== S.sceneId) C.scene({ id: a.scene });
      needSave = dirty = cardDirty = true; sendPrefs(false); sendCard(); follow();
    },
    rescan: function () { act({ op: 'rescan' }); },
    redraw: function () { redraw(); },
    // facts coming from the native side
    screens: function (a) { env.screens = a.list; dirty = true; follow(); },
    displays: function (a) { env.displays = a.list; redraw(); dirty = true; sendFocus(); },
    apps: function (a) { env.apps = a.list; dirty = true; },
    front: function (a) { env.front = a; checkRules(); },
    sys: function (a) { for (var k in a) env.sys[k] = a[k]; dirty = true; },
    caps: function (a) { env.caps = a; dirty = true; },
    wake: function () { workMs = 0; redraw(); if (S.gentleWake) wakeT = api.now(); },
    system: function (a) { act({ op: 'system', key: a.key, value: a.value }); if (a.key in env.sys) env.sys[a.key] = a.value; dirty = true; },
    quote: function (a) {
      var Q = S.quotes;
      ['on', 'top', 'hold'].forEach(function (k) { if (a[k] !== undefined) Q[k] = !!a[k]; });
      if (a.every !== undefined) Q.every = clamp(a.every, 1, 24);
      if (/^[sml]$/.test(a.size || '')) Q.size = a.size;
      if (a.goal !== undefined) Q.goal = String(a.goal).trim().slice(0, 80);
      if (a.hold === false) Q.since = api.now();
      sendCard(); cardDirty = needSave = dirty = true;
    },
    quoteNext: function () { turn(1, true); },
    quotePrev: function () { turn(-1, true); },
    quoteHide: function () { var q = quoteNow(), Q = S.quotes; if (allQuotes().length < 2) return; turn(1, true); if (/^own/.test(q.id)) Q.own = Q.own.filter(function (o) { return o.id !== q.id; }); else Q.hidden.push(q.id); quoteNow(); },
    quoteRestore: function () { S.quotes.hidden = []; needSave = dirty = true; },
    quoteAdd: function (a) {
      var t = String(a.t || '').trim().slice(0, 220), Q = S.quotes; if (!t) return;
      var id = 'own' + api.now().toString(36) + Q.own.length; quoteNow(); Q.own.push({ id: id, t: t, a: String(a.a || '').trim().slice(0, 60) });
      Q.order.splice(Q.pos + 1, 0, id); turn(1, true);
    },
    hours: function (a) { if (a.by !== undefined) addHours(clamp(a.by, -24, 24)); else if (a.total !== undefined) { S.quotes.done = clamp(a.total, 0, 100000); cardDirty = needSave = dirty = true; } },
    session: function () { var now = api.now(); if (S.quotes.start) endSession(now); else { S.quotes.start = S.quotes.seen = now; cardDirty = needSave = dirty = true; } },
    cardRefresh: function () { cardQuick = cardDirty = true; },
    quit: function () { comparing = true; go(1500); act({ op: 'quit' }); },
    refresh: function () { dirty = true; }
  };

  function view(now) {
    var show = look(S.look);
    return {
      on: filtering(), paused: pauseUntil && now < pauseUntil ? Math.ceil((pauseUntil - now) / 60000) : 0,
      sceneId: S.sceneId, look: show, stats: stats(show), swatch: swatch(show),
      scenes: scenes().map(function (s) { return { id: s.id, name: s.name, hint: s.hint, swatch: swatch(look(s.look)), custom: s.id.charAt(0) === 'c' && s.id !== 'clear' }; }),
      focus: { mode: focusMode(), strength: S.focus.strength, size: S.focus.size, level: S.focus.level }, auto: S.auto, blocks: blocks(), blockNow: S.auto.on ? blockNow().id : null, rules: S.rules, ruleHit: base ? ruleHit : null,
      breaks: S.breaks, breakIn: S.breaks.on ? Math.max(1, Math.ceil((S.breaks.every * 60000 - workMs) / 60000)) : null,
      quotes: { on: S.quotes.on, every: S.quotes.every, size: S.quotes.size, top: S.quotes.top, hold: S.quotes.hold, goal: S.quotes.goal, done: S.quotes.done, hidden: S.quotes.hidden.length, total: allQuotes().length, t: quoteNow().t, a: quoteNow().a, pace: pace(), session: S.quotes.start ? Math.max(1, sessionMin(now)) : 0 },
      method: S.method, excluded: S.excluded, gentleWake: S.gentleWake, pinned: S.pinned, mini: S.mini,
      welcomed: S.welcomed, screens: env.screens, bright: S.bright, keys: S.keys, dock: S.dock, guard: S.guard,
      displays: env.displays, apps: env.apps, front: env.front, caps: env.caps, sys: env.sys
    };
  }

  api.init = function (saved) {
    var d = clone(DEFAULTS), o = null;
    try { o = saved ? JSON.parse(saved) : null; } catch (e) { o = null; }
    if (o && typeof o === 'object') {
      for (var k in d) {
        if (o[k] === undefined || o[k] === null && k !== 'sceneId') continue;
        if (Array.isArray(d[k])) { if (Array.isArray(o[k])) d[k] = o[k]; }
        else if (typeof d[k] === 'object') { for (var j in d[k]) if (o[k][j] !== undefined) d[k][j] = o[k][j]; }
        else d[k] = o[k];
      }
    }
    if (o && typeof o === 'object' && !Array.isArray(o)) {
      if (o.welcomed === undefined) d.welcomed = true;                       // was here before the welcome page existed
      if (!(o.v >= 2)) { if (d.quotes.every === 4) d.quotes.every = 1; d.v = 2; }   // the old default was four hours
    }
    S = d; S.look = look(S.look); if (S.on) S.focus.held = false;
    if (!Array.isArray(S.auto.blocks) || S.auto.blocks.length !== 3) S.auto.blocks = clone(DEFAULTS.auto.blocks);
    acts = []; cur = vec(LOOK0); ruleHit = base = lastBlock = lastOut = null; grayOut = comparing = false; pauseUntil = wakeT = workMs = breakEnd = 0; lastStep = 0; glow = glowFrom = glowTo = { lift: 0, extra: 0 }; lastAround = ''; lastK = 1;
    go(1500); sendPrefs(S.keys); act({ op: 'panel', pinned: S.pinned, mini: S.mini });
    ['order', 'own', 'hidden'].forEach(function (k) { if (!Array.isArray(S.quotes[k])) S.quotes[k] = []; });
    if (!S.quotes.log || typeof S.quotes.log !== 'object') S.quotes.log = {};
    if (!S.quotes.order.length && lib().length) S.quotes.order = [lib()[0].id].concat(shuffle(lib().slice(1).map(function (q) { return q.id; }), Math.floor(api.now() / 1000) & 0xffffff));
    if (!S.quotes.since) S.quotes.since = api.now();
    if (S.quotes.start) S.quotes.start = S.quotes.seen > S.quotes.start ? S.quotes.start + api.now() - S.quotes.seen : 0;
    cardDirty = cardQuick = true; if (lib().length) sendCard();
  };
  api.cmd = function (name, json) { if (C.hasOwnProperty(name)) C[name](json ? JSON.parse(json) : {}); };

  api.step = function (idle) {
    var now = api.now(), dt = lastStep ? now - lastStep : 0; lastStep = now;
    if (pauseUntil && now >= pauseUntil) { pauseUntil = 0; hold(false); go(4000); }
    runSchedule(false);

    if (breakEnd && now >= breakEnd) { breakEnd = 0; workMs = 0; dirty = true; }
    if (S.breaks.on && !breakEnd) {
      var before = Math.ceil(workMs / 60000);
      if (idle > 120 || dt > 60000) workMs = 0; else workMs += dt;   // being away already counts as a rest
      if (Math.ceil(workMs / 60000) !== before) dirty = true;
      if (workMs >= S.breaks.every * 60000) startBreak(now);
    }

    if (lib().length) {
      var Q = S.quotes;
      if (!Q.hold && now - Q.since >= Q.every * 36e5) turn(1, false);
      if (Q.start && dt > 120000) Q.start += dt;   // the Mac was asleep, so that time does not count
      if (Q.start && Math.floor((now - Q.start) / 60000) !== Math.floor((now - dt - Q.start) / 60000)) { Q.seen = now; cardDirty = needSave = dirty = true; if (now - Q.start >= 12 * 36e5) endSession(now); }
    }

    var waking = !!wakeT, glowing = runGlow(now);
    if (animating) {
      var p = dur ? clamp((now - t0) / dur, 0, 1) : 1;
      cur = mix(from, to, p * p * (3 - 2 * p));
      if (p >= 1) { cur = to; animating = false; }
      emit(now);
    } else if (waking || glowing) emit(now);
    else if (lastOut !== 'none' && now - lastPush > 8000) emit(now);  // macOS sometimes resets the table by itself

    if (needSave) { act({ op: 'save', json: JSON.stringify(S) }); needSave = false; }
    var r = { actions: acts, next: (animating && dur <= 20000) || wakeT || glow !== glowTo ? 33 : 1000 };
    if (cardDirty && lib().length) { r.card = cardView(now); cardDirty = false; }
    if (dirty) { r.view = view(now); dirty = false; }
    acts = []; return JSON.stringify(r);
  };

  function same(a, b) { return a.every(function (n, i) { return Math.abs(n - b[i]) <= 6; }); }
  // What a window was knowingly dropped on (or right beside). Those stop pushing it away.
  api.touching = function (json) {
    var q = JSON.parse(json), r = q.r, G = 12;
    return JSON.stringify(q.avoid.filter(function (a) { return r[0] < a[0] + a[2] + G && r[0] + r[2] + G > a[0] && r[1] < a[1] + a[3] + G && r[1] + r[3] + G > a[1]; }));
  };
  // A window was let go. It always steps off a widget, unless force is set (the Option key was held).
  api.drop = function (json) {
    var q = JSON.parse(json), n = q.avoid; q.allow = [];
    if (!q.force) return JSON.stringify({ to: JSON.parse(api.fit(JSON.stringify(q))), allow: [] });
    q.avoid = []; var want = JSON.parse(api.fit(JSON.stringify(q)));
    return JSON.stringify({ to: want, allow: JSON.parse(api.touching(JSON.stringify({ r: want, avoid: n }))) });
  };
  // Nearest free place for a window. All rectangles are [x, y, w, h]; spot is a fraction of the free space.
  // It moves aside first and only shrinks when there is no room. With no room at all it stays at the chosen spot.
  api.fit = function (json) {
    var q = JSON.parse(json), v = q.v, G = 12, w = Math.min(q.w, v[2]), h = q.h * w / q.w, first = null;
    if (h > v[3]) { w *= v[3] / h; h = v[3]; }
    var A = q.avoid.filter(function (a) { return !(q.allow || []).some(function (b) { return same(a, b); }); }).filter(function (a) { return a[0] < v[0] + v[2] && a[0] + a[2] > v[0] && a[1] < v[1] + v[3] && a[1] + a[3] > v[1]; });
    function inside(x, y) { return x >= v[0] - 0.5 && y >= v[1] - 0.5 && x + w <= v[0] + v[2] + 0.5 && y + h <= v[1] + v[3] + 0.5; }
    function free(x, y) { return A.every(function (a) { return x + w + G <= a[0] + 0.5 || x >= a[0] + a[2] + G - 0.5 || y + h + G <= a[1] + 0.5 || y >= a[1] + a[3] + G - 0.5; }); }
    for (;;) {
      var X = v[0] + (v[2] - w) * clamp(q.spot[0], 0, 1), Y = v[1] + (v[3] - h) * clamp(q.spot[1], 0, 1);
      if (!first) first = [X, Y, w, h];
      var xs = [X, v[0] + G, v[0] + v[2] - w - G], ys = [Y, v[1] + G, v[1] + v[3] - h - G], best = null, bd = Infinity;
      A.forEach(function (a) { xs.push(a[0] + a[2] + G, a[0] - w - G); ys.push(a[1] + a[3] + G, a[1] - h - G); });
      xs.forEach(function (x) { ys.forEach(function (y) { var d = (x - X) * (x - X) + (y - Y) * (y - Y); if (d < bd && inside(x, y) && free(x, y)) { bd = d; best = [x, y, w, h]; } }); });
      if (best) return JSON.stringify(best.map(Math.round));
      if (w <= q.min) return JSON.stringify(first.map(Math.round));
      var n = Math.max(q.min, w * 0.9); h *= n / w; w = n;
    }
  };

  api._ = { lifted: lifted, around: around, white: white, vec: vec, tables: tables, sun: sun, look: look, stats: stats, overlayFor: overlayFor, state: function () { return S; }, cur: function () { return cur; }, BUILTIN: BUILTIN };
  return api;
})();
if (typeof module !== 'undefined') module.exports = E;
