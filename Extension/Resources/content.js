// TLDR panel: reads the article (all its pages), asks for the summary (in sections only if the article is very long), shows it as plain text.
// Runs each time the toolbar button is clicked; a second click closes the panel.
(function () {
  'use strict';
  const api = typeof browser !== 'undefined' ? browser : chrome;
  const HOST_ID = 'tldr-extension-host';
  const old = document.getElementById(HOST_ID);
  if (old) { old.remove(); return; }

  // ---------- panel (shadow DOM; a constructed stylesheet is not subject to the page's style rules or CSP) ----------
  const host = document.createElement('div');
  host.id = HOST_ID;
  const shadow = host.attachShadow({ mode: 'closed' });
  const css = `
    :host { all: initial; }
    .panel { position: fixed; top: 16px; right: 16px; width: min(500px, calc(100vw - 32px)); max-height: calc(100vh - 32px);
      display: flex; flex-direction: column; z-index: 2147483647; box-sizing: border-box;
      font: 15px/1.5 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; color: #1d1d1f;
      background: #fbfbfd; border: 1px solid rgba(0,0,0,.14); border-radius: 14px; box-shadow: 0 12px 40px rgba(0,0,0,.28); }
    .bar { display: flex; align-items: center; gap: 8px; padding: 10px 12px 8px 16px; border-bottom: 1px solid rgba(0,0,0,.08); }
    .brand { font-weight: 700; letter-spacing: .04em; font-size: 13px; }
    .grow { flex: 1; }
    button { font: inherit; font-size: 13px; color: inherit; background: rgba(0,0,0,.06); border: 0; border-radius: 7px; padding: 4px 10px; cursor: pointer; }
    button:hover { background: rgba(0,0,0,.12); }
    button:focus-visible { outline: 2px solid #0a84ff; outline-offset: 1px; }
    .body { padding: 12px 16px 14px; overflow-y: auto; }
    .title { font-weight: 600; font-size: 16px; line-height: 1.3; margin: 0 0 8px; }
    .status { color: #6e6e73; font-size: 14px; }
    .summary { white-space: pre-wrap; overflow-wrap: anywhere; margin: 0; }
    .error { color: #b3261e; }
    .foot { padding: 8px 16px 10px; border-top: 1px solid rgba(0,0,0,.08); color: #6e6e73; font-size: 12px; }
    @media (prefers-color-scheme: dark) {
      .panel { color: #f5f5f7; background: #1c1c1e; border-color: rgba(255,255,255,.16); }
      .bar, .foot { border-color: rgba(255,255,255,.1); }
      button { background: rgba(255,255,255,.1); } button:hover { background: rgba(255,255,255,.18); }
      .status, .foot { color: #a1a1a6; } .error { color: #ff6961; }
    }`;
  try {
    const sheet = new CSSStyleSheet(); sheet.replaceSync(css); shadow.adoptedStyleSheets = [sheet];
  } catch (e) {
    const st = document.createElement('style'); st.textContent = css; shadow.appendChild(st);
  }
  const el = (tag, cls, text) => { const n = document.createElement(tag); if (cls) n.className = cls; if (text) n.textContent = text; return n; };
  const panel = el('div', 'panel'); panel.setAttribute('role', 'dialog'); panel.setAttribute('aria-label', 'TLDR summary');
  const bar = el('div', 'bar');
  const copyBtn = el('button', '', 'Copy'); copyBtn.hidden = true;
  const closeBtn = el('button', '', 'Close');
  bar.append(el('span', 'brand', 'TLDR'), el('span', 'grow'), copyBtn, closeBtn);
  const body = el('div', 'body');
  const titleEl = el('p', 'title');
  const status = el('p', 'status', 'Reading the article…'); status.setAttribute('aria-live', 'polite');
  const summary = el('p', 'summary');
  body.append(titleEl, status, summary);
  const foot = el('div', 'foot'); foot.hidden = true;
  panel.append(bar, body, foot);
  shadow.appendChild(panel);
  document.documentElement.appendChild(host);

  let closed = false;
  const close = () => { closed = true; host.remove(); document.removeEventListener('keydown', onKey, true); };
  const onKey = (e) => { if (e.key === 'Escape') close(); };
  document.addEventListener('keydown', onKey, true);
  closeBtn.addEventListener('click', close);
  copyBtn.addEventListener('click', async () => {
    try { await navigator.clipboard.writeText((titleEl.textContent ? titleEl.textContent + '\n\n' : '') + summary.textContent); copyBtn.textContent = 'Copied'; }
    catch (e) { copyBtn.textContent = 'Copy failed'; }
    setTimeout(() => { copyBtn.textContent = 'Copy'; }, 1500);
  });
  closeBtn.focus();

  const fail = (text) => { status.textContent = text; status.className = 'status error'; };
  const ask = (payload) => new Promise((resolve) => {
    try { api.runtime.sendMessage({ tldr: payload }, (r) => resolve(r || { error: 'No reply from TLDR.' })); }
    catch (e) { resolve({ error: String(e && e.message ? e.message : e) }); }
  });

  // ---------- read, then summarise ----------
  (async () => {
    let art;
    try {
      art = await TLDRExtract.collect(document, location.href, {
        onPage: (n) => { status.textContent = 'Reading the article… page ' + n; },
      });
    } catch (e) { fail('This page could not be read.'); return; }
    if (closed) return;
    titleEl.textContent = art.title;
    if (art.chars < 400) { fail('There is no article on this page to summarise (too little text found).'); return; }

    const text = art.blocks.join('\n');
    status.textContent = 'Summarising…';
    const plan = await ask({ op: 'split', title: art.title, text: text });
    if (closed) return;
    if (plan.error) { fail(plan.error); return; }
    const sections = plan.sections || [text];
    let r;
    if (sections.length === 1) {
      r = await ask({ op: 'whole', title: art.title, text: sections[0] });
    } else {                                   // a long article: notes per section, then the summary from the notes
      const notes = [];
      for (let i = 0; i < sections.length; i++) {
        status.textContent = 'Reading a long article… section ' + (i + 1) + ' of ' + sections.length;
        const n = await ask({ op: 'part', title: art.title, text: sections[i], index: i + 1, count: sections.length });
        if (closed) return;
        if (n.error) { fail(n.error); return; }
        notes.push(n.notes);
      }
      status.textContent = 'Writing the summary…';
      r = await ask({ op: 'final', title: art.title, notes: notes });
    }
    if (closed) return;
    if (r.error) { fail(r.error); return; }
    status.hidden = true;
    summary.textContent = r.summary;
    copyBtn.hidden = false;
    const words = art.blocks.join(' ').split(/\s+/).length;
    foot.textContent = (art.pages > 1 ? art.pages + ' pages · ' : '') + words.toLocaleString() + ' words read · ' +
      (art.others ? 'main article only (' + art.others + ' other ' + (art.others === 1 ? 'article' : 'articles') + ' on the page ignored) · ' : '') +
      'summarised on this Mac';
    foot.hidden = false;
  })();
})();
