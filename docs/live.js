// A working copy of Vitals for the website: a small simulated Mac, and the app's pages on top of it.
// Names, sizes and sentences are the ones the app uses. Every panel on the page has a Mac of its own.
(() => {
  const SERIF_NAMES = { cpu: 'CPU', gpu: 'GPU', ram: 'Memory', temp: 'Temperature', power: 'Power', net: 'Network', disk: 'Disk', battery: 'Battery' };
  const SHORT = { ...SERIF_NAMES, temp: 'Temp' };
  const RAM = 16;
  const CLOSED_FOR = 45;          // seconds until something you closed in the demo is open again

  const APPS = [
    { id: 'claude', name: 'Claude Code', agent: true },
    { id: 'xcode', name: 'Xcode', cpu: 8, gpu: 3, mem: 3.1, why: 'runs other programs' },
    { id: 'figma', name: 'Figma', cpu: 4, gpu: 12, mem: 1.4, why: 'not used for 9 h', tick: true },
    { id: 'safari', name: 'Safari', cpu: 3, gpu: 4, mem: 1.9, why: 'used 12 min ago' },
    { id: 'codex', name: 'Codex', agent: true },
    { id: 'macos', name: 'macOS', cpu: 2, gpu: 5, mem: 1.8, system: true },
    { id: 'docker', name: 'Docker', cpu: 1, gpu: 0, mem: 2.2, why: 'works in the background' },
    { id: 'spotify', name: 'Spotify', cpu: 1, gpu: 1, mem: .4, why: 'playing sound' },
    { id: 'mail', name: 'Mail', cpu: .2, gpu: 0, mem: .3, why: 'for messages' },
  ];
  const CHATS = [
    { id: 'ship', app: 'claude', name: 'Ship the onboarding flow', cpu: 8, mem: .62, busy: true },
    { id: 'tests', app: 'claude', name: 'Fix flaky checkout tests', cpu: 4, mem: .48, busy: true },
    { id: 'notes', app: 'claude', name: 'Write the release notes', cpu: .1, mem: .27 },
    { id: 'icons', app: 'claude', name: 'Redraw the icons', cpu: .1, mem: .23 },
    { id: 'api', app: 'codex', name: 'api-server', cpu: 3, mem: .2, busy: true },
  ];
  const HELPERS = { id: 'helpers', name: 'Idle helpers', mem: .18, cpu: 0, gpu: 0, why: 'Clock, Podcasts and 2 more', tick: true };

  // ---------- Numbers, the way the app writes them ----------
  const pct = v => Math.round(v) + '%';
  const rough = share => Math.round(share * 10) * 10 + '%';
  const gb = v => v < .977 ? Math.floor(v * 1024) + ' MB' : v.toFixed(1) + ' GB';
  const speed = kb => kb < 1000 ? Math.floor(kb) + ' KB/s' : (kb / 1024).toFixed(kb / 1024 < 9.95 ? 1 : 0) + ' MB/s';
  const rate = kb => kb < 1000 ? Math.floor(kb) + 'K' : (kb / 1024 < 9.95 ? (kb / 1024).toFixed(1) : Math.round(kb / 1024)) + 'M';
  const watts = w => w < 10 ? w.toFixed(1) + ' W' : Math.round(w) + ' W';
  const short = (name, most) => name.length <= most ? name : name.slice(0, most - 1).trim() + '…';
  const ago = s => s < 2 ? 'Now' : s < 60 ? `${s} s ago` : s % 60 ? `${Math.floor(s / 60)} min ${s % 60} s ago` : `${s / 60} min ago`;
  const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
  const wave = (seed, t) => Math.sin(t * .21 + seed) * .5 + Math.sin(t * .083 + seed * 2.3) * .35 + Math.sin(t * .47 + seed * 1.7) * .15;
  const seedOf = id => [...id].reduce((s, c) => (s * 31 + c.charCodeAt(0)) % 997, 7) / 40;

  // ---------- The simulated Mac ----------
  class Sim {
    constructor() {
      this.listeners = [];
      this.t = seedOf(String(Math.random())) * 10;
      this.apps = APPS.map(a => ({ ...a, c: a.cpu || 0, g: a.gpu || 0 }));
      this.chats = CHATS.map(c => ({ ...c, c: c.cpu }));
      this.awake = 'off'; this.lid = false; this.limit = 80; this.once = false;
      this.bar = ['cpu', 'gpu', 'ram', 'temp'];
      this.cpu = 34; this.gpu = 27; this.chip = 58; this.body = 32; this.mem = 10.8; this.loss = 0;
      this.whole = this.used();
      this.recent = []; this.help = null; this.lag = null; this.freed = [];
      for (let i = 0; i < 90; i++) this.step();
    }

    used() { return this.apps.reduce((s, a) => s + (a.away ? 0 : a.agent ? this.chatsIn(a).reduce((m, c) => m + c.mem, 0) : a.mem), 0); }
    chatsIn(app) { return this.chats.filter(c => c.app === app.id && !c.away); }
    get working() { return this.chats.filter(c => !c.away && c.busy && !c.paused).length; }

    step() {
      this.t++;
      for (const c of this.chats) {
        const aim = c.away || c.paused ? 0 : this.lag === c.id ? 72 + 3 * wave(3, this.t) : c.cpu * (1 + .8 * wave(seedOf(c.id), this.t * 1.6));
        c.c += (aim - c.c) * (c.paused || c.away ? 1 : .55);
      }
      for (const a of this.apps) {
        const s = seedOf(a.id);
        if (a.agent) { a.c = this.chatsIn(a).reduce((m, c) => m + c.c, 0); a.g = 0; continue; }
        a.c = a.away ? 0 : a.cpu * (1 + .6 * wave(s, this.t * 1.3));
        a.g = a.away ? 0 : a.gpu * (1 + .55 * wave(s + 4, this.t * 1.2));
      }
      const live = this.apps.filter(a => !a.away);
      this.cpu = Math.min(100, live.reduce((m, a) => m + a.c, 0) + 1);
      this.gpu = Math.min(100, live.reduce((m, a) => m + a.g, 0) + 2);
      this.mem = clamp(10.8 + (this.used() - this.whole) * .85, 3, RAM);
      this.chip += ((this.loss ? 92 : 44 + this.cpu * .42) - this.chip) * .2;
      this.body += ((this.loss ? 38 : 32) - this.body) * .06;
      this.power = 4 + this.cpu * .28 + this.gpu * .03;
      this.down = 2350 * (1 + .35 * wave(9, this.t)); this.up = 300 * (1 + .4 * wave(5, this.t));
      this.read = 9200 * (1 + .6 * wave(2, this.t)); this.write = 14000 * (1 + .6 * wave(6, this.t));
      this.recent.push({ cpu: this.cpu, gpu: this.gpu, ram: this.mem / RAM * 100 });
      if (this.recent.length > 90) this.recent.shift();
      for (const one of [...this.apps, ...this.chats]) if (one.away && --one.away <= 0) { one.away = 0; one.state = null; }
      this.changed();
    }
    changed() { this.listeners.forEach(f => f()); }

    // What you can do to it
    quit(one) {
      if (one.state) return;
      one.state = 'closing'; this.changed();
      setTimeout(() => {
        one.state = null; one.away = CLOSED_FOR; one.paused = false;
        if (one.agent) this.chats.filter(c => c.app === one.id).forEach(c => { c.away = CLOSED_FOR; c.paused = false; });
        else if (one.app && !this.chats.some(c => c.app === one.app && !c.away)) this.apps.find(a => a.id === one.app).away = CLOSED_FOR;
        if (this.lag === one.id) this.calm();
        this.changed();
      }, 1100);
    }
    pause(chat) { chat.paused = true; if (this.lag === chat.id) { this.lag = null; this.loss = 0; } this.changed(); }
    resume(chat) { chat.paused = false; this.changed(); }

    /// One chat takes the whole processor.
    load(id) {
      const chat = this.chats.find(c => c.id === id);
      Object.assign(chat, { away: 0, paused: false, state: null });
      this.apps.find(a => a.id === chat.app).away = 0;
      this.lag = id;
      return chat;
    }
    /// And the window that helps comes up.
    slow(id = 'ship') {
      const chat = this.load(id);
      chat.c = Math.max(chat.c, 66);
      this.loss = .3; this.chip = 90; this.body = 36;
      this.step();
      this.tell({
        headline: 'Your Mac is slow.', text: `About 30% slower from heat. The chat “${short(chat.name, 22)}” is using ${pct(chat.c)} of the CPU.`,
        main: ['Pause its work', () => this.pauseFromHelp(chat)], quiet: ['Not now', () => { this.tell(null); }],
      });
    }
    pauseFromHelp(chat) {
      const before = this.cpu, text = `“${short(chat.name, 22)}” waits. It goes on by itself in 5 minutes.`;
      const go = ['Continue', () => { this.resume(chat); this.tell(null); }, true];
      this.pause(chat);
      this.tell({ headline: 'Paused.', text, main: go });
      setTimeout(() => {
        if (this.help?.text !== text) return;
        this.tell({ headline: 'Paused.', text: `${text} CPU went from ${pct(before)} to ${pct(this.cpu)}.`, main: go });
        const last = this.help;
        setTimeout(() => { if (this.help === last) this.tell(null); }, 9000);
      }, 2600);
    }
    tell(message) { this.help = message; this.changed(); }
    /// The numbers in the menu bar turn around while there is a message, and for as long as a chat is paused.
    get warns() { return !!this.help || this.chats.some(c => c.paused && !c.away); }
    calm() { this.lag = null; this.loss = 0; this.help = null; this.chats.forEach(c => c.paused = false); this.changed(); }
    hot(on) { this.loss = on ? .2 : 0; if (on) { this.chip = 91; this.body = 37; } }

    barValue(m) {
      return { cpu: pct(this.cpu), gpu: pct(this.gpu), ram: pct(this.mem / RAM * 100), temp: Math.round(this.body) + '°', power: Math.round(this.power) + 'W', net: rate(this.down + this.up),
        disk: rate(this.read + this.write), battery: this.limit + '%', ai: `${this.working}/${this.chats.filter(c => !c.away).length}` }[m];
    }
    get awakeText() {
      if (this.awake === 'off' || (this.awake === 'working' && !this.working)) return this.awake === 'off' ? 'Sleeps as usual' : 'Off now, no chat is working';
      return this.lid ? 'On, you can close the lid' : 'On, but keep the lid open';
    }
  }

  // ---------- History: one curve for all time, so ranges agree with each other ----------
  const RANGES = [['15 min', 900, 'last 15 minutes'], ['1 hour', 3600, 'last hour'], ['6 hours', 21600, 'last 6 hours'], ['Day', 86400, 'last day'], ['Week', 604800, 'last week'], ['Month', 2592000, 'last month']];
  const CURVES = {
    cpu: [30, 13, 0, 100], gpu: [22, 9, 0, 100], ram: [64, 7, 0, 100], body: [32, 1.4, 20, 50], chip: [55, 6, 20, 100], power: [12, 4, 3, 60],
    down: [1800, 1500, 20, 9000], up: [260, 200, 5, 2000], read: [7000, 6000, 10, 60000], write: [9000, 8000, 10, 60000], battery: [80, 0, 0, 100],
  };
  function at(key, t, now, live, range, limit) {
    const hours = ((now - t) / 3600) % 24;
    if (hours > 9.5 && hours < 18) return null;                  // the Mac slept, and the line stops
    if (key === 'battery') return hours > 4 && hours < 6.4 ? limit - (hours - 4) * 14 : hours >= 6.4 && hours < 7.6 ? limit - 34 + (hours - 6.4) * 28 : limit;
    const [base, amp, lo, hi] = CURVES[key], s = seedOf(key) * 9;
    const curve = Math.sin(t / 5100 + s) * .45 + Math.sin(t / 1370 + s * 2) * .3 + Math.sin(t / 409 + s * 3) * .2 + Math.sin(t / 97 + s) * .12;
    const near = Math.exp(-(now - t) / (range * .025));          // ends where the live number is
    return clamp((base + amp * curve) * (1 - near) + live * near, lo, hi);
  }

  // ---------- Small pieces ----------
  const make = html => { const t = document.createElement('template'); t.innerHTML = html.trim(); return t.content.firstElementChild; };
  const put = (node, text) => { if (node.textContent !== text) node.textContent = text; };
  const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
  const bar = (node, share) => { node.style.width = Math.round(clamp(share, 0, 1) * 1000) / 10 + '%'; };
  const path = (values, w, h, x = i => i / (values.length - 1) * w) => {
    let d = '', pen = false;
    values.forEach((v, i) => { if (v == null) { pen = false; return; } d += `${pen ? 'L' : 'M'}${x(i).toFixed(1)} ${(1 + (h - 2) * (1 - clamp(v, 0, 1))).toFixed(1)}`; pen = true; });
    return d;
  };
  const words = (options, chosen, name, wide) => `<div class="v-words${wide ? ' wide' : ''}">${options.map(([v, t]) =>
    `<button type="button" data-${name}="${v}" class="${String(v) === String(chosen) ? 'on' : ''}" aria-pressed="${String(v) === String(chosen)}"><b>${t}</b><span aria-hidden="true">${t}</span></button>`).join('')}</div>`;
  const flip = (name, on, label) => `<button type="button" class="v-switch${on ? ' on' : ''}" data-flip="${name}" role="switch" aria-checked="${on}" aria-label="${label}"></button>`;
  const line = (title, right, { caption = '', share = 0, strong = false } = {}) =>
    `<div class="v-line"><div><span class="${strong ? 'strong' : ''}">${title}</span>${caption ? `<small>${caption}</small>` : ''}<i></i>${right}</div><hr style="--share:${share}"></div>`;
  const title = (name, back = true) => `<div class="v-title">${back ? `<button type="button" class="v-back" data-go="main" aria-label="Back"><svg viewBox="0 0 7 11"><path d="M6 1L1.5 5.5 6 10"/></svg><b>${name}</b></button>` : `<b>${name}</b>`}<i></i>`;

  // ---------- The panel ----------
  class Panel {
    constructor(el, { menubar } = {}) {
      this.el = el; this.sim = new Sim(); this.menubar = menubar;
      el.classList.add('v');
      el.setAttribute('role', 'group'); el.setAttribute('aria-label', 'Live demo of the Vitals panel');
      this.ticks = Object.fromEntries([...APPS, HELPERS].filter(a => !a.agent).map(a => [a.id, !!a.tick]));
      this.range = 1; this.open = {}; this.order = []; this.tidy = false; this.sims = true;
      this.on = { help: true, colors: true, shortcut: true, login: true, screen: false, hot: true };
      this.sim.listeners.push(() => this.update());
      el.addEventListener('click', e => this.click(e));
      this.go('main');
      new IntersectionObserver(([e]) => {
        clearInterval(this.timer);
        if (e.isIntersecting) this.timer = setInterval(() => document.hidden || this.sim.step(), 1000);
      }, { rootMargin: '80px' }).observe(el);
    }

    /// The tour asks for a page, and for the part of it that the text is about.
    show(state, part) {
      this.sim.calm();
      if (state === 'slow') { this.sim.hot(false); this.go('main'); this.sim.slow(); }
      else if (state === 'heat') { this.sim.hot(true); this.go('temp'); }
      else this.go(state);
      this.el.dataset.part = part || '';
    }

    go(page) {
      this.page = page; this.hover = null; this.el.dataset.part = '';
      this.el.innerHTML = '';
      this[page === 'main' ? 'buildMain' : page === 'boost' ? 'buildBoost' : page === 'settings' ? 'buildSettings' : 'buildHistory']();
      this.update();
    }
    q(s) { return this.el.querySelector(s); }
    add(html) { const n = make(html); this.el.append(n); return n; }

    update() {
      if (!this.page) return;
      this.updateBar();
      if (this.page === 'main') this.updateMain();
      else if (this.page === 'boost') this.updateBoost();
      else if (this.page === 'settings') this.updateSettings();
      else this.updateHistory();
    }

    click(e) {
      const hit = name => e.target.closest(`[data-${name}]`)?.dataset[name];
      const sim = this.sim;
      let v;
      // A new page has new buttons, so the focus of a keyboard goes on to one of them.
      const focus = s => this.q(s)?.focus({ preventScroll: true });
      if (v = hit('go')) { this.go(v); return focus(v === 'main' ? '[data-go="settings"]' : '.v-back'); }
      if (v = hit('awake')) { sim.awake = v; this.words('awake', v); return this.update(); }
      if (v = hit('help')) return sim.help?.[v]?.[1]();
      if (hit('continue')) { sim.chats.forEach(c => c.paused = false); return sim.changed(); }
      if (v = hit('do')) {
        const id = e.target.closest('[data-id]').dataset.id, one = [...sim.apps, ...sim.chats].find(a => a.id === id);
        return v === 'pause' ? sim.pause(one) : v === 'resume' ? sim.resume(one) : sim.quit(one);
      }
      if (v = hit('fold')) { this.open[v] = !this.open[v]; return this.update(); }
      if (v = hit('tick')) { this.ticks[v] = !this.ticks[v]; this.update(); return focus(`[data-tick="${v}"]`); }
      if (hit('boost')) return this.boost();
      if (hit('reopen')) { e.target.textContent = 'Opened'; e.target.disabled = true; return; }
      if (v = hit('range')) { this.range = +v; this.words('range', v); return this.update(); }
      if (v = hit('limit')) { sim.limit = +v; sim.once = false; this.rebuild(); return focus(`[data-limit="${v}"]`); }
      if (hit('once')) { sim.once = !sim.once; this.rebuild(); return focus('[data-once]'); }
      if (v = hit('every')) return this.words('every', v);
      if (v = hit('flip')) {
        const button = e.target.closest('button'), on = !button.classList.contains('on');
        button.classList.toggle('on', on); button.setAttribute('aria-checked', on);
        if (v.startsWith('bar-')) { const m = v.slice(4); sim.bar = on ? [...sim.bar, m] : sim.bar.filter(b => b !== m); }
        else if (v === 'lid') { sim.lid = on; }
        else if (v === 'tidy') this.tidy = on;
        else if (v === 'sims') this.sims = on;
        else this.on[v] = on;
        return this.update();
      }
    }
    words(name, value) {
      this.el.querySelectorAll(`[data-${name}]`).forEach(b => { const on = b.dataset[name] === String(value); b.classList.toggle('on', on); b.setAttribute('aria-pressed', on); });
    }
    rebuild() { this.go(this.page); }

    // ---------- First page ----------
    buildMain() {
      this.add(title('Vitals', false) + '<button type="button" class="v-word" data-go="settings">Settings</button><button type="button" class="v-act outline" data-go="boost">Boost</button></div>');
      const top = this.top = this.add('<div class="v-top" data-of="top"></div>');
      top.append(make('<hr class="r4">'));
      const row = m => `<button type="button" class="v-big ${m}" data-go="${m}" aria-label="${SERIF_NAMES[m]}, opens the history"><p><b>${SERIF_NAMES[m]}</b><small></small><i></i><strong></strong></p><hr><u></u></button>`;
      ['cpu', 'gpu', 'ram'].forEach(m => {
        const n = make(row(m));
        n.addEventListener('mouseenter', () => this.chart.dataset.focus = m);
        n.addEventListener('mouseleave', () => delete this.chart.dataset.focus);
        top.append(n);
      });
      this.chart = make('<div class="v-chart"><svg viewBox="0 0 352 40" aria-hidden="true"><path class="gpu"/><path class="ram"/><path class="cpu"/><line y1="0" y2="40"/></svg></div>');
      this.chart.addEventListener('pointermove', e => {
        const r = this.chart.getBoundingClientRect();
        this.hover = 89 - clamp(Math.round((e.clientX - r.left) / r.width * 89), 0, 89); this.update();
      });
      this.chart.addEventListener('pointerleave', () => { this.hover = null; this.update(); });
      top.append(this.chart, this.time = make('<div class="v-time"><span></span><i></i><em></em></div>'));

      this.label = this.add('<div class="v-help" data-of="top" hidden></div>');
      this.shortRow = this.add('<div class="v-short" data-of="top" hidden></div>');
      ['cpu', 'gpu', 'ram'].forEach(m => this.shortRow.append(make(`<button type="button" data-go="${m}"><span>${SERIF_NAMES[m]}</span><b></b></button>`)));

      this.add('<hr class="r2">');
      this.add('<div class="v-head" data-of="list"><b>Apps</b><i></i><span class="m">Memory</span><span class="g">GPU</span><b class="c">CPU</b></div>');
      this.list = this.add('<div class="v-list" data-of="list"><div></div></div>');
      this.list.addEventListener('mouseenter', () => this.holding = true);
      this.list.addEventListener('mouseleave', () => { this.holding = false; });
      this.rows = new Map(); this.sort(); this.since = 0; this.holding = false;
      this.add('<hr class="r2">');
      const quiet = this.quiet = this.add('<div class="v-quiet" data-of="quiet"></div>');
      ['temp', 'power', 'net', 'battery'].forEach(m => quiet.append(make(`<button type="button" data-go="${m}"><span>${SERIF_NAMES[m]}</span><b></b></button>`)));
      this.awake = this.add(`<div class="v-awake" data-of="awake"><p><b>Keep awake</b><small></small></p><i></i>${words([['off', 'Off'], ['working', 'While AI works'], ['always', 'Always']], this.sim.awake, 'awake')}</div>`);
    }

    sort() {
      const list = this.sim.apps.filter(a => !a.away || a.state).sort((a, b) => Math.round(b.c) - Math.round(a.c) || (b.mem || 0) - (a.mem || 0));
      const i = list.findIndex(a => a.agent && this.sim.chatsIn(a).some(c => c.busy && !c.paused));
      if (i > 2) list.splice(2, 0, list.splice(i, 1)[0]);
      this.order = list.map(a => a.id);
    }

    updateMain() {
      const sim = this.sim, help = sim.help;
      this.top.hidden = !!help; this.label.hidden = this.shortRow.hidden = !help;
      const past = this.hover == null ? null : sim.recent[sim.recent.length - 1 - this.hover];
      const now = past || { cpu: sim.cpu, gpu: sim.gpu, ram: sim.mem / RAM * 100 };
      if (help) {
        if (this.told !== help) {
          this.told = help;
          this.label.innerHTML = labelHTML(help);
        }
        [...this.shortRow.children].forEach((n, i) => put(n.lastChild, pct(now[['cpu', 'gpu', 'ram'][i]])));
      } else {
        this.told = null;
        ['cpu', 'gpu', 'ram'].forEach(m => {
          const n = this.top.querySelector('.' + m), small = n.querySelector('small');
          put(n.querySelector('strong'), pct(now[m])); bar(n.querySelector('u'), now[m] / 100);
          put(small, past ? '' : m === 'ram' ? `${sim.mem.toFixed(1)} of ${RAM} GB` : m === 'cpu' && sim.loss ? `about ${rough(sim.loss)} slower from heat` : '');
          small.classList.toggle('note', m === 'cpu' && !!sim.loss);
        });
        ['cpu', 'gpu', 'ram'].forEach(m => this.chart.querySelector('path.' + m).setAttribute('d', path(sim.recent.map(p => p[m] / 100), 352, 40)));
        const at = this.chart.querySelector('line');
        at.style.display = past ? '' : 'none';
        if (past) { const x = (89 - this.hover) / 89 * 352; at.setAttribute('x1', x); at.setAttribute('x2', x); }
        const paused = sim.chats.filter(c => c.paused && !c.away);
        const [left, , right] = this.time.children;
        put(left, past ? ago(this.hover) : 'Last 90 seconds'); left.className = past ? 'then' : '';
        if (this.time.dataset.n !== String(paused.length)) {
          this.time.dataset.n = paused.length;
          right.innerHTML = paused.length ? `${paused.length === 1 ? '1 chat is paused' : paused.length + ' chats are paused'} <button type="button" class="v-act word" data-continue="1">Continue</button>` : 'now';
        }
      }
      if (!this.holding && ++this.since >= 3) { this.sort(); this.since = 0; }
      this.updateList();
      const hot = !!sim.loss, values = [Math.round(sim.body) + '°' + (hot ? ', hot' : ''), watts(sim.power), speed(sim.down + sim.up), sim.limit + '%'];
      [...this.quiet.children].forEach((n, i) => { put(n.lastChild, values[i]); if (!i) n.classList.toggle('strong', hot); });
      put(this.awake.querySelector('small'), sim.awakeText);
    }

    updateList() {
      const sim = this.sim, box = this.list.firstChild, seen = new Set();
      let y = 0;
      const place = (key, html, height, fill) => {
        let n = this.rows.get(key);
        if (!n) { n = make(html); n.style.transform = `translateY(${y}px)`; this.rows.set(key, n); box.append(n); }
        if (n._y !== y) { n._y = y; n.style.transform = `translateY(${y}px)`; }
        fill(n); seen.add(key); y += height;
      };
      const known = this.order.map(id => sim.apps.find(a => a.id === id)).filter(a => !a.away || a.state);
      const late = sim.apps.filter(a => !a.away && !this.order.includes(a.id));
      for (const app of [...known, ...late]) {
        const chats = sim.chats.filter(c => c.app === app.id && (!c.away || c.state));
        const mem = app.agent ? sim.chatsIn(app).reduce((s, c) => s + c.mem, 0) : app.mem;
        place(app.id, `<div class="v-row" data-id="${app.id}"${app.system ? '' : ' tabindex="0"'}><p><b>${app.name}</b><i></i><span class="m"></span><span class="g"></span>${app.system ? '' : `<button type="button" class="v-act word stop" data-do="quit">${app.agent ? 'End all' : 'Quit'}</button>`}<strong class="c"></strong></p><hr><u></u></div>`, 28, n => {
          n.classList.toggle('closing', app.state === 'closing');
          put(n.querySelector('.m'), gb(mem)); put(n.querySelector('.g'), app.state ? 'Closing' : app.g >= .5 ? pct(app.g) : '');
          const c = n.querySelector('.c'); put(c, pct(app.c)); c.classList.toggle('zero', app.c < .5); bar(n.querySelector('u'), app.c / 100);
        });
        if (!app.agent) continue;
        const lively = chats.filter(c => c.busy || c.paused || c.state), resting = chats.length - lively.length;
        const open = this.open[app.id] || resting === 1;
        for (const chat of (open ? chats : lively).sort((a, b) => b.cpu - a.cpu)) {
          place(chat.id, `<div class="v-row chat" data-id="${chat.id}" tabindex="0"><p><b>${esc(chat.name)}</b><i></i><span class="acts"></span><strong class="c"></strong></p><hr><u></u></div>`, 24, n => {
            const mode = chat.state || (chat.paused ? 'paused' : 'runs'), acts = n.querySelector('.acts');
            if (n.dataset.mode !== mode) {
              n.dataset.mode = mode;
              acts.innerHTML = mode === 'closing' ? '<em>Ending</em>' : mode === 'paused' ? '<button type="button" class="v-act word" data-do="resume">Continue</button>'
                : `${chat.busy ? '<button type="button" class="v-act word" data-do="pause">Pause</button>' : ''}<button type="button" class="v-act word" data-do="quit">End</button>`;
            }
            n.classList.toggle('closing', mode === 'closing');
            const c = n.querySelector('.c'); put(c, chat.paused ? 'paused' : pct(chat.c)); c.classList.toggle('zero', !chat.paused && chat.c < .5); c.classList.toggle('dim', !!chat.paused);
            bar(n.querySelector('u'), chat.c / 100 * 352 / 336);
          });
        }
        if (resting > 1) place('more-' + app.id, `<button type="button" class="v-more" data-fold="${app.id}"></button>`, 24, n => put(n, open ? 'Show fewer' : lively.length ? `${resting} more chats` : `${resting} quiet chats`));
      }
      for (const [key, n] of this.rows) if (!seen.has(key)) { n.remove(); this.rows.delete(key); }
      box.style.height = y + 12 + 'px';
    }

    // ---------- Boost ----------
    buildBoost() {
      this.phase = null;
      this.add(title('Boost') + '</div>');
      this.add('<hr class="r4 in">');
      const bars = this.bars = this.add('<div class="v-bars"></div>');
      ['cpu', 'gpu', 'ram'].forEach(m => bars.append(make(`<div class="v-thick ${m}"><p><b>${SERIF_NAMES[m]}</b><small></small><i></i><strong></strong></p><hr><div><u></u><s></s></div></div>`)));
      this.add('<hr class="r2">');
      this.add('<div class="v-head"><b>Apps in the background</b><i></i><span>Memory</span></div>');
      this.list = this.add('<div class="v-list tall"><div class="flow"></div></div>');
      this.picks = make('<div></div>');
      const then = new Date(Date.now() - 69 * 60000).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
      this.list.firstChild.append(this.picks, make(`<div class="v-closed"><div class="v-head in"><b>Closed by Vitals</b></div>${line('Preview', '<button type="button" class="v-act word" data-reopen="1">Open</button>', { caption: 'at ' + then })}</div>`));
      this.add(line("Close apps you don't use", flip('tidy', this.tidy, "Close apps you don't use")));
      this.add(line('Close simulators when AI is quiet', flip('sims', this.sims, 'Close simulators when AI is quiet')));
      this.button = this.add('<button type="button" class="v-free" data-boost="1"></button>');
      this.pickKey = '';
    }

    get candidates() {
      return [...this.sim.apps.filter(a => !a.agent && !a.system && (!a.away || a.state)), ...(this.sim.helpersGone ? [] : [HELPERS])].sort((a, b) => b.mem - a.mem);
    }

    updateBoost() {
      const sim = this.sim, list = this.candidates, ticked = list.filter(a => this.ticks[a.id] && !a.state);
      const back = ticked.reduce((s, a) => s + a.mem, 0);
      const key = list.map(a => a.id + (a.state || '') + this.ticks[a.id]).join();
      if (key !== this.pickKey) {
        this.pickKey = key;
        this.picks.innerHTML = list.map(a => `<button type="button" class="v-pick${a.state ? ' closing' : ''}" data-tick="${a.id}" role="checkbox" aria-checked="${this.ticks[a.id]}"><p><em class="${this.ticks[a.id] ? 'on' : ''}"></em><b>${a.name}</b><small>${a.why}</small><i></i><span>${a.state ? 'Closing' : gb(a.mem)}</span></p><hr style="--share:${a.mem / RAM}"></button>`).join('');
      }
      const free = { cpu: ticked.reduce((s, a) => s + (a.c || 0), 0), gpu: ticked.reduce((s, a) => s + (a.g || 0), 0), ram: back / RAM * 100 };
      const now = { cpu: sim.cpu, gpu: sim.gpu, ram: sim.mem / RAM * 100 };
      ['cpu', 'gpu', 'ram'].forEach(m => {
        const n = this.bars.querySelector('.' + m), gone = Math.min(free[m], now[m]);
        put(n.querySelector('strong'), pct(now[m]));
        n.querySelector('u').style.width = now[m] - gone + '%'; n.querySelector('s').style.width = gone + '%';
        if (m === 'ram') put(n.querySelector('small'), back > 0 ? gb(back) + ' comes back' : `${sim.mem.toFixed(1)} of ${RAM} GB`);
      });
      put(this.button, this.phase || (back > 0 ? 'Free ' + gb(back) : 'Tick what to close'));
      this.button.disabled = !!this.phase || !back;
      this.button.classList.toggle('empty', !this.phase && !back);
    }

    boost() {
      const sim = this.sim, ticked = this.candidates.filter(a => this.ticks[a.id]);
      if (!ticked.length || this.phase) return;
      const back = ticked.reduce((s, a) => s + a.mem, 0) * .85;
      this.phase = 'Closing';
      ticked.forEach(a => a === HELPERS ? sim.helpersGone = true : sim.quit(a));
      setTimeout(() => {
        this.phase = gb(back) + ' is free again'; if (this.page === 'boost') this.update();
        setTimeout(() => { this.phase = null; if (this.page === 'boost') this.update(); }, 4500);
      }, 1900);
      setTimeout(() => sim.helpersGone = false, CLOSED_FOR * 1000);
      this.update();
    }

    // ---------- History ----------
    buildHistory() {
      const m = this.page, sim = this.sim;
      const spec = this.spec = {
        cpu: { keys: [['cpu', 'CPU']], f: pct, scale: [0, 100], top: 'cpu' }, gpu: { keys: [['gpu', 'GPU']], f: pct, scale: [0, 100], top: 'gpu' },
        ram: { keys: [['ram', 'Memory']], f: pct, scale: [0, 100], top: 'mem' }, temp: { keys: [['body', 'Mac'], ['chip', 'Chip']], f: v => Math.round(v) + '°', scale: [20, 100] },
        power: { keys: [['power', 'Power']], f: watts, scale: [0, 40], top: 'power' }, net: { keys: [['down', 'Download'], ['up', 'Upload']], f: speed, scale: [0, 5120] },
        disk: { keys: [['read', 'Read'], ['write', 'Written']], f: speed, scale: [0, 30720] }, battery: { keys: [['battery', 'Battery']], f: pct, scale: [0, 100] },
      }[m];
      this.add(title(SERIF_NAMES[m]) + '</div>');
      this.add('<hr class="r4 in">');
      this.add(`<div class="v-metrics">${words(Object.entries(SHORT), m, 'go', true)}</div>`);
      this.reads = spec.keys.map(([key]) => this.add(`<div class="v-big still ${m === 'cpu' ? 'cpu' : ''}"><p><b></b><small></small><i></i><strong></strong></p><hr><u></u></div>`));
      const tall = m === 'battery' ? 104 : 140;
      this.plot = this.add(`<div class="v-plot" style="height:${tall}px"><svg viewBox="0 0 306 ${tall}" aria-hidden="true">${m === 'battery' && sim.limit < 100 ? '<line class="limit" x1="0" x2="306"/>' : ''}${spec.keys.slice().reverse().map(([k], i) => `<path data-key="${k}" class="${m === 'cpu' ? 'cpu' : spec.keys.length > 1 && !i ? 'gpu' : 'ram'}"/>`).join('')}<line class="at" y1="0" y2="${tall}"/></svg><hr><hr><hr><span></span><span></span><span></span></div>`);
      this.tall = tall;
      this.plot.addEventListener('pointermove', e => {
        const r = this.plot.getBoundingClientRect();
        this.hover = clamp((e.clientX - r.left) / (r.width * 306 / 352), 0, 1); this.updateHistory();
      });
      this.plot.addEventListener('pointerleave', () => { this.hover = null; this.updateHistory(); });
      this.ends = this.add('<div class="v-ends"><span></span><i></i><span>now</span></div>');
      this.add(`<div class="v-metrics">${words(RANGES.map((r, i) => [i, r[0]]), this.range, 'range', true)}</div>`);
      this.add('<hr class="r2">');
      this.under = this.add('<div class="v-under"></div>');
      this.underKey = '';
    }

    updateHistory() {
      const { spec, sim } = this, m = this.page, [, range, last] = RANGES[this.range], now = Date.now() / 1000, n = 153;
      const live = { cpu: sim.cpu, gpu: sim.gpu, ram: sim.mem / RAM * 100, body: sim.body, chip: sim.chip, power: sim.power, down: sim.down, up: sim.up, read: sim.read, write: sim.write, battery: sim.limit };
      const times = Array.from({ length: n }, (_, i) => now - range * (1 - i / (n - 1)));
      const lines = Object.fromEntries(spec.keys.map(([k]) => [k, times.map(t => at(k, t, now, live[k], range, sim.limit))]));
      const [lo, hi] = spec.scale, part = v => v == null ? null : (v - lo) / (hi - lo);
      const clock = t => new Date(t * 1000).toLocaleString('en-US', range > 86400 ? { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' } : { hour: 'numeric', minute: '2-digit' });
      spec.keys.forEach(([k]) => this.plot.querySelector(`[data-key="${k}"]`).setAttribute('d', path(lines[k].map(part), 306, this.tall)));
      const limit = this.plot.querySelector('.limit');
      if (limit) { const y = this.tall * (1 - sim.limit / 100); limit.setAttribute('y1', y); limit.setAttribute('y2', y); }
      [...this.plot.querySelectorAll('span')].forEach((s, i) => put(s, spec.f([hi, (hi + lo) / 2, lo][i])));
      let i = null;
      if (this.hover != null) { i = Math.round(this.hover * (n - 1)); while (i < n - 1 && lines[spec.keys[0][0]][i] == null) i++; }
      const mark = this.plot.querySelector('.at');
      mark.style.display = i == null ? 'none' : '';
      if (i != null) { const x = i / (n - 1) * 306; mark.setAttribute('x1', x); mark.setAttribute('x2', x); }
      this.reads.forEach((row, j) => {
        const [k, name] = spec.keys[j], v = i == null ? live[k] : lines[k][i], when = i == null ? 'Now' : clock(times[i]);
        put(row.querySelector('b'), spec.keys.length > 1 ? name : when);
        put(row.querySelector('small'), spec.keys.length > 1 ? when : i != null && spec.top ? ['Claude Code', 'Xcode', 'Claude Code', 'Figma'][i % 16 >> 2] : '');
        put(row.querySelector('strong'), spec.f(v)); bar(row.querySelector('u'), spec.f === pct ? v / 100 : 0);
      });
      put(this.ends.firstChild, clock(now - range));

      // Under the chart. Rebuilt only when what it says changes.
      const key = [m, this.range, sim.once, sim.limit, Math.round(sim.loss * 10), i != null ? 'held' : m === 'battery' ? '' : Math.floor(now / 5)].join();
      if (key === this.underKey) return;
      if (i != null && this.under.childElementCount) return;
      this.underKey = key;
      if (m === 'battery') return this.under.innerHTML = this.batteryCare();
      if (m === 'temp') return this.under.innerHTML = this.heatCare(last);
      const [k, name] = spec.keys[0], all = lines[k].map((v, j) => [v, times[j]]).filter(p => p[0] != null), what = spec.keys.length > 1 ? ' ' + name.toLowerCase() : '';
      const most = all.reduce((a, b) => b[0] > a[0] ? b : a), least = all.reduce((a, b) => b[0] < a[0] ? b : a);
      const each = range > 86400 ? ' hour' : range > 900 ? ' minute' : '', comma = each && what ? ',' : '';
      const when = t => range > 86400 ? new Date(t * 1000).toLocaleString('en-US', { month: 'short', day: 'numeric', hour: 'numeric' }) : 'at ' + clock(t);
      const strong = v => `<strong>${v}</strong>`;
      let html = line('Average' + what, strong(spec.f(all.reduce((s, p) => s + p[0], 0) / all.length)))
        + line('Highest' + each + comma + what, strong(spec.f(most[0])), { caption: when(most[1]) }) + line('Lowest' + each + comma + what, strong(spec.f(least[0])), { caption: when(least[1]) }) + '<hr class="r2">';
      if (spec.top) {
        const users = {
          cpu: [['Claude Code', 11, pct, 100], ['Xcode', 8, pct, 100], ['Figma', 4, pct, 100], ['Safari', 3, pct, 100]], gpu: [['Figma', 11, pct, 100], ['macOS', 5, pct, 100], ['Safari', 4, pct, 100], ['Xcode', 3, pct, 100]],
          mem: [['Xcode', 3.1, gb, RAM], ['Docker', 2.2, gb, RAM], ['Safari', 1.9, gb, RAM], ['Claude Code', 1.6, gb, RAM]], power: [['Claude Code', 3.4, watts, 3.4], ['Xcode', 2.2, watts, 3.4], ['Figma', 1.7, watts, 3.4], ['Safari', .9, watts, 3.4]],
        }[spec.top];
        html += `<div class="v-head in"><b>Apps, ${last}</b><i></i><span>on average</span></div>` + users.map(([a, v, f, whole]) => line(a, `<span>${f(v)}</span>`, { share: v / whole, strong: true })).join('');
      } else {
        html += `<div class="v-head in"><b>In all, ${last}</b></div>` + spec.keys.map(([a, b]) => line(b, strong(gb(CURVES[a][0] * Math.min(range, range > 21600 ? range * .64 : range) / 1048576)))).join('');
      }
      this.under.innerHTML = html;
    }

    batteryCare() {
      const { limit, once } = this.sim, word = (name, t) => `<button type="button" class="v-act word" data-${name}="1">${t}</button>`;
      const says = once ? `Charging to 100% this once. After that it stops at ${limit}% again.` : limit < 100 ? `Protected. It stops charging at ${limit}% and stays cool.` : 'It charges to 100%. A limit makes it last longer.';
      return `<div class="v-says">${says}</div>` + line('Stop charging at', words([80, 85, 90, 95, 100].map(v => [v, v === 100 ? 'Off' : v + '%']), limit, 'limit'))
        + (limit < 100 ? line('Charge to 100% once', word('once', once ? 'Cancel' : 'Start')) : '')
        + line('Tell me when it gets hot', flip('hot', this.on.hot, 'Tell me when it gets hot'), { caption: 'from 38 °C' })
        + line('Health', '<strong>93%</strong>', { caption: '5360 of 5760 mAh', share: .93 }) + line('Charge cycles', '<strong>212</strong>', { caption: 'of 1,000', share: .212 });
    }

    heatCare(last) {
      const loss = this.sim.loss, at = new Date(Date.now() - 6 * 60000).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
      const says = loss ? `Heat takes about ${rough(loss)} of the speed. Cooler air or less work gives it back.` : 'Cool enough. macOS sees no heat problem.';
      const lost = (name, v, caption) => line(name, v ? `<strong>${rough(v)}</strong>` : '<span>nothing</span>', { share: v, caption: v ? caption : '' });
      return `<div class="v-says">${says}</div><div class="v-head in"><b>Speed lost to heat</b><i></i><span>about</span></div>` + lost('Now', loss) + lost('On average, ' + last, loss ? .1 : 0) + lost(this.range === 0 ? 'The most' : this.range > 3 ? 'Worst hour' : 'Worst minute', loss ? .3 : .1, 'at ' + at)
        + '<p class="v-note">The Mac is measured at its battery, in the middle of its body. Under a fan that number goes down, but the chip can get hotter at first: with cooler air macOS lets it run faster again.</p>';
    }

    // ---------- Settings ----------
    buildSettings() {
      const sim = this.sim, all = ['cpu', 'gpu', 'ram', 'temp', 'power', 'net', 'disk', 'battery', 'ai'], names = { ...SERIF_NAMES, ai: 'Working chats' };
      const order = [...sim.bar, ...all.filter(m => !sim.bar.includes(m))];
      this.add(title('Settings') + '</div>');
      this.add('<hr class="r4 in">');
      const word = t => `<strong class="v-act word quiet">${t}</strong>`;
      this.add(`<div class="v-scroll"><div>
        <div class="v-head in"><b>Keep awake</b><i></i><span>${{ off: 'Off', working: 'While AI works', always: 'Always' }[sim.awake]}</span></div>
        ${line('Also with the lid closed', flip('lid', sim.lid, 'Also with the lid closed'))}
        <p class="v-note ruled">${sim.awake === 'off' ? 'Keep awake is off, so this does nothing yet. Choose “While AI works” on the first page.' : "AI goes on after you close the Mac. It still sleeps when it gets too hot, and on battery at 20% or after 5 minutes without internet. Don't put it in a bag while it works." + (sim.awake === 'always' ? ' When no AI is working, this needs the charger.' : '')}</p>
        ${line('Keep the screen on too', flip('screen', this.on.screen, 'Keep the screen on too'))}${line('Also while an app is open', word('Add app'))}
        <hr class="r2 flat"><div class="v-head in"><b>Menu bar</b></div>
        ${order.map(m => line(names[m], `<span class="dim" data-value="${m}"></span>${flip('bar-' + m, sim.bar.includes(m), names[m])}`)).join('')}
        <hr class="r2 flat"><div class="v-head in"><b>General</b></div>
        ${line('Open at login', flip('login', this.on.login, 'Open at login'))}${line('Warning colors in the menu bar', flip('colors', this.on.colors, 'Warning colors in the menu bar'))}
        ${line('Show help when the Mac is slow', flip('help', this.on.help, 'Show help when the Mac is slow'))}${line('Open with ⌃⌥⌘V from any app', flip('shortcut', this.on.shortcut, 'Open with a shortcut from any app'))}
        ${line('Update every', words([[1, '1 s'], [2, '2 s'], [5, '5 s']], 1, 'every'))}${line('Everything Vitals recorded', word('Export'))}${line('Activity Monitor', word('Open'))}${line('Vitals 1.3.0', word('Quit'))}
      </div></div>`);
    }
    updateSettings() { this.el.querySelectorAll('[data-value]').forEach(n => put(n, this.sim.barValue(n.dataset.value))); }

    // ---------- The menu bar item ----------
    updateBar() { if (this.menubar) menuBar(this.menubar, this.sim, this.sim.warns && this.menubar.dataset.flips); }
  }

  const labelHTML = help => `<h4>${help.headline}</h4><p>${esc(help.text)}</p><div>${help.main ? `<button type="button" class="${help.main[2] ? 'outline' : ''}" data-help="main">${help.main[0]}</button>` : ''}${help.quiet ? `<button type="button" class="quiet" data-help="quiet">${help.quiet[0]}</button>` : ''}</div>`;

  function menuBar(node, sim, reversed) {
    const label = { cpu: 'CPU', gpu: 'GPU', ram: 'RAM', temp: 'TEMP', power: 'PWR', battery: 'BAT', ai: 'AI' };
    const shown = sim.bar.length ? sim.bar : ['cpu'], key = shown.join();
    node.classList.toggle('reversed', !!reversed);
    if (node.dataset.key !== key) {
      node.dataset.key = key;
      node.innerHTML = shown.map(m => m === 'net' || m === 'disk' ? `<span class="two" data-m="${m}"><b></b><b></b></span>` : `<span data-m="${m}"><small>${label[m]}</small><b></b></span>`).join('');
    }
    node.querySelectorAll('[data-m]').forEach(n => {
      const m = n.dataset.m;
      if (n.classList.contains('two')) { put(n.children[0], (m === 'net' ? '↑' : 'R ') + rate(m === 'net' ? sim.up : sim.read)); put(n.children[1], (m === 'net' ? '↓' : 'W ') + rate(m === 'net' ? sim.down : sim.write)); return; }
      put(n.lastChild, sim.barValue(m));
      n.classList.toggle('red', m === 'cpu' && sim.cpu > 90); n.classList.toggle('orange', m === 'temp' && !!sim.loss); n.classList.toggle('green', m === 'ai' && sim.working > 0);
    });
  }

  window.VitalsLive = { Panel, Sim, menuBar, labelHTML, panels: {} };
})();
