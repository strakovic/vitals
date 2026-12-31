// The page around the live panels: the Mac screen, the slow Mac, the tour, and small things like the Copy button.
(() => {
  const { Panel, Sim, menuBar, labelHTML, panels } = window.VitalsLive;
  const $ = s => document.querySelector(s), $$ = s => [...document.querySelectorAll(s)];
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;

  // ---------- Small things ----------
  $$('[data-copy]').forEach(button => button.addEventListener('click', async () => {
    try { await navigator.clipboard.writeText(button.dataset.copy); button.textContent = 'Copied'; } catch { button.textContent = 'Select it'; }
    setTimeout(() => button.textContent = 'Copy', 1600);
  }));
  const clock = () => $$('[data-clock]').forEach(n => n.textContent = new Date().toLocaleString('en-US', { weekday: 'short', hour: 'numeric', minute: '2-digit' }).replace(',', ''));
  clock(); setInterval(clock, 15000);
  new IntersectionObserver(([e]) => $('#nav').classList.toggle('scrolled', !e.isIntersecting)).observe($('h1'));
  document.documentElement.classList.add('js');           // from here on the page may hide what comes in with a scroll
  const seen = new IntersectionObserver(entries => entries.forEach(e => { if (e.isIntersecting) { e.target.classList.add('in'); seen.unobserve(e.target); } }), { rootMargin: '0px 0px -8% 0px' });
  $$('.rise').forEach(n => seen.observe(n));

  // Every panel is drawn at the app's own size, 392 points wide, and gets smaller where there is no room for that.
  function fit() {
    $$('[data-fit]').forEach(box => {
      const panel = box.querySelector('.v');
      if (!panel) return;
      const wide = box.dataset.fit === 'height' ? box.parentElement.clientWidth : box.closest('.mac').clientWidth - 24, tall = box.dataset.fit === 'height' ? innerHeight - 64 - 48 : Infinity;
      const scale = Math.min(1, wide / 392, tall / panel.offsetHeight);
      panel.style.transform = scale < 1 ? `scale(${scale})` : '';
      box.style.width = 392 * scale + 'px'; box.style.height = panel.offsetHeight * scale + 'px';
    });
  }

  // ---------- The panel under the menu bar ----------
  const item = $('#item'), hang = $('#hang'), mac = $('#mac');
  panels.hero = new Panel($('#hero'), { menubar: item });
  item.dataset.flips = '1';
  function open(on) {
    hang.classList.toggle('closed', !on); item.classList.toggle('open', on); item.setAttribute('aria-expanded', on);
    if (on && panels.hero.page !== 'main') panels.hero.go('main');            // the app opens on its first page too
  }
  const toggle = () => open(hang.classList.contains('closed'));
  item.addEventListener('click', toggle);
  item.addEventListener('keydown', e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); toggle(); } });
  // Like in the app: a click next to it closes it. Here only inside this Mac, the rest of the page is yours.
  mac.addEventListener('pointerdown', e => { if (!hang.contains(e.target) && !item.contains(e.target) && !e.target.closest('.try')) open(false); });
  document.addEventListener('keydown', e => { if (e.key === 'Escape' && !hang.classList.contains('closed') && hang.contains(document.activeElement)) { open(false); item.focus(); } });
  /// It hangs under the middle of its item, as far as the screen allows.
  function place() {
    if (innerWidth <= 1020) { hang.style.right = ''; return; }
    const m = mac.getBoundingClientRect(), i = item.getBoundingClientRect();
    hang.style.right = Math.max(10, m.right - (i.left + i.width / 2) - 196) + 'px';
  }

  // ---------- The slow Mac: a small film that a visitor can take over ----------
  const night = $('#night'), card = $('#card'), typed = $('#typed'), point = $('#point'), label = $('#small .v-help'), bar = $('#night-item');
  const sim = new Sim();
  let told = null, run = 0, yours = false;
  sim.listeners.push(() => {
    menuBar(bar, sim, sim.warns);
    if (sim.help !== told) {
      told = sim.help;
      if (told) label.innerHTML = labelHTML(told);
      card.classList.toggle('away', !told);
    }
  });
  const CALM = '<b>&gt; run all tests and fix what fails</b>\n\nReading the checkout tests.\n';
  const TESTS = ['Running 12 test workers', '  cart totals', '  shipping rates', '  coupons and gift cards', '  tax for 27 countries', '  payment retries'];
  const lines = n => CALM + '\n' + TESTS.slice(0, n).join('\n') + '\n';
  const type = (html, caret = true) => typed.innerHTML = html + (caret ? '<span class="caret"></span>' : '');

  const wait = (ms, id) => new Promise((done, stop) => setTimeout(() => id === run ? done() : stop(), ms));
  function aim(node) {
    const s = night.getBoundingClientRect(), r = node.getBoundingClientRect();
    point.style.transform = `translate(${r.left - s.left + r.width * .55}px, ${r.top - s.top + r.height * .55}px)`;
  }
  async function film() {
    const id = ++run;
    try {
      while (true) {
        yours = false; sim.calm(); point.classList.remove('on');
        point.style.transform = `translate(${night.clientWidth * .42}px, ${night.clientHeight * .82}px)`;
        const words = 'run all tests and fix what fails';
        for (let i = 0; i <= words.length; i++) { type(`<b>&gt; ${words.slice(0, i)}</b>`); await wait(34 + (i % 5) * 9, id); }
        await wait(500, id); type(CALM); await wait(1100, id);
        sim.load('tests');
        for (let i = 1; i <= TESTS.length; i++) { type(lines(i)); await wait(720, id); }
        sim.slow('tests');
        await wait(1900, id);
        if (!yours) {
          point.classList.add('on'); aim(label.querySelector('[data-help=main]'));
          await wait(1250, id);
          const button = label.querySelector('[data-help=main]');
          if (!yours && button) { button.classList.add('press'); await wait(180, id); if (!yours) press('main'); }
        }
        await wait(1500, id); point.classList.remove('on');
        await wait(9000, id);
        while (night.matches(':hover') && sim.help) await wait(700, id);      // somebody is still reading
        sim.tell(null); sim.chats.forEach(c => c.paused = false); type(lines(6) + '\n<b>All 214 tests pass.</b>\n');
        await wait(4200, id);
      }
    } catch { /* out of sight, or started again */ }
  }
  function press(which) {
    sim.help?.[which]?.[1]();
    if (sim.chats.find(c => c.id === 'tests').paused) type(lines(6), false);
    if (still) for (let i = 0; i < 4; i++) sim.step();       // no timer runs then, so the numbers come down here
  }
  label.addEventListener('click', e => { const b = e.target.closest('[data-help]'); if (b) { yours = true; point.classList.remove('on'); press(b.dataset.help); } });
  $('#open-vitals').addEventListener('click', () => { open(true); mac.scrollIntoView({ behavior: still ? 'auto' : 'smooth', block: 'center' }); });
  if (still) {                                          // one still picture of the moment that matters
    type(lines(6), false); sim.load('tests'); for (let i = 0; i < 8; i++) sim.step(); sim.slow('tests');
  } else {
    let steps;
    new IntersectionObserver(([e]) => {
      clearInterval(steps); run++;
      if (e.isIntersecting) { steps = setInterval(() => document.hidden || sim.step(), 650); film(); }
    }, { threshold: .25 }).observe(night);
  }

  // ---------- The tour: the chapter in the middle of the window puts the panel on its page ----------
  const walk = $('#walk'), chapters = $$('.ch'), guide = panels.guide = new Panel($('#guide'));
  let on = null;
  function chapter(c) {
    if (c === on) return;
    on = c;
    chapters.forEach(o => o.classList.toggle('on', o === c));
    guide.sim.awake = c.dataset.awake || 'off';
    guide.show(c.dataset.state, c.dataset.part);
  }
  walk.classList.add('live');
  chapter(chapters[0]);
  const middle = new IntersectionObserver(entries => entries.forEach(e => { if (e.isIntersecting) chapter(e.target); }), { rootMargin: '-48% 0px -48% 0px' });
  chapters.forEach(c => middle.observe(c));

  const layout = () => { fit(); place(); };
  addEventListener('resize', layout);
  document.fonts?.ready.then(layout);
  layout();
})();
