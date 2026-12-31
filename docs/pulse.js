// The heavy rule under the headline is a heart monitor. A beat runs along it, green while it passes, and it beats faster
// the harder the demo Mac below is working.
(() => {
  const canvas = document.getElementById('pulse');
  if (!canvas) return;
  const ctx = canvas.getContext('2d');
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const PAPER = '245,245,241', GREEN = '98,210,111';
  let W = 0, H = 0, base = 0, unit = 0, height = 0, thick = 4, at = 0, last = 0, rest = .6;

  // One heartbeat in units of its width: a small P wave, the sharp QRS, a broad T wave.
  const bell = (x, m, s) => Math.exp(-((x - m) ** 2) / (2 * s * s));
  const beat = u => .13 * bell(u, -.95, .12) - .13 * bell(u, -.21, .05) + bell(u, 0, .05) - .42 * bell(u, .17, .055) + .25 * bell(u, .8, .17);

  function size() {
    const dpr = Math.min(2, devicePixelRatio || 1);
    W = canvas.clientWidth; H = canvas.clientHeight;
    canvas.width = W * dpr; canvas.height = H * dpr;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    thick = W < 700 ? 4 : 6;
    base = H * .72; height = H * .5; unit = Math.max(46, Math.min(104, W * .085));
  }

  function draw(x) {
    ctx.clearRect(0, 0, W, H);
    const room = Math.max(0, Math.min(1, (x - unit * 1.2) / unit, (W - unit * 1.2 - x) / unit)), ease = room * room * (3 - 2 * room);
    ctx.beginPath();
    ctx.moveTo(0, base);
    const from = Math.max(0, x - unit * 1.6), to = Math.min(W, x + unit * 1.6);
    for (let i = from; i <= to; i += 1.5) ctx.lineTo(i, base - beat((i - x) / unit) * height * ease);
    ctx.lineTo(W, base);
    const color = ctx.createLinearGradient(0, 0, W, 0), stop = (p, c) => color.addColorStop(Math.max(0, Math.min(1, p / W)), c);
    const mix = (a, b, k) => a.split(',').map((v, i) => Math.round(+v + (b.split(',')[i] - v) * k)).join();
    const green = `rgb(${mix(PAPER, GREEN, ease)})`, paper = `rgb(${PAPER})`;
    stop(0, paper); stop(x - unit * 2.6, paper); stop(x - unit * .5, green); stop(x + unit * .5, green); stop(x + unit * 1.2, paper); stop(W, paper);
    ctx.strokeStyle = color; ctx.lineWidth = thick; ctx.lineJoin = 'round';
    ctx.stroke();
  }

  size();
  let running = false;
  addEventListener('resize', () => { size(); if (still || !running) draw(W * .72); });
  if (still) return draw(W * .72);
  const frame = now => {
    if (!running) return;
    const dt = Math.min(.05, (now - last) / 1000); last = now;
    if (rest > 0) rest -= dt; else at += dt * Math.max(300, W * .42);
    if (at > W) { at = 0; const cpu = window.VitalsLive?.panels.hero?.sim.cpu ?? 34; rest = Math.max(.1, 1.3 - cpu / 70); }
    draw(at);
    requestAnimationFrame(frame);
  };
  new IntersectionObserver(([e]) => {
    if (e.isIntersecting && !running) { running = true; last = performance.now(); requestAnimationFrame(frame); }
    else if (!e.isIntersecting) running = false;
  }).observe(canvas);
})();
