#!/usr/bin/env node
// Deterministic scroll capture of a deployed page: one scroll step + one virtual
// clock tick per output frame, screenshots piped into ffmpeg. Render cost can
// never drop a frame, because the page's clock only advances when we say so.
//
// Usage:
//   node scroll-capture.mjs --url <page> --mode hero|probe|capture [--out out.mp4]
//     [--from <selector|px|top>] [--to <selector|px|bottom>]   partial render
//     [--speed <px/s at 1080 px tall>] [--hold-start s] [--hold-end s]
//     [--width css-px] [--height css-px] [--scale dsf]
//     [--plan <plan.mjs>] [--work <dir>] [--frames N]
//
// Default: the whole page, top to bottom, at one pace. A plan module (see
// ../examples/) sets a per-section pace for pages with pinned tracks or timed
// effects; flags override the plan's fields of the same name.
// Chrome binds a local DevTools port, so run this with the sandbox off.
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const args = Object.fromEntries(
  process.argv.slice(2).reduce((acc, a, i, all) => {
    if (a.startsWith('--')) acc.push([a.slice(2), all[i + 1]?.startsWith('--') || all[i + 1] === undefined ? true : all[i + 1]]);
    return acc;
  }, [])
);
const planModule = args.plan ? (await import(pathToFileURL(path.resolve(args.plan)).href)).default : {};
const PAGE_URL = args.url ?? planModule.url;
if (!PAGE_URL) {
  console.error('usage: node scroll-capture.mjs --url <page> --mode hero|probe|capture [--out out.mp4] [--from sel|px] [--to sel|px] [--speed px/s] [--plan plan.mjs] [--work dir] [--frames N]');
  process.exit(2);
}
const MODE = args.mode ?? 'probe';
const OUT = path.resolve(args.out ?? 'scroll.mp4');
const WORK = path.resolve(args.work ?? 'scroll-capture-work');
const MAX_FRAMES = args.frames ? Number(args.frames) : Infinity;

const W = Number(args.width ?? planModule.viewport?.width ?? 1280);
const H = Number(args.height ?? planModule.viewport?.height ?? 720);
const DSF = Number(args.scale ?? planModule.viewport?.scale ?? 1.5);
const FPS = planModule.fps ?? 60;
const DT = 1000 / FPS;
// Below 1 px per frame integer scroll offsets repeat, and a repeated frame
// reads as a stutter. 60 px/s at 60 fps is exactly 1 px/frame.
const MIN_SPEED = FPS;
const CHROME = planModule.chrome ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const BLOCKED = planModule.blockUrls ?? [
  '*posthog*', '*braze*', '*sentry*', '*klaviyo*', '*googletagmanager*',
  '*google-analytics*', '*facebook*', '*doubleclick*', '*hotjar*', '*segment*'
];

const speedAt = (points, y) => {
  if (y <= points[0][0]) return points[0][1];
  for (let i = 1; i < points.length; i++) {
    const [y0, v0] = points[i - 1];
    const [y1, v1] = points[i];
    if (y <= y1) return v0 + (v1 - v0) * ((y - y0) / Math.max(1, y1 - y0));
  }
  return points[points.length - 1][1];
};

// One pace with an ease-in and an ease-out that both end at the 1 px/frame
// floor: the shape of a plan's transitional sections, for pages without one.
const defaultPoints = (yStart, yEnd, v, K) => {
  const span = yEnd - yStart;
  const inLen = Math.min(360, span * 0.25);
  const outLen = Math.min(500, span * 0.4);
  return [
    [yStart, 60 * K], [yStart + inLen, v], [yEnd - outLen, v],
    [yEnd - outLen * 0.2, 150 * K], [yEnd, 60 * K]
  ];
};

// y(t) per frame: integrate dt = dy / speed(y) in 1 px steps, then sample.
const frameTargets = (plan) => {
  const points = plan.points.map(([y, v]) => [y, Math.max(MIN_SPEED, v)]);
  const { yStart, yEnd, holdStart, holdEnd } = plan;
  // speedAt walks the points in order; an out-of-order point silently
  // shortens or skips a segment, so a plan has to be checked, not sorted.
  const bad = points.findIndex(([y], i) => i > 0 && y < points[i - 1][0]);
  if (bad > 0) throw new Error(`plan points must increase in y: [${points[bad - 1]}] is followed by [${points[bad]}]`);
  const span = yEnd - yStart;
  const times = [0];
  for (let d = 1; d <= span; d++) {
    const v = (speedAt(points, yStart + d - 1) + speedAt(points, yStart + d)) / 2;
    times.push(times[d - 1] + 1 / v);
  }
  const travel = times[span];
  const total = holdStart + travel + holdEnd;
  const frames = Math.round(total * FPS);
  const ys = [];
  let d = 0;
  for (let i = 0; i < frames; i++) {
    const t = i / FPS - holdStart;
    if (t <= 0) ys.push(yStart);
    else if (t >= travel) ys.push(yEnd);
    else {
      while (d < span && times[d + 1] <= t) d++;
      const t0 = times[d];
      const t1 = times[Math.min(span, d + 1)];
      const f = t1 > t0 ? (t - t0) / (t1 - t0) : 0;
      ys.push(Math.min(yEnd, yStart + d + f));
    }
  }
  return { ys, travel, total, points };
};

// --from / --to: 'top' | 'bottom' | a pixel offset | a selector (resolved as
// an anchor). A section that fits in 1.5 viewports ends centred; a taller one
// ends with its top at the top of the frame.
const isSelector = (spec) => spec !== undefined && !/^(top|bottom|\d+)$/.test(String(spec));
const resolveEdge = (spec, g, maxScroll, kind) => {
  if (spec === undefined) return undefined;
  const clamp = (y) => Math.max(0, Math.min(maxScroll, Math.round(y)));
  if (spec === 'top') return 0;
  if (spec === 'bottom') return maxScroll;
  if (/^\d+$/.test(String(spec))) return clamp(Number(spec));
  const s = g[`__${kind}`];
  if (kind === 'from') return clamp(s.top);
  return clamp(s.height <= 1.5 * H ? s.top + s.height / 2 - H / 2 : s.top);
};

const resolvePlan = (g, env) => {
  const maxScroll = Math.max(0, g.scrollHeight - H);
  const fromPlan = planModule.plan ? planModule.plan(g, env) : {};
  const yStart = resolveEdge(args.from, g, maxScroll, 'from') ?? Math.round(fromPlan.yStart ?? 0);
  const yEnd = resolveEdge(args.to, g, maxScroll, 'to') ?? Math.round(fromPlan.yEnd ?? maxScroll);
  if (yEnd <= yStart) throw new Error(`nothing to scroll: yStart=${yStart} yEnd=${yEnd} (page scrolls to ${maxScroll})`);
  const speed = Number(args.speed ?? fromPlan.speed ?? 560);
  const d = defaultPoints(yStart, yEnd, speed * env.K, env.K);
  let points = fromPlan.points ?? d;
  if (fromPlan.points && (args.from !== undefined || args.to !== undefined)) {
    // A partial render of a planned page: the plan's pace inside the new
    // range, the default eases at its edges, so a plan whose points stop
    // short of the new end does not crawl at the floor to get there.
    const inner = fromPlan.points.filter(([y]) => y > d[1][0] && y < d[2][0]);
    points = [d[0], d[1], ...inner, d[2], d[3], d[4]];
  }
  return {
    yStart, yEnd, speed,
    holdStart: Number(args['hold-start'] ?? fromPlan.holdStart ?? 1.6),
    holdEnd: Number(args['hold-end'] ?? fromPlan.holdEnd ?? 3.0),
    points
  };
};

// ---- in-page clock shim, installed before any page script runs ----
const SHIM = `(() => {
  const nRAF = window.requestAnimationFrame.bind(window);
  const nCAF = window.cancelAnimationFrame.bind(window);
  const nNow = performance.now.bind(performance);
  const nDateNow = Date.now;
  const cap = { mode: 'real', now: 0, dateOffset: 0, queue: [], nextId: 1e9,
    cancelled: new Set(), seen: new Map(), frames: 0, errors: [] };
  window.requestAnimationFrame = (cb) => {
    if (cap.mode === 'real') return nRAF(cb);
    const id = cap.nextId++; cap.queue.push({ id, cb }); return id;
  };
  window.cancelAnimationFrame = (id) => { if (id >= 1e9) cap.cancelled.add(id); else nCAF(id); };
  performance.now = () => cap.mode === 'real' ? nNow() : cap.now;
  Date.now = () => cap.mode === 'real' ? nDateNow() : Math.round(cap.dateOffset + cap.now);
  cap.seek = () => {
    for (const a of document.getAnimations()) {
      let s = cap.seen.get(a);
      if (s === undefined) { s = cap.now; cap.seen.set(a, s); try { a.pause(); } catch (e) {} }
      try { a.currentTime = cap.now - s; } catch (e) {}
    }
  };
  cap.start = () => { cap.now = nNow(); cap.dateOffset = nDateNow() - cap.now; cap.mode = 'virtual'; cap.seek(); };
  cap.tick = (dt) => {
    cap.now += dt;
    const q = cap.queue; cap.queue = [];
    for (const { id, cb } of q) {
      if (cap.cancelled.has(id)) continue;
      try { cb(cap.now); } catch (e) { cap.errors.push(String(e)); }
    }
    cap.seek();
    cap.frames++;
  };
  cap.raf = () => new Promise((r) => nRAF(() => r()));
  cap.step = async (y, dt) => {
    window.scrollTo({ top: y, left: 0, behavior: 'instant' });
    await cap.raf(); await cap.raf();
    cap.tick(dt);
    await cap.raf();
    return { scrollY: window.scrollY, anims: cap.seen.size, errors: cap.errors.length };
  };
  window.__cap = cap;
})();`;

// ---- Chrome + CDP ----
const launchChrome = async () => {
  const profile = path.join(WORK, 'chrome-profile');
  for (const f of ['SingletonLock', 'SingletonSocket', 'SingletonCookie']) {
    try { fs.rmSync(path.join(profile, f), { force: true }); } catch (e) {}
  }
  const chromeArgs = [
    '--headless=new', '--disable-gpu', '--hide-scrollbars', '--mute-audio',
    `--user-data-dir=${profile}`, `--window-size=${W},${H}`,
    `--force-device-scale-factor=${DSF}`, '--remote-debugging-port=0',
    '--disable-blink-features=AutomationControlled',
    '--user-agent=Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36',
    '--no-first-run', '--no-default-browser-check', 'about:blank'
  ];
  const proc = spawn(CHROME, chromeArgs, { stdio: ['ignore', 'ignore', 'pipe'] });
  const wsUrl = await new Promise((resolve, reject) => {
    let buf = '';
    proc.stderr.on('data', (d) => {
      buf += d.toString();
      const m = buf.match(/DevTools listening on (ws:\/\/[^\s]+)/);
      if (m) resolve(m[1]);
    });
    proc.on('exit', (code) => reject(new Error(`chrome exited ${code}: ${buf}`)));
    setTimeout(() => reject(new Error('chrome did not start: ' + buf)), 20000);
  });
  const port = new URL(wsUrl).port;
  const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
  const page = list.find((t) => t.type === 'page');
  return { proc, pageWs: page.webSocketDebuggerUrl };
};

const connect = async (wsUrl) => {
  const ws = new WebSocket(wsUrl);
  await once(ws, 'open');
  let id = 0;
  const pending = new Map();
  const listeners = new Map();
  ws.addEventListener('message', (ev) => {
    const msg = JSON.parse(ev.data);
    if (msg.id && pending.has(msg.id)) {
      const { resolve, reject } = pending.get(msg.id);
      pending.delete(msg.id);
      msg.error ? reject(new Error(`${msg.error.message} (${msg.error.data ?? ''})`)) : resolve(msg.result);
    } else if (msg.method) {
      (listeners.get(msg.method) ?? []).forEach((fn) => fn(msg.params));
    }
  });
  const send = (method, params = {}) =>
    new Promise((resolve, reject) => {
      const msgId = ++id;
      pending.set(msgId, { resolve, reject });
      ws.send(JSON.stringify({ id: msgId, method, params }));
    });
  const on = (method, fn) => listeners.set(method, [...(listeners.get(method) ?? []), fn]);
  const evaluate = async (expression) => {
    const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error('page error: ' + JSON.stringify(r.exceptionDetails).slice(0, 500));
    return r.result.value;
  };
  return { send, on, evaluate, close: () => ws.close() };
};

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const main = async () => {
  fs.mkdirSync(WORK, { recursive: true });
  const { proc, pageWs } = await launchChrome();
  const cdp = await connect(pageWs);
  const inflight = new Set();
  let lastNet = Date.now();
  cdp.on('Network.requestWillBeSent', (p) => { inflight.add(p.requestId); lastNet = Date.now(); });
  const done = (p) => { inflight.delete(p.requestId); lastNet = Date.now(); };
  cdp.on('Network.loadingFinished', done);
  cdp.on('Network.loadingFailed', done);
  const docStatus = {};
  cdp.on('Network.responseReceived', (p) => { if (p.type === 'Document') docStatus[p.response.url] = p.response.status; });
  const exceptions = [];
  cdp.on('Runtime.exceptionThrown', (p) => exceptions.push(p.exceptionDetails?.exception?.description ?? 'exception'));

  const networkIdle = async (quiet = 1200, cap = 40000) => {
    const t0 = Date.now();
    while (Date.now() - t0 < cap) {
      if (inflight.size === 0 && Date.now() - lastNet > quiet) return true;
      await sleep(100);
    }
    return false;
  };

  await cdp.send('Page.enable');
  await cdp.send('Runtime.enable');
  await cdp.send('Network.enable');
  await cdp.send('Animation.enable');
  await cdp.send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: DSF, mobile: false });
  await cdp.send('Network.setBlockedURLs', { urls: BLOCKED });
  await cdp.send('Page.addScriptToEvaluateOnNewDocument', { source: SHIM });

  const loaded = new Promise((r) => cdp.on('Page.loadEventFired', r));
  await cdp.send('Page.navigate', { url: PAGE_URL });
  await loaded;
  console.log('document status', docStatus);
  const badStatus = Object.values(docStatus).find((s) => s >= 400);
  if (badStatus) throw new Error(`document returned ${badStatus}; a WAF or auth wall, not the page`);
  await networkIdle();
  // Every image loads now, so nothing streams in mid-capture.
  await cdp.evaluate(`(async () => {
    for (const img of document.images) { img.loading = 'eager'; }
    await document.fonts.ready;
    return document.images.length;
  })()`);
  const idle = await networkIdle(1500, 60000);
  const imgs = await cdp.evaluate(`(() => {
    const all = [...document.images];
    return { total: all.length, incomplete: all.filter((i) => !i.complete).length,
      broken: all.filter((i) => i.complete && i.naturalWidth === 0 && i.src).length };
  })()`);
  console.log('network idle', idle, 'images', JSON.stringify(imgs), 'shim', await cdp.evaluate('typeof window.__cap'));

  const anchors = { ...(planModule.anchors ?? {}) };
  if (isSelector(args.from)) anchors.__from = String(args.from);
  if (isSelector(args.to)) anchors.__to = String(args.to);
  const geometry = await cdp.evaluate(`(() => {
    const abs = (el) => { const r = el.getBoundingClientRect(); return { top: Math.round(r.top + window.scrollY), height: Math.round(r.height) }; };
    const anchors = ${JSON.stringify(anchors)};
    const out = { scrollHeight: document.documentElement.scrollHeight, innerHeight: window.innerHeight,
      innerWidth: window.innerWidth, title: document.title,
      smoothScroll: getComputedStyle(document.documentElement).scrollBehavior === 'smooth',
      reducedMotion: matchMedia('(prefers-reduced-motion: reduce)').matches, missing: [] };
    for (const [name, spec] of Object.entries(anchors)) {
      const el = typeof spec === 'string' ? document.querySelector(spec) : (0, eval)(spec.expr);
      if (el) out[name] = abs(el); else out.missing.push(name);
    }
    return out;
  })()`);
  console.log('geometry', JSON.stringify(geometry));
  if (geometry.missing.length) throw new Error('anchors not found: ' + geometry.missing.join(', '));

  const env = { W, H, DSF, FPS, K: H / 1080, minSpeed: MIN_SPEED };
  const plan = resolvePlan(geometry, env);

  if (MODE === 'hero') {
    await cdp.evaluate(`window.scrollTo({ top: ${plan.yStart}, behavior: 'instant' })`);
    await sleep(planModule.heroSettleMs ?? 1500);
    const shot = await cdp.send('Page.captureScreenshot', { format: 'png' });
    const file = path.join(WORK, `hero-${W}x${H}@${DSF}.png`);
    fs.writeFileSync(file, Buffer.from(shot.data, 'base64'));
    console.log(`wrote ${file} (first frame, scrollY ${plan.yStart})`);
    cdp.close(); proc.kill(); return;
  }

  const { ys, travel, total, points } = frameTargets(plan);
  const frames = Math.min(ys.length, MAX_FRAMES);
  console.log(`plan: yStart=${plan.yStart} yEnd=${plan.yEnd} of ${geometry.scrollHeight - H} speed=${plan.speed}×${env.K.toFixed(3)} travel=${travel.toFixed(1)}s total=${total.toFixed(1)}s frames=${ys.length}${frames < ys.length ? ` (capped at ${frames})` : ''}`);
  const sidecar = { url: PAGE_URL, viewport: { width: W, height: H, scale: DSF }, fps: FPS, mode: MODE,
    holdStart: plan.holdStart, holdEnd: plan.holdEnd, yStart: plan.yStart, yEnd: plan.yEnd, speed: plan.speed,
    travel, total, frames: ys.length, capturedFrames: frames, points, geometry };

  // Freeze the document timeline; the shim seeks every animation per frame.
  // Jumping to yStart before the clock starts means entrances triggered by the
  // jump queue up and play during the start hold.
  await cdp.evaluate(`window.scrollTo({ top: ${plan.yStart}, behavior: 'instant' })`);
  await sleep(300);
  await cdp.send('Animation.setPlaybackRate', { playbackRate: 0 });
  await cdp.evaluate('window.__cap.start()');

  const framesDir = path.join(WORK, 'frames');
  fs.rmSync(framesDir, { recursive: true, force: true });
  fs.mkdirSync(framesDir, { recursive: true });
  let ff = null;
  if (MODE === 'capture') {
    fs.mkdirSync(path.dirname(OUT), { recursive: true });
    ff = spawn('ffmpeg', ['-y', '-loglevel', 'error', '-f', 'image2pipe', '-framerate', String(FPS), '-i', 'pipe:0',
      '-c:v', 'libx264', '-preset', 'slow', '-crf', '17', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', OUT],
      { stdio: ['pipe', 'inherit', 'inherit'] });
  }
  const every = MODE === 'capture' ? 120 : 30;
  const t0 = Date.now();
  for (let i = 0; i < frames; i++) {
    const y = Math.round(ys[i] * 10) / 10;
    const r = await cdp.evaluate(`window.__cap.step(${y}, ${DT})`);
    const save = i % every === 0 || i === frames - 1;
    let buf = null;
    if (ff || save) {
      const shot = await cdp.send('Page.captureScreenshot', { format: 'png' });
      buf = Buffer.from(shot.data, 'base64');
    }
    if (ff && !ff.stdin.write(buf)) await once(ff.stdin, 'drain');
    if (save) {
      fs.writeFileSync(path.join(framesDir, `f${String(i).padStart(5, '0')}.png`), buf);
      const el = (Date.now() - t0) / 1000;
      console.log(`frame ${i}/${frames} y=${y} t=${(i / FPS).toFixed(2)}s scrollY=${r.scrollY} anims=${r.anims} errs=${r.errors} elapsed=${el.toFixed(0)}s`);
    }
  }
  if (ff) {
    ff.stdin.end();
    await once(ff, 'exit');
    console.log('wrote', OUT, fs.statSync(OUT).size, 'bytes');
    fs.writeFileSync(OUT + '.plan.json', JSON.stringify(sidecar, null, 2));
  } else {
    fs.writeFileSync(path.join(WORK, 'probe.plan.json'), JSON.stringify(sidecar, null, 2));
  }
  const errs = await cdp.evaluate('window.__cap.errors.slice(0, 5)');
  console.log('page rAF errors', JSON.stringify(errs), 'exceptions', JSON.stringify(exceptions.slice(0, 5)));
  cdp.close();
  proc.kill();
};

main().catch((e) => { console.error(e); process.exit(1); });
