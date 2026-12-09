// Smooth ("Screen Studio style") render chain: full-framerate playback with an
// eased zoom-follow camera, padded gradient canvas, rounded window + shadow,
// and a rendered cursor. Camera + cursor are driven by a cursor track
// ({ points: [{t,x,y}], clicks: [t] } in source pixels), which the native
// recorder will eventually supply as a sidecar; for now it comes from --track.
import { spawnSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import { rm, mkdir, writeFile } from 'node:fs/promises';
import { join, dirname, basename, extname } from 'node:path';
import { run, ffmpeg, probe, extractKeyframes, watermarkLayout } from './video.mjs';

const CURSOR_POLY = [
  [0, 0], [0, 16.5], [4.6, 12.4], [7.3, 18.6], [9.6, 17.6], [6.9, 11.4], [13.2, 11.4],
];
const CURSOR_SCALE = 2.6;
const CURSOR_STROKE = 2.6;
const CURSOR_PAD = 6;
export const CURSOR_SPRITE = { w: 52, h: 66, tip: 6 };

function pointInPoly(px, py, poly) {
  let inside = false;
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const [xi, yi] = poly[i], [xj, yj] = poly[j];
    if ((yi > py) !== (yj > py) && px < ((xj - xi) * (py - yi)) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}
function distToPoly(px, py, poly) {
  let d = Infinity;
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const [x1, y1] = poly[j], [x2, y2] = poly[i];
    const dx = x2 - x1, dy = y2 - y1;
    const t = Math.max(0, Math.min(1, ((px - x1) * dx + (py - y1) * dy) / (dx * dx + dy * dy || 1)));
    d = Math.min(d, Math.hypot(px - (x1 + t * dx), py - (y1 + t * dy)));
  }
  return d;
}

function makeCursor() {
  const poly = CURSOR_POLY.map(([x, y]) => [x * CURSOR_SCALE + CURSOR_PAD, y * CURSOR_SCALE + CURSOR_PAD]);
  const w = CURSOR_SPRITE.w, h = CURSOR_SPRITE.h;
  const buf = Buffer.alloc(w * h * 4);
  const SS = 3;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      let aBlack = 0, aWhite = 0;
      for (let sy = 0; sy < SS; sy++) {
        for (let sx = 0; sx < SS; sx++) {
          const px = x + (sx + 0.5) / SS, py = y + (sy + 0.5) / SS;
          if (pointInPoly(px, py, poly)) aBlack++;
          else if (distToPoly(px, py, poly) <= CURSOR_STROKE) aWhite++;
        }
      }
      const i = (y * w + x) * 4;
      const black = aBlack / (SS * SS), white = aWhite / (SS * SS);
      if (black > 0) { buf[i] = 20; buf[i + 1] = 20; buf[i + 2] = 22; buf[i + 3] = Math.round(255 * black); }
      else if (white > 0) { buf[i] = 255; buf[i + 1] = 255; buf[i + 2] = 255; buf[i + 3] = Math.round(255 * white); }
    }
  }
  return { buf, w, h };
}

function makeBg(w, h) {
  const stops = [[255, 227, 236], [227, 233, 255], [255, 241, 222]];
  const buf = Buffer.alloc(w * h * 4);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const u = (x / w + y / h) / 2;
      const seg = u < 0.5 ? 0 : 1;
      const t = u < 0.5 ? u / 0.5 : (u - 0.5) / 0.5;
      const e = t * t * (3 - 2 * t);
      const a = stops[seg], b = stops[seg + 1];
      const nx = (x / w - 0.5) * 2, ny = (y / h - 0.5) * 2;
      const v = 1 - 0.07 * (nx * nx + ny * ny) / 2;
      const i = (y * w + x) * 4;
      buf[i] = Math.round((a[0] + (b[0] - a[0]) * e) * v);
      buf[i + 1] = Math.round((a[1] + (b[1] - a[1]) * e) * v);
      buf[i + 2] = Math.round((a[2] + (b[2] - a[2]) * e) * v);
      buf[i + 3] = 255;
    }
  }
  return { buf, w, h };
}

async function toPng({ buf, w, h }, file) {
  const raw = `${file}.raw`;
  writeFileSync(raw, buf);
  try {
    await run(ffmpeg, ['-hide_banner', '-loglevel', 'error', '-y',
      '-f', 'rawvideo', '-pix_fmt', 'rgba', '-s', `${w}x${h}`, '-i', raw,
      '-frames:v', '1', file], { quiet: true });
  } finally {
    await rm(raw, { force: true });
  }
}

// Camera model (Screen Studio style): the center low-pass follows the cursor
// (gentle lag, no snapping), and the zoom level is driven by how tightly the
// cursor has been dwelling — small local spread zooms in, wide roaming eases
// out. Continuous by construction, so there is no per-click in/out pump and
// no snap-pan between actions.
export function solveCamera(track, dur, zoomMax = 1.8, span = 1280) {
  const pts = track.points;
  if (!pts.length) return [{ t: 0, x: 0, y: 0, z: 1 }, { t: dur, x: 0, y: 0, z: 1 }];
  const HZ = 30;
  const N = Math.max(2, Math.round(dur * HZ));
  const xs = new Array(N), ys = new Array(N);
  let j = 0;
  for (let i = 0; i < N; i++) {
    const t = i / HZ;
    while (j < pts.length - 2 && pts[j + 1].t < t) j++;
    const a = pts[j], b = pts[Math.min(j + 1, pts.length - 1)];
    const u = b.t > a.t ? Math.max(0, Math.min(1, (t - a.t) / (b.t - a.t))) : 0;
    xs[i] = a.x + (b.x - a.x) * u;
    ys[i] = a.y + (b.y - a.y) * u;
  }
  // low-pass center = lagged follow
  const A = 0.12;
  const cx = new Array(N), cy = new Array(N);
  cx[0] = xs[0]; cy[0] = ys[0];
  for (let i = 1; i < N; i++) {
    cx[i] = cx[i - 1] + A * (xs[i] - cx[i - 1]);
    cy[i] = cy[i - 1] + A * (ys[i] - cy[i - 1]);
  }
  // local spread of the RECENT raw path (last ~0.5s) around the followed
  // center: stillness zooms in, movement eases out
  const W = Math.round(0.5 * HZ);
  const Rin = span * 0.06, Rout = span * 0.33;
  const zt = new Array(N);
  for (let i = 0; i < N; i++) {
    let r = 0;
    for (let q = Math.max(0, i - W); q <= i; q += 2) {
      r = Math.max(r, Math.hypot(xs[q] - cx[i], ys[q] - cy[i]));
    }
    zt[i] = 1 + (zoomMax - 1) * Math.max(0, Math.min(1, (Rout - r) / (Rout - Rin)));
  }
  // asymmetric low-pass: pull out quickly when motion starts, ease in slowly
  const cz = new Array(N);
  cz[0] = 1;
  for (let i = 1; i < N; i++) {
    const rate = zt[i] < cz[i - 1] ? 0.2 : 0.06;
    cz[i] = cz[i - 1] + rate * (zt[i] - cz[i - 1]);
  }
  const keys = [];
  for (let t = 0; t < dur; t += 0.2) {
    const i = Math.min(N - 1, Math.round(t * HZ));
    keys.push({ t: +t.toFixed(2), x: Math.round(cx[i]), y: Math.round(cy[i]), z: +cz[i].toFixed(3) });
  }
  const iLast = N - 1;
  keys.push({ t: +dur.toFixed(2), x: Math.round(cx[iLast]), y: Math.round(cy[iLast]), z: +cz[iLast].toFixed(3) });
  return keys;
}

// Evaluate the camera/cursor curves in JS and hand ffmpeg one number per
// frame via sendcmd. A piecewise ffmpeg expression is O(duration) and, even
// when read from a file, ffmpeg 9 fails to allocate it around a minute.
function sampleAt(samples, get, t, eased) {
  if (!samples.length) return 0;
  if (samples.length === 1 || t <= samples[0].t) return get(samples[0]);
  const last = samples.length - 1;
  if (t >= samples[last].t) return get(samples[last]);
  let lo = 0, hi = last;
  while (lo + 1 < hi) {
    const mid = (lo + hi) >> 1;
    if (samples[mid].t <= t) lo = mid;
    else hi = mid;
  }
  const a = samples[lo], b = samples[hi];
  const dt = b.t - a.t || 1;
  let u = (t - a.t) / dt;
  if (eased) u = u * u * (3 - 2 * u);
  return get(a) + (get(b) - get(a)) * u;
}

function pressAt(t, clicks) {
  let s = 0;
  for (const c of clicks || []) {
    if (t >= c && t <= c + 0.25) s += Math.sin(Math.PI * (t - c) / 0.25);
  }
  return 1 - 0.28 * s;
}

// Companion movie next to the GIF. Always derived from the base name, and
// never the GIF path itself (`-o noext` or `-o same.mp4` used to collide).
export function smoothMp4Path(gifPath) {
  const file = basename(gifPath);
  const ext = extname(file);
  const base = ext ? file.slice(0, -ext.length) : file;
  const candidate = join(dirname(gifPath), `${base}.mp4`);
  return candidate === gifPath ? join(dirname(gifPath), `${file}.mp4`) : candidate;
}

// ffmpeg 6 still has -filter_complex_script. ffmpeg 8+ removed it; the
// replacement is the generic "read this option from a file" form,
// -/filter_complex. Either way the graph stays off argv.
export function graphFileOptionFromProbe(stderr) {
  return /Unrecognized option 'filter_complex_script'/.test(stderr || '')
    ? '-/filter_complex' : '-filter_complex_script';
}

let graphFileOption;
function graphFileArgs(scriptPath) {
  if (!graphFileOption) {
    // A missing file is enough: old ffmpeg complains about the file, new
    // ffmpeg rejects the option before opening it. Don't parse the real graph.
    const probed = spawnSync(ffmpeg, [
      '-hide_banner', '-loglevel', 'error',
      '-f', 'lavfi', '-i', 'color=c=black:s=16x16:d=0.04',
      '-filter_complex_script', join(dirname(scriptPath), 'missing-probe.txt'),
      '-f', 'null', '-',
    ], { encoding: 'utf8' });
    graphFileOption = graphFileOptionFromProbe(probed.stderr);
  }
  return [graphFileOption, scriptPath];
}

// Playback rate after the keyframe-mode frame cap. The whole timeline is
// kept; extra frames are dropped by lowering the rate instead of clipping
// the end.
function cappedFps(requested, duration, maxFrames) {
  if (!(requested > 0) || !(duration > 0) || !(maxFrames > 0)) return requested;
  if (duration * requested <= maxFrames) return requested;
  return maxFrames / duration;
}

// Compress long idle stretches (no click, no content change) so the smooth
// export keeps the keyframe mode's "condensed" feel instead of playing every
// wandering second in real time.
const IDLE_MIN = 1.2, IDLE_KEEP = 0.35, IDLE_LEAD = 0.15;

async function condense({ input, track, dur, work, verbose }) {
  const anDir = join(work, 'condense-analysis');
  await mkdir(anDir, { recursive: true });
  const times = await extractKeyframes({
    input, outDir: anDir, pattern: '%05d.png', crop: null, width: 640,
    sensitivity: 'default', quiet: true, verbose,
  });
  const idles = [];
  // Activity = content changes OR clicks; long quiet stretches between them
  // are the "wandering" the keyframe mode already cuts.
  const activity = [...new Set([...times, ...(track.clicks || [])])].sort((a, b) => a - b);
  for (let i = 0; i < activity.length - 1; i++) {
    const gap = activity[i + 1] - activity[i];
    if (gap > IDLE_MIN) {
      const a = activity[i] + IDLE_LEAD, b = activity[i + 1] - IDLE_LEAD;
      if (b - a > 0.4) idles.push([a, b]);
    }
  }
  // A dead start or tail before/after all activity is pure waiting too.
  if (activity.length && activity[0] > IDLE_MIN) idles.unshift([0, activity[0] - IDLE_LEAD]);
  if (activity.length && dur - activity.at(-1) > IDLE_MIN) idles.push([activity.at(-1) + IDLE_LEAD, dur]);
  idles.sort((a, b) => a[0] - b[0]);
  if (!idles.length) return { input, track, dur };

  const segs = [];
  let cursor = 0;
  for (const [a, b] of idles) {
    if (a > cursor) segs.push({ a: cursor, b: a, speed: 1 });
    segs.push({ a, b, speed: (b - a) / IDLE_KEEP });
    cursor = b;
  }
  if (cursor < dur) segs.push({ a: cursor, b: dur, speed: 1 });
  let acc = 0;
  for (const s of segs) { s.out = acc; acc += (s.b - s.a) / s.speed; }
  const newDur = acc;
  const remap = (t) => {
    for (const s of segs) if (t <= s.b) return s.out + (t - s.a) / s.speed;
    return newDur;
  };

  const filter = [];
  segs.forEach((s, i) => {
    filter.push(`[0:v]trim=start=${s.a}:end=${s.b},setpts=(PTS-STARTPTS)/${s.speed}[v${i}]`);
  });
  filter.push(`${segs.map((_, i) => `[v${i}]`).join('')}concat=n=${segs.length}:v=1:a=0[cv]`);
  const condMp4 = join(work, 'condensed.mp4');
  await run(ffmpeg, ['-hide_banner', '-loglevel', 'error', '-y', '-i', input,
    '-filter_complex', filter.join(';'), '-map', '[cv]', '-r', 30, condMp4], { quiet: true, verbose });

  return {
    input: condMp4,
    dur: newDur,
    track: {
      points: track.points.map(p => ({ ...p, t: +remap(p.t).toFixed(3) })),
      clicks: (track.clicks || []).map(c => +remap(c).toFixed(3)),
    },
  };
}

export async function renderSmooth({
  input, out, track, work, fps = 30, outFps = 15, width = 0, maxFrames = 0,
  watermark = null, condense: doCondense = true, quiet, verbose, label,
}) {
  const probed = await probe(input);
  // Work at output resolution, not source resolution: per-frame camera +
  // overlay math on a 4K capture is what made smooth exports crawl.
  // width 0 ("清晰优先") keeps source pixels; a positive width is the canvas.
  const outW = width > 0 ? width : probed.width * 1.375;
  const k = Math.min(1, outW / (probed.width * 1.375));
  const SW = Math.max(2, Math.round(probed.width * k / 2) * 2);
  const SH = Math.max(2, Math.round(probed.height * k / 2) * 2);
  let src = input;
  let cur = track;
  let dur = probed.duration;
  if (doCondense) {
    const c = await condense({ input, track, dur, work, verbose });
    src = c.input; cur = c.track; dur = c.dur;
  }
  if (k < 1) {
    cur = {
      points: cur.points.map(p => ({ ...p, x: Math.round(p.x * k), y: Math.round(p.y * k) })),
      clicks: cur.clicks,
    };
  }
  const PADX = Math.round(SW * 0.1875 / 2) * 2;
  const PADY = Math.round(SH * 0.25 / 2) * 2;
  const CW = SW + PADX * 2, CH = SH + PADY * 2;
  const RADIUS = Math.max(8, Math.round(24 * k));

  const keys = solveCamera(cur, dur, 1.8, SW);
  // Preset / --fps is the render rate. --max-frames then lowers it the way
  // keyframe mode thins a long capture, covering the same span with fewer frames.
  const FPS = cappedFps(fps, dur, maxFrames);
  const GIF_FPS = cappedFps(outFps, dur, maxFrames);
  const CURW = Math.max(20, Math.round(60 * k)), CURH = Math.max(26, Math.round(76 * k));
  const TIPX = CURSOR_SPRITE.tip * CURW / CURSOR_SPRITE.w;
  const TIPY = CURSOR_SPRITE.tip * CURH / CURSOR_SPRITE.h;
  const SHADOW_SIGMA = Math.max(6, Math.round(34 * k));
  const CUR_SHADOW = Math.max(1, +(2.5 * k).toFixed(2));
  const CUR_OFF = Math.max(1, Math.round(3 * k));

  const cursorPng = join(work, 'cursor.png');
  const bgPng = join(work, 'bg.png');
  await toPng(makeCursor(), cursorPng);
  await toPng(makeBg(CW, CH), bgPng);

  const r = RADIUS;
  const inX = `between(X,${r},${SW - 1 - r})`;
  const inY = `between(Y,${r},${SH - 1 - r})`;
  const ccx = `min(max(X,${r}),${SW - 1 - r})`;
  const ccy = `min(max(Y,${r}),${SH - 1 - r})`;
  const inc = `lte((X-${ccx})*(X-${ccx})+(Y-${ccy})*(Y-${ccy}),${r * r})`;
  const maskPng = join(work, 'mask.png');
  await run(ffmpeg, ['-hide_banner', '-loglevel', 'error', '-y',
    '-f', 'lavfi', '-i', `color=black:s=${SW}x${SH}`,
    '-vf', `format=gray,geq=lum='(${inX}+${inY}+${inc})*255'`,
    '-frames:v', '1', maskPng], { quiet: true });

  const nFrames = Math.max(1, Math.round(dur * FPS));
  const frameAt = (i) => {
    const t = Math.min(dur, i / FPS);
    const z = Math.max(1, sampleAt(keys, k => k.z, t, true));
    const cx = sampleAt(keys, k => k.x, t, true);
    const cy = sampleAt(keys, k => k.y, t, true);
    const scaleW = Math.max(SW, Math.floor(SW * z / 2) * 2);
    const scaleH = Math.max(SH, Math.floor(SH * z / 2) * 2);
    const cropX = Math.round(Math.min(Math.max(cx * z - SW / 2, 0), scaleW - SW));
    const cropY = Math.round(Math.min(Math.max(cy * z - SH / 2, 0), scaleH - SH));
    const cxt = sampleAt(cur.points, p => p.x, t, false);
    const cyt = sampleAt(cur.points, p => p.y, t, false);
    const pr = pressAt(t, cur.clicks);
    const zoomW = Math.max(0, SW * z - SW);
    const zoomH = Math.max(0, SH * z - SH);
    const cropXt = Math.min(Math.max(cxt * z - SW / 2, 0), zoomW);
    const cropYt = Math.min(Math.max(cyt * z - SH / 2, 0), zoomH);
    const curX = PADX + (cxt * z - cropXt) - TIPX * pr;
    const curY = PADY + (cyt * z - cropYt) - TIPY * pr;
    const sprite = Math.max(1, Math.round(CURW * pr));
    const spriteH = Math.max(1, Math.round(CURH * pr));
    return { t, scaleW, scaleH, cropX, cropY, sprite, spriteH, curX, curY };
  };
  const pose = Array.from({ length: nFrames }, (_, i) => frameAt(i));
  const first = pose[0];
  const rnd = (n) => String(Math.round(n));
  const commands = pose.map((p, i) => {
    const body = [
      `scale@cam w ${p.scaleW}`, `scale@cam h ${p.scaleH}`,
      `crop@cam x ${p.cropX}`, `crop@cam y ${p.cropY}`,
      `scale@cur w ${p.sprite}`, `scale@cur h ${p.spriteH}`,
      `scale@csh w ${p.sprite}`, `scale@csh h ${p.spriteH}`,
      `overlay@cur x ${rnd(p.curX)}`, `overlay@cur y ${rnd(p.curY)}`,
      `overlay@csh x ${rnd(p.curX + CUR_OFF)}`, `overlay@csh y ${rnd(p.curY + CUR_OFF + 1)}`,
    ].join(', ');
    return `${p.t.toFixed(3)} ${body}${i === pose.length - 1 ? '' : ';'}`;
  }).join('\n');
  const cmdPath = join(work, 'smooth-cmd.txt');
  const cmdRef = `sendcmd=f='${cmdPath.replace(/\\/g, '\\\\').replace(/'/g, "\\'")}'`;

  const filter = [
    // rgba before the camera: cropping a moving window on yuv420p misaligns the
    // chroma planes and smears magenta/cyan blocks on colorful content.
    // Motion is sendcmd numbers, not an O(duration) expression.
    `[0:v]fps=${FPS},${cmdRef},scale=${SW}:${SH}:flags=lanczos,format=rgba,`
    + `scale@cam=${first.scaleW}:${first.scaleH}:eval=frame:flags=lanczos,`
    + `crop@cam=${SW}:${SH}:${first.cropX}:${first.cropY}[zoomed]`,
    // split: a filter output can feed only one input. The rounded window and
    // its shadow are the same mask.
    `[2:v]format=gray,split[mask][maskS]`,
    `[zoomed][mask]alphamerge[winA]`,
    `[maskS]format=rgba,colorchannelmixer=rr=0:gg=0:bb=0:aa=0.30,gblur=sigma=${SHADOW_SIGMA}[shadowA]`,
    `[1:v][shadowA]overlay=x=${PADX}:y=${PADY + Math.round(22 * k)}[bg1]`,
    `[bg1][winA]overlay=x=${PADX}:y=${PADY}[bg2]`,
    `[4:v]format=rgba,colorchannelmixer=rr=0:gg=0:bb=0:aa=0.35,gblur=sigma=${CUR_SHADOW},`
    + `scale@csh=${first.sprite}:${first.spriteH}:eval=frame:flags=bicubic[cshS]`,
    `[bg2][cshS]overlay@csh=${rnd(first.curX + CUR_OFF)}:${rnd(first.curY + CUR_OFF + 1)}:eval=frame[bg3]`,
    `[3:v]scale@cur=${first.sprite}:${first.spriteH}:eval=frame:flags=bicubic[curS]`,
    `[bg3][curS]overlay@cur=${rnd(first.curX)}:${rnd(first.curY)}:eval=frame[out]`,
  ];
  let mapLabel = '[out]';
  if (watermark) {
    // Same footprint as keyframe mode: bottom-right of the final canvas,
    // after zoom/crop, so the mark is not part of the motion analysis.
    const { width: mw, height: mh, margin } = watermarkLayout(
      watermark.imageSize, { width: CW, height: CH });
    filter.push(
      `[5:v]scale=${mw}:${mh}:flags=lanczos[mark]`,
      `[out][mark]overlay=x=main_w-overlay_w-${margin}:y=main_h-overlay_h-${margin}:format=rgb:eof_action=repeat[marked]`,
    );
    mapLabel = '[marked]';
  }
  const graph = filter.join(';');

  const mp4 = smoothMp4Path(out);
  const scriptPath = join(work, 'smooth-filter.txt');
  try {
    await writeFile(cmdPath, commands + '\n', 'utf8');
    await writeFile(scriptPath, graph, 'utf8');
    await run(ffmpeg, ['-hide_banner', '-loglevel', 'error', '-y',
      '-i', src,
      '-i', bgPng,
      '-i', maskPng,
      '-loop', '1', '-framerate', String(FPS), '-t', String(dur), '-i', cursorPng,
      '-loop', '1', '-framerate', String(FPS), '-t', String(dur), '-i', cursorPng,
      ...(watermark ? ['-i', watermark.path] : []),
      ...graphFileArgs(scriptPath),
      '-map', mapLabel, '-r', String(FPS), '-t', String(dur),
      mp4], { quiet, label, verbose });

    // The styled mp4 is already at output resolution; only resample the rate.
    // -f gif so `-o noext` / `-o clip.mp4` still produce a GIF at the requested path.
    await run(ffmpeg, ['-hide_banner', '-loglevel', 'error', '-y',
      '-i', mp4,
      '-vf', `fps=${GIF_FPS},split[a][b];[a]palettegen[p];[b][p]paletteuse=dither=bayer:bayer_scale=5`,
      '-loop', '0', '-f', 'gif', out], { quiet, label, verbose });
  } finally {
    await rm(scriptPath, { force: true });
    await rm(cmdPath, { force: true });
  }

  return { mp4, canvas: { w: CW, h: CH }, duration: dur };
}
