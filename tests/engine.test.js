process.env.TZ = 'Europe/London';
global.QUOTES = require('../quotes.js');
const E = require('../engine.js'), A = require('assert'), I = E._;
let T = new Date(2026, 11, 23, 14, 0).getTime(); E.now = () => T;
const USED = JSON.stringify({ v: 2, welcomed: true, sceneId: 'softday', look: I.BUILTIN[1].look, quotes: { every: 4 } });   // someone already set up
const cmd = (n, a) => E.cmd(n, a ? JSON.stringify(a) : ''), step = (ms = 33, idle = 0) => { T += ms; return JSON.parse(E.step(idle)); };
const run = (ms, d = 100) => { let r = []; for (let i = 0; i < ms; i += d) r.push(...step(d).actions); return r; };
const D = { list: [{ id: 1, name: 'Built-in', builtin: true }, { id: 2, name: 'Dell' }] };

// curves: monotone, in range, never unreadable, for a wide sweep incl. extremes
let n = 0;
for (const warm of [0, 50, 100]) for (const dim of [0, 50, 100]) for (const whites of [0, 50, 100]) for (const contrast of [0, 50, 100]) for (const tint of ['none', 'rose', 'green', 'teal']) {
  const v = I.vec(I.look({ warm, dim, whites, contrast, tint, tintAmt: 100 }));
  for (const mul of [1, .35]) { const t = I.tables(v, mul); for (const c of t) for (let i = 0; i < 256; i++) { A(c[i] >= 0 && c[i] <= 1); if (i) A(c[i] >= c[i - 1]); }
    A(Math.max(t[0][255], t[1][255], t[2][255]) >= .119); n++; }
}
const id = I.tables(I.vec(I.look()), 1); id.forEach(c => c.forEach((y, i) => A(Math.abs(y - i / 255) < 1e-3)));
console.log('curves ok', n);
const s = I.sun(new Date(T), 51.48, 0), j = I.sun(new Date(2026, 5, 21), 51.48, 0); const f = m => (m / 60 | 0) + ':' + String(m % 60).padStart(2, '0');
console.log('Greenwich 23 Dec', f(s.rise), f(s.set), '| 21 Jun', f(j.rise), f(j.set)); A(I.sun(new Date(T), 80, 0) === null);

E.init(USED); cmd('displays', D); let r = run(2500); A(r.some(a => a.op == 'gamma' && a.ids.length == 2));
cmd('scene', { id: 'relief' }); r = run(600); A(r.some(a => a.op == 'dark' && a.on)); A(r.some(a => a.op == 'save')); A.equal(I.cur().dim, 35);
// off fades to neutral then restores
cmd('on', { value: false }); r = run(2000); A(r.some(a => a.op == 'restore')); A.equal(I.cur().dim, 0);
cmd('on'); run(1000); A.equal(I.cur().dim, 35);
cmd('compare', { value: true }); run(600); A.equal(I.cur().dim, 0); cmd('compare', { value: false }); run(600); A.equal(I.cur().dim, 35);
cmd('pause', { min: 1 }); run(3000); A.equal(I.cur().dim, 0); run(65000, 1000); A.equal(I.cur().dim, 35);
// app rules swap and come back
cmd('rule', { bundle: 'x.photo', name: 'Photo', scene: 'clear' }); cmd('front', { bundle: 'x.photo', name: 'Photo' }); run(1200); A.equal(I.cur().dim, 0);
cmd('front', { bundle: 'y', name: 'Y' }); run(1200); A.equal(I.cur().dim, 35); A.equal(I.state().sceneId, 'relief');
// manual change inside a rule survives leaving
cmd('front', { bundle: 'x.photo' }); run(1200); cmd('look', { dim: 20 }); run(300); cmd('front', { bundle: 'y' }); run(1200); A.equal(I.cur().dim, 20);
// schedule: 14:0x is day; crossing 18:00 starts the evening fade; manual change holds
cmd('auto', { on: true }); run(3000); A.equal(I.state().sceneId, 'softday');
T = new Date(2026, 11, 23, 17, 59, 30).getTime(); run(60000, 1000); A.equal(I.state().sceneId, 'evening'); const w = I.cur().warm; A(w < 20); run(21 * 60000, 1000); A.equal(I.cur().warm, 38);
cmd('scene', { id: 'paper' }); run(60000, 1000); A.equal(I.state().sceneId, 'paper');
T = new Date(2026, 11, 24, 2, 0).getTime(); run(2000, 1000); A.equal(I.state().sceneId, 'night');
// breaks
cmd('breaks', { on: true, every: 5, secs: 20 }); r = run(5 * 60000 + 2000, 1000); A.equal(r.filter(a => a.op == 'break').length, 1); cmd('breakDone');
for (let i = 0; i < 400; i++) A(!step(1000, 200).actions.some(a => a.op == 'break')); // idle = no break
// gentle wake
cmd('scene', { id: 'clear' }); run(1500); cmd('wake'); r = step(); A.equal(r.next, 33); const g = r.actions.find(a => a.op == 'gamma'); A(g.r[255] < .4); r = run(15000); A(r.some(a => a.op == 'restore'));
// overlay method, exclusion, persistence, bad save
cmd('scene', { id: 'ember' }); run(1500); cmd('method', { value: 'overlay' }); r = step(); A(r.actions.some(a => a.op == 'overlay' && a.color.a > .5));
cmd('exclude', { name: 'Dell', value: true }); r = step(); A.deepEqual(r.actions.find(a => a.op == 'overlay').ids, [1]);
cmd('saveScene', { name: 'Mine' }); r = step(); const sv = r.actions.find(a => a.op == 'save').json; E.init(sv); A.equal(I.state().custom.length, 1); const cid = I.state().custom[0].id;
cmd('auto', { block: 'day', scene: cid }); cmd('deleteScene', { id: cid }); A.equal(I.state().auto.blocks[0].scene, 'softday');
for (const bad of ['{', '5', '[]', '{"look":5,"custom":3,"auto":{"blocks":1}}', '{"auto":null}']) { E.init(bad); step(); }
A(r = JSON.parse(E.step(0))); cmd('nope'); cmd('look', { warm: 'x', tint: 'zz' }); step();
for (const b of I.BUILTIN) console.log(b.name.padEnd(12), JSON.stringify(I.stats(b.look)), I.white(I.vec(b.look)).map(x => Math.round(x * 255)).join(','));
// quotes: hold for hours, no repeats in a cycle, survive restarts, hide, own quotes
E.init(USED); let q0 = step().card.q.id; A.equal(q0, 'karpathy');
let seen = new Set([q0]), cards = 0; for (let i = 0; i < 239; i++) { const c = step(60000).card; if (c) cards++; } A.equal(cards, 0);
for (let k = 0; k < 22; k++) for (let i = 0; i < 241; i++) { const c = step(60000).card; if (c) { A(!seen.has(c.q.id), 'repeat ' + c.q.id); A.equal(c.quick, false); seen.add(c.q.id); } }
A.equal(seen.size, 24); console.log('distinct in one cycle', seen.size);
r = []; for (let i = 0; i < 500; i++) r.push(...step(60000).actions); const s2 = r.filter(a => a.op == 'save').pop().json; const before = JSON.parse(s2).quotes; E.init(s2); A.equal(step().card.q.id, before.order[before.pos]);
cmd('quoteNext'); const a1 = step().card.q.id; cmd('quotePrev'); A.notEqual(step().card.q.id, a1); cmd('quoteNext'); A.equal(step().card.q.id, a1);
cmd('quoteHide'); A.notEqual(step().card.q.id, a1); for (let i = 0; i < 60; i++) { cmd('quoteNext'); A.notEqual(step().card.q.id, a1); }
cmd('quoteAdd', { t: 'Mine <b>', a: 'Me' }); r = step().card; A.equal(r.q.t, 'Mine <b>'); A(r.q.f && r.q.bg); cmd('quoteHide'); step(); A.equal(I.state().quotes.own.length, 0);
cmd('session'); let cc = 0; for (let i = 0; i < 90; i++) if (step(60000).card) cc++; A(cc >= 89); cmd('session'); r = step().card; A(Math.abs(r.done - 1.5) < .01, r.done); A.equal(r.session, 0);
cmd('hours', { by: -5 }); A.equal(step().card.done, 0); cmd('hours', { total: 100 }); cmd('hours', { by: 7 }); r = step(); A.equal(r.card.done, 107); A.equal(r.view.quotes.pace.week, 7); console.log('pace', JSON.stringify(r.view.quotes.pace));
cmd('quote', { hold: true }); step(); for (let i = 0; i < 30; i++) A(!step(3600000).card);
cmd('session'); step(); let done0 = I.state().quotes.done; for (let i = 0; i < 780; i++) step(60000); A.equal(I.state().quotes.start, 0); A(I.state().quotes.done - done0 <= 12.01);
// a session ignores sleep and time while Hush was closed
E.init(USED); step(); cmd('session'); run(600000, 60000); step(5 * 3600000); run(600000, 60000); r = []; for (let i = 0; i < 3; i++) r.push(...step(60000).actions); const s3 = r.filter(a => a.op == 'save').pop().json; T += 8 * 3600000; E.init(s3); step(); cmd('session'); step(); A(Math.abs(I.state().quotes.done - 23 / 60) < .05, I.state().quotes.done);
for (const b of ['{"quotes":5}', '{"quotes":{"order":3,"log":null,"own":{}}}', '{"quotes":{"order":["gone"],"pos":99}}']) { E.init(b); A(step().card.q.t); }
// first launch: nothing changes on screen until the welcome page is done
E.init(null); cmd('displays', D); cmd('screens', { list: [{ key: 'a', kind: 'apple', builtin: true, bright: 60 }, { key: 'b', kind: 'ddc', bright: 40 }] }); r = []; let v0; for (let i = 0; i < 40; i++) { const x = step(100); r.push(...x.actions); v0 = x.view || v0; }
A(!r.some(a => ['gamma', 'overlay', 'screen', 'dark', 'gray', 'break', 'focus'].includes(a.op) && a.mode !== 'off'), JSON.stringify(r.map(a => a.op))); A.equal(v0.welcomed, false); A.equal(v0.sceneId, 'clear');
A.equal(r.filter(a => a.op == 'card').pop().on, false); A.equal(r.filter(a => a.op == 'prefs').pop().bright, 'off'); A.equal(v0.bright, 'mirror'); A.equal(v0.quotes.every, 1);
cmd('scene', { id: 'evening' }); run(1500); A.equal(I.cur().warm, 38); cmd('scene', { id: 'clear' }); run(1500);            // trying a look works
const start = (a) => { E.init(null); cmd('screens', { list: [{ key: 'a', kind: 'apple', builtin: true, bright: 60 }, { key: 'b', kind: 'ddc', bright: 40 }] }); step(); cmd('welcome', a); return step(); };
r = start({ match: true, card: true }); A(r.view.welcomed); A.deepEqual(r.actions.filter(a => a.op == 'screen').map(a => a.key + a.value), ['b60']); A.equal(r.actions.find(a => a.op == 'card').on, true); A.equal(r.actions.find(a => a.op == 'prefs').ask, false);
E.init(r.actions.filter(a => a.op == 'save').pop().json); A.equal(step().view.welcomed, true);
r = start({ match: false, card: false }); A.equal(r.view.bright, 'off'); A(!r.actions.some(a => a.op == 'screen')); A.equal(r.actions.find(a => a.op == 'card').on, false);
// updating from an older version: no welcome page, the old four hour default becomes one, a chosen time stays
E.init(JSON.stringify({ v: 1, sceneId: 'paper', quotes: { every: 4, done: 5 } })); r = step(); A(r.view.welcomed); A.equal(r.view.quotes.every, 1); A.equal(r.view.quotes.done, 5); A.equal(r.view.sceneId, 'paper');
E.init(JSON.stringify({ v: 1, quotes: { every: 6 } })); A.equal(step().view.quotes.every, 6); E.init(JSON.stringify({ v: 2, quotes: { every: 4 } })); A.equal(step().view.quotes.every, 4);
for (const b of ['{', '5', '[]', 'null']) { E.init(b); A.equal(step().view.welcomed, false, b); }                             // unreadable settings count as new
// screens and preferences
E.init(USED); r = step(); A.deepEqual(r.actions.find(a => a.op == 'prefs'), { op: 'prefs', bright: 'mirror', keys: false, dock: true, guard: true, ask: false });
// match all: others follow the Mac's display, from keys, sliders or by itself, and small jitter is ignored
const scr = (a, b, c) => cmd('screens', { list: [{ key: 'c', name: 'TV', kind: 'soft', bright: c }, { key: 'b', name: 'Dell', kind: 'ddc', bright: b, volume: 9 }, { key: 'a', name: 'Built-in', kind: 'apple', builtin: true, bright: a }, { key: 'w', name: 'New', kind: 'wait' }] }), acts = () => step().actions.filter(a => a.op == 'screen').map(a => a.key + a.ctl[0] + a.value);
scr(60, 40, 100); A.deepEqual(acts(), ['cb60', 'bb60']); scr(60.5, 60, 60); A.deepEqual(acts(), []); scr(0, 60, 60); A.deepEqual(acts(), ['cb0', 'bb0']);
cmd('screen', { key: 'b', ctl: 'bright', value: 30 }); A.deepEqual(acts(), ['cb30', 'bb30', 'ab30']); cmd('screen', { key: 'b', ctl: 'volume', value: 30 }); A.deepEqual(acts(), ['bv30']);
cmd('screens', { list: [{ key: 'b', kind: 'ddc', bright: 40 }, { key: 'c', kind: 'soft', bright: 90 }] }); A.deepEqual(acts(), []);   // lid closed: nothing to follow
cmd('prefs', { bright: 'single' }); r = step(); A.deepEqual([r.actions.find(a => a.op == 'prefs').bright, r.actions.find(a => a.op == 'prefs').ask], ['single', true]); scr(60, 40, 100); A.deepEqual(acts(), []);
cmd('prefs', { bright: 'mirror' }); A.deepEqual(acts(), ['cb60', 'bb60']); cmd('prefs', { bright: 'zz' }); A.equal(step().view.bright, 'mirror'); cmd('prefs', { bright: 'single' }); step();
cmd('screens', { list: [{ key: 'a', name: 'Built-in', kind: 'apple', bright: 60 }, { key: 'b', name: 'Dell', kind: 'ddc', bright: 40, contrast: 70 }] });
cmd('screen', { key: 'b', ctl: 'bright', value: 130 }); r = step(); A.deepEqual(r.actions.filter(a => a.op == 'screen'), [{ op: 'screen', key: 'b', ctl: 'bright', value: 100 }]); A.equal(r.view.screens[1].bright, 100);
cmd('screen', { key: '*', ctl: 'bright', value: 25 }); A.equal(step().actions.filter(a => a.op == 'screen').length, 2);
cmd('screen', { key: '*', ctl: 'contrast', value: 25 }); cmd('screen', { key: 'a', ctl: 'volume', value: 5 }); cmd('screen', { key: 'zz', ctl: 'bright', value: 5 }); A.equal(step().actions.filter(a => a.op == 'screen').length, 1);   // only what a screen has
cmd('prefs', { keys: true }); r = step(); A.equal(r.actions.find(a => a.op == 'prefs').ask, true); E.init(r.actions.find(a => a.op == 'save').json); A.equal(step().actions.find(a => a.op == 'prefs').keys, true);
cmd('scene', { id: 'clear' }); run(1500); step(); cmd('redraw'); A(step().actions.some(a => a.op == 'restore'));
// a brighter focus: the scene's dimming moves from the whole screen to the surroundings, which never get brighter
E.init(USED); cmd('displays', D); cmd('scene', { id: 'relief' }); run(1500);
const last = (r, op) => r.filter(a => a.op == op).pop(), scn = I.tables(I.cur(), 1), top = t => Math.max(t.r[255], t.g[255], t.b[255]);
cmd('focus', { mode: 'spot', level: 'normal' }); r = run(1000, 33); let gm = last(r, 'gamma'), ar = last(r, 'around'); A(top(gm) > .85, top(gm)); A(ar.k < .6); A.deepEqual(ar.ids, [1, 2]);
gm.r.forEach((y, i) => A(y * ar.k <= scn[0][i] + .002, i)); A(Math.abs(gm.r[255] * ar.k - scn[0][255]) < .002);
let gl = null, kk = null; r.forEach(a => { if (a.op == 'gamma') gl = a.r[255]; if (a.op == 'around') kk = a.k; if (gl && kk) A(gl * kk <= scn[0][255] + .002); });   // not even for one step of the fade
cmd('focus', { level: 'extra' }); r = run(1000, 33); A(last(r, 'gamma').r[128] > gm.r[128] * 1.1); A(last(r, 'around').k < ar.k); A(Math.abs(last(r, 'gamma').r[255] - gm.r[255]) < .001);
r = run(9000, 1000); A(!r.some(a => a.op == 'around'));                                         // steady: nothing resent
cmd('exclude', { name: 'Dell', value: true }); A.deepEqual(last(step().actions, 'around').ids, [1]); cmd('exclude', { name: 'Dell' }); step();
cmd('on', { value: false }); r = run(3000, 33); A(last(r, 'restore')); A.equal(last(r, 'around').k, 1); cmd('on'); run(1500, 33);
cmd('focus', { mode: 'off' }); r = step().actions; A(r.findIndex(a => a.op == 'gamma') < r.findIndex(a => a.op == 'focus')); A(Math.abs(r.find(a => a.op == 'gamma').r[255] - scn[0][255]) < .002); A.equal(r.find(a => a.op == 'around').k, 1);   // dims first, then the surroundings go
cmd('scene', { id: 'clear' }); run(1500); cmd('focus', { mode: 'window' }); r = run(1000, 33); A(last(r, 'gamma').r[128] > .55);   // Extra also works with no filter
cmd('method', { value: 'overlay' }); run(1000, 33); cmd('scene', { id: 'ember' }); r = run(1500, 33); A(last(r, 'around').k < .5); A(last(r, 'overlay').color.a > .5);
cmd('focus', { level: 'zz' }); A.equal(step().view.focus.level, 'extra'); E.init('{"welcomed":true,"focus":{"mode":"spot"}}'); A.equal(step().view.focus.level, 'scene');
cmd('displays', D); cmd('auto', { on: true }); run(3000); const at0 = I.state().sceneId; cmd('focus', { level: 'normal' }); run(1000, 33); A.equal(I.state().sceneId, at0);
// the way out: one press clears the filter and the focus, the next brings both back
E.init(USED); cmd('displays', D); cmd('scene', { id: 'relief' }); cmd('focus', { mode: 'window', level: 'normal', strength: 95 }); run(2000, 33);
cmd('on'); r = step(); A.equal(last(r.actions, 'focus').mode, 'off'); A.equal(r.view.focus.mode, 'off'); A.equal(r.view.on, false); A(r.actions.findIndex(a => a.op == 'gamma') < r.actions.findIndex(a => a.op == 'focus'));
const svd = last(r.actions, 'save').json; r = run(2500, 33); A(last(r, 'restore')); E.init(svd); cmd('displays', D); A.equal(last(step().actions, 'focus').mode, 'off');   // also after a restart
cmd('on'); r = step(); A.equal(last(r.actions, 'focus').mode, 'window'); A.equal(r.view.focus.strength, 95); A(r.view.on); run(2000, 33);
cmd('on'); step(); cmd('scene', { id: 'paper' }); r = step(); A.equal(r.view.focus.mode, 'off'); cmd('on'); run(100); cmd('on'); A.equal(step().view.focus.mode, 'off');   // a scene picked meanwhile leaves the darkness behind
cmd('on', { value: false }); run(2500); cmd('focus', { mode: 'spot' }); A.equal(step().view.focus.mode, 'spot'); cmd('on'); r = step(); A.equal(r.view.focus.mode, 'off'); A.equal(r.view.on, false);   // focus alone, filter already off
cmd('focus', { by: -10 }); A.equal(step().view.focus.strength, 95); cmd('focus', { mode: 'spot', strength: 90 }); step(); cmd('focus', { by: -10 }); A.equal(last(step().actions, 'focus').strength, .8); cmd('focus', { by: -500 }); A.equal(step().view.focus.strength, 10);
cmd('on'); step(); cmd('on'); step(); cmd('pause', { min: 1 }); A.equal(step().view.focus.mode, 'off'); r = run(62000, 1000); A.equal(last(r, 'focus').mode, 'spot');
// window placement: on screen, clear of widgets whenever that is possible, stable, and shrinks only when it must
const fit = q => JSON.parse(E.fit(JSON.stringify(Object.assign({ min: 280, spot: [0.02, 0.96], avoid: [] }, q)))), hit = (a, b) => a[0] < b[0] + b[2] && a[0] + a[2] > b[0] && a[1] < b[1] + b[3] && a[1] + a[3] > b[1];
const air = [0, 0, 1470, 900], W = [[20, 700, 170, 170], [200, 700, 350, 170], [20, 340, 350, 340]];
let f1 = fit({ v: air, w: 441, h: 276, avoid: W }); W.forEach(a => A(!hit(f1, a), f1)); A.equal(f1[2], 441);
A.deepEqual(fit({ v: air, w: 441, h: 276 }), [21, 599, 441, 276]);            // free spot is left alone
f1 = fit({ v: [0, 0, 700, 500], w: 441, h: 276, avoid: [[0, 0, 340, 500]] }); A(f1[2] < 441 && f1[0] >= 352, f1);   // shrinks to fit
A.equal(fit({ v: [0, 0, 700, 500], w: 441, h: 276, avoid: [[0, 0, 700, 500]] })[2], 441);                          // no room: stays put
// a drop wins: something invisible along the top no longer pushes the card down, on this or any later check
const strip = [0, 780, 1100, 95], top1 = { v: air, w: 441, h: 276, spot: [0, 1] };
A(fit({ ...top1, avoid: [strip] })[1] < 624);                                                   // the reported bug
const tch = JSON.parse(E.touching(JSON.stringify({ r: fit(top1), avoid: [strip, ...W, [1200, 20, 170, 170]] }))); A.deepEqual(tch, [strip, ...W]);
A.deepEqual(fit({ ...top1, avoid: [strip, ...W], allow: tch }), [0, 624, 441, 276]);
A(!hit(fit({ ...top1, avoid: [strip, [10, 500, 300, 170]], allow: tch }), [10, 500, 300, 170]));   // a widget added later still counts
// letting go: always off the widget, however often it is dropped there. Only Option (force) leaves it on one
const drop = q => JSON.parse(E.drop(JSON.stringify({ v: air, w: 441, h: 276, min: 280, ...q })));
for (let x = 0; x <= 100; x += 2) for (let y = 0; y <= 100; y += 2) for (let k = 0; k < 2; k++) { const d = drop({ spot: [x / 100, y / 100], avoid: W, allow: W }); W.forEach(a => A(!hit(d.to, a))); A.deepEqual(d.allow, []); }
let d2 = drop({ spot: [.11, .9], avoid: W, force: true }); A(d2.allow.length); A.deepEqual(d2.to, fit({ v: air, w: 441, h: 276, spot: [.11, .9] }));
A.deepEqual(fit({ v: air, w: 441, h: 276, spot: [.11, .9], avoid: W, allow: d2.allow }), d2.to);                 // and later checks leave it
A.deepEqual(drop({ spot: [1, 1], avoid: W }).to, [1029, 624, 441, 276]);                                         // a free drop is not touched
let rs = 7, rnd = n => (rs = rs * 16807 % 2147483647) % n, clear = 0;
for (let i = 0; i < 4000; i++) {
  const v = [rnd(3000) - 1500, rnd(1500) - 700, 1200 + rnd(2400), 700 + rnd(1300)], w = 320 + rnd(500), av = []; for (let k = rnd(9); k--;) av.push([v[0] + rnd(v[2]) - 80, v[1] + rnd(v[3]) - 80, 160 + rnd(200), 160 + rnd(200)]);
  const o = fit({ v, w, h: w * .625, avoid: av, spot: [rnd(101) / 100, rnd(101) / 100] });
  A(o[0] >= v[0] - 1 && o[1] >= v[1] - 1 && o[0] + o[2] <= v[0] + v[2] + 1 && o[1] + o[3] <= v[1] + v[3] + 1, [v, o]); if (!av.some(a => hit(o, a))) clear++;
}
console.log('random layouts clear of widgets', clear, 'of 4000'); A(clear > 3950);
console.log('ALL OK');
