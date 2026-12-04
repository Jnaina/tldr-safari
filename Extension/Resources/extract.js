// TLDR article extraction: text only, from the page's own DOM, plus the following pages of a multi-page article.
// Plain functions on a namespace object so the same file runs in the page (content script) and in tests.
(function (root) {
  'use strict';
  const BLOCKS = 'p, h2, h3, h4, li, blockquote, pre';
  const SKIP = 'nav, aside, footer, header, form, figure, figcaption, script, style, noscript, iframe, button, svg, ' +
               '[role="navigation"], [role="complementary"], [aria-hidden="true"], .ad, .ads, .advert, .advertisement, ' +
               '.related, .newsletter, .promo, .social, .share, .comments, #comments, .sidebar, .recirc, .paywall';
  const BOILER = /^(advertisement|share this|sign up|subscribe|read more|related:|most read|follow us|copy link|listen to this article|filed under|by signing up|skip to)/i;

  const norm = (s) => (s || '').replace(/\s+/g, ' ').trim();

  // Text blocks inside an element, skipping navigation, adverts and other page furniture.
  function blocksIn(el) { return nodesIn(el).map((x) => x.text); }

  function nodesIn(el) {
    const out = [];
    el.querySelectorAll(BLOCKS).forEach((n) => {
      if (n.closest(SKIP)) return;
      if (n.matches('li') && n.querySelector('p')) return;               // its <p> children are taken instead
      if (n.matches('p, li') && n.parentElement && n.parentElement.closest('blockquote')) return;   // the blockquote is taken
      const t = norm(n.textContent);
      if (!t || BOILER.test(t)) return;
      const links = Array.from(n.querySelectorAll('a')).reduce((a, x) => a + norm(x.textContent).length, 0);
      if (n.matches('li, p') && t.length < 400 && links > t.length * 0.6) return;   // a link list, not prose
      if (n.matches('p, li') && t.length < 25 && !/[.!?:"”]$/.test(t)) return;
      out.push({ text: t, node: n });
    });
    return out;
  }

  // ---------- pages that carry several articles (the one you opened first, then others tagged on below) ----------
  const STOP = new Set(['the', 'and', 'for', 'with', 'that', 'this', 'from', 'are', 'was', 'has', 'have', 'not', 'but',
                        'his', 'her', 'its', 'you', 'who', 'how', 'why', 'what', 'after', 'over', 'into', 'out', 'new',
                        'post', 'news', 'story', 'article', 'html', 'index', 'www']);
  const words = (s) => norm(s).toLowerCase().replace(/[’']/g, '').split(/[^a-z0-9]+/).filter((w) => w.length > 2 && !/^\d+$/.test(w) && !STOP.has(w));

  // Words of the address that name the article, e.g. /post/218551/white-house-staff-turns-on-stephen-miller.
  function slugWords(url) {
    let path = '';
    try { path = decodeURIComponent(new URL(url).pathname); } catch (e) { return []; }
    const segs = path.split('/').filter(Boolean).filter((x) => /[a-z]/i.test(x));
    const last = segs.filter((x) => /[-_]/.test(x)).pop() || segs.pop() || '';
    return words(last.replace(/\.[a-z]{2,5}$/i, ''));
  }

  const NOT_HEADLINE = 'nav, aside, footer, [role="navigation"], [role="complementary"], [aria-hidden="true"]';

  // The headline of the article this address is for: the heading that matches the page title and the address best.
  function mainHeading(doc, url) {
    const og = doc.querySelector('meta[property="og:title"]');
    const titles = [norm(og && og.getAttribute('content')), norm(doc.title)].filter(Boolean).map((t) => t.toLowerCase());
    const slug = slugWords(url);
    let best = null, top = 0;
    Array.from(doc.querySelectorAll('h1, h2')).forEach((h, i) => {
      if (h.closest(NOT_HEADLINE)) return;
      const t = norm(h.textContent).toLowerCase();
      if (t.length < 8) return;
      let sc = 0;
      if (titles.some((x) => x === t || (t.length > 15 && (x.includes(t) || t.includes(x))))) sc += 10;
      if (slug.length) { const hw = new Set(words(t)); sc += 5 * slug.filter((w) => hw.has(w)).length / slug.length; }
      if (h.tagName === 'H1') sc += 2;
      sc -= i * 0.001;                                   // earlier wins a tie
      if (sc > top) { top = sc; best = h; }
    });
    return top >= 2 ? best : null;
  }

  // Is heading h (after the main headline H) the headline of ANOTHER article on the same page?
  // Evidence, any one of:
  //  - the two headlines sit in parallel containers (same tag and class, side by side), each with its own text:
  //    the usual shape of a feed of articles;
  //  - h is dressed as a headline like H (they share a class named for it, e.g. "article-headline") or is a second h1,
  //    and real text follows it.
  // A shared styling class alone is not evidence (utility classes such as "font-bold" are on everything), and
  // neither is a linked heading inside the article (a video or newsletter box).
  const HEADLINE_CLASS = /(headline|hed|title)/i;
  function unitOf(h, other) {          // the largest container of h that does not also hold `other`
    let u = h;
    while (u.parentElement && !u.parentElement.contains(other)) u = u.parentElement;
    return u;
  }
  function isPeerHeadline(h, H, url) {
    if (h === H || !(H.compareDocumentPosition(h) & 4)) return false;        // 4 = h comes after H
    if (h.closest(NOT_HEADLINE) || norm(h.textContent).length < 8) return false;
    const uH = unitOf(H, h), uB = unitOf(h, H);
    if (uH === H || uB === h) {
      // headlines that are direct siblings of the text: no containers to compare, fall through to the class test
    }
    const bodyAfter = uB !== h ? nodesIn(uB).map((x) => x.text).join(' ').length : 0;
    const parallel = uH !== H && uB !== h && uH.tagName === uB.tagName && uH.className === uB.className &&
                     bodyAfter >= 300 && nodesIn(uH).map((x) => x.text).join(' ').length >= 300;
    if (parallel) return true;
    if (h.tagName === 'H3') return false;
    const dressed = Array.from(h.classList).some((c) => HEADLINE_CLASS.test(c) && H.classList.contains(c));
    return (dressed || h.tagName === 'H1') && bodyAfter >= 300;
  }

  // The headline of the NEXT article on the page, if this page strings several articles together.
  function nextHeadline(doc, H, url) {
    return Array.from(doc.querySelectorAll('h1, h2, h3')).find((h) => isPeerHeadline(h, H, url)) || null;
  }

  // Blocks of the main article only: what lies between its headline and the next article's headline.
  function mainArticleBlocks(doc, url) {
    const H = mainHeading(doc, url);
    if (!H) return null;
    const B = nextHeadline(doc, H, url);
    if (!B) return null;
    let scope = H.parentElement;
    while (scope && !scope.contains(B)) scope = scope.parentElement;
    if (!scope) return null;
    const between = (n) => (H.compareDocumentPosition(n) & 4) && !H.contains(n) && (B.compareDocumentPosition(n) & 2) && !n.contains(B);
    const items = nodesIn(scope).filter((x) => between(x.node));
    if (items.map((x) => x.text).join(' ').length < 300) return null;       // not a real article body: use the normal way
    // one per other article: several headings (headline, sub-headline) can sit in the same article
    const others = new Set(Array.from(doc.querySelectorAll('h1, h2, h3')).filter((h) => isPeerHeadline(h, H, url)).map((h) => unitOf(h, H))).size;
    return { blocks: items.map((x) => x.text), within: between, heading: norm(H.textContent), others: Math.max(1, others) };
  }

  // The element that holds the article: the one whose paragraphs carry the most text.
  function bestContainer(doc) {
    const named = doc.querySelector('[itemprop="articleBody"], article [class*="story-text"], [class*="article-body"], ' +
                                    '[class*="articleBody"], [class*="article__body"], [class*="story-body"], [class*="post-content"], [class*="entry-content"]');
    const score = new Map();
    doc.querySelectorAll('p').forEach((p) => {
      if (p.closest(SKIP)) return;
      const len = norm(p.textContent).length;
      if (len < 60) return;
      let el = p.parentElement, w = 1;
      for (let i = 0; el && i < 4; i++, el = el.parentElement, w *= 0.6) {
        score.set(el, (score.get(el) || 0) + len * w);
      }
    });
    let best = null, top = 0;
    score.forEach((v, el) => {
      if (el === doc.body || el === doc.documentElement) v *= 0.5;
      if (el.matches && el.matches('article, main, [role="main"]')) v *= 1.25;
      if (v > top) { top = v; best = el; }
    });
    const textLen = (el) => blocksIn(el).join(' ').length;
    if (named && (!best || textLen(named) >= textLen(best) * 0.7)) best = named;
    best = best || doc.querySelector('article') || doc.querySelector('main') || doc.body;
    return widen(best, doc);
  }

  // Many sites split one article over several sibling blocks (adverts in between), so the best-scoring element
  // is only one piece. Step up to an ancestor while it adds a good amount of real paragraph text.
  function widen(el, doc) {
    let cur = el, curBlocks = blocksIn(cur);
    for (let anc = cur.parentElement, i = 0; anc && anc !== doc.documentElement && i < 8; anc = anc.parentElement, i++) {
      const have = new Set(curBlocks);
      const all = blocksIn(anc);
      const gained = all.filter((t) => !have.has(t));
      const gainLen = gained.join(' ').length, curLen = curBlocks.join(' ').length;
      if (gainLen < Math.max(200, curLen * 0.1)) continue;         // a wrapper, or only a few stray lines
      const avg = gained.length ? gainLen / gained.length : 0;
      if (avg < 80) break;                                         // short items: teasers, menus, captions
      cur = anc; curBlocks = all;
    }
    return cur;
  }

  function titleOf(doc) {
    const og = doc.querySelector('meta[property="og:title"]');
    const h1 = doc.querySelector('article h1, main h1, h1');
    return norm((h1 && h1.textContent) || (og && og.getAttribute('content')) || doc.title || '');
  }

  // url is the page's address; it is used to tell the main article from others tagged on below it.
  function extract(doc, url) {
    const main = url ? mainArticleBlocks(doc, url) : null;
    if (main) return { title: main.heading || titleOf(doc), blocks: main.blocks, within: main.within, others: main.others };
    const el = bestContainer(doc);
    return { title: titleOf(doc), blocks: el ? blocksIn(el) : [], within: null, others: 0 };
  }

  // The next page of a multi-page article (same site), or null. "View all / single page" wins over "next".
  // `within` (optional) limits the search to links inside the main article, on pages that carry several articles:
  // there a page-level rel="next" usually means the next article, so it is not followed.
  function nextPageUrl(doc, baseUrl, seen, within) {
    const here = new URL(baseUrl);
    const ok = (href) => {
      if (!href) return null;
      let u;
      try { u = new URL(href, baseUrl); } catch (e) { return null; }
      if (!/^https?:$/.test(u.protocol) || u.host !== here.host) return null;
      u.hash = '';
      const s = u.toString();
      const self = new URL(baseUrl); self.hash = '';
      return (s === self.toString() || seen.has(s)) ? null : s;
    };
    const relNext = within ? Array.from(doc.querySelectorAll('a[rel~="next"]')).find(within)
                           : doc.querySelector('link[rel~="next"], a[rel~="next"]');
    const label = (a) => norm(a.textContent || a.getAttribute('aria-label') || a.getAttribute('title') || '').toLowerCase();
    const anchors = Array.from(doc.querySelectorAll('a[href]')).filter((a) => !within || within(a));
    const all = anchors.find((a) => /^(view all|view as (one|single) page|single page|show all|read (the )?full (article|story)|all pages|print( this)?( article| page)?)$/.test(label(a)) &&
                                    !/print/.test(label(a)));
    if (all && ok(all.getAttribute('href'))) return { url: ok(all.getAttribute('href')), all: true };
    if (relNext && ok(relNext.getAttribute('href'))) return { url: ok(relNext.getAttribute('href')) };
    // a pager: "next", "next page", "continue reading", "›", "»", or the page number after the current one
    const next = anchors.find((a) => /^(next|next page|next ?[›»→>]+|[›»→]|continue( reading)?|continued( on next page)?|page suivante|siguiente|weiter)$/.test(label(a)) &&
                                     a.closest('[class*="pag"], [class*="Pag"], nav, [class*="next"], [class*="continu"], article, main'));
    if (next && ok(next.getAttribute('href'))) return { url: ok(next.getAttribute('href')) };
    const m = here.pathname.match(/(?:\/page\/|\/)(\d{1,2})\/?$/) || here.search.match(/[?&](?:page|p|pg)=(\d{1,2})/);
    const cur = m ? parseInt(m[1], 10) : 1;
    const numbered = anchors.find((a) => norm(a.textContent) === String(cur + 1) && a.closest('[class*="pag"], [class*="Pag"], nav'));
    if (numbered && ok(numbered.getAttribute('href'))) return { url: ok(numbered.getAttribute('href')) };
    return null;
  }

  // Whole article: this page plus up to maxPages following pages. onPage(n) reports progress.
  async function collect(doc, url, opts) {
    opts = opts || {};
    const maxPages = opts.maxPages || 10;
    const fetchPage = opts.fetchPage || (async (u) => {
      const r = await fetch(u, { credentials: 'include' });
      if (!r.ok) throw new Error('HTTP ' + r.status);
      return new DOMParser().parseFromString(await r.text(), 'text/html');
    });
    const first = extract(doc, url);
    let blocks = first.blocks.slice();
    const seenText = new Set(blocks);
    const seen = new Set();
    let pages = 1, d = doc, u = url, pageWithin = first.within;
    while (pages < maxPages) {
      const nx = nextPageUrl(d, u, seen, pageWithin);
      if (!nx) break;
      seen.add(nx.url);
      let nd;
      try { nd = await fetchPage(nx.url); } catch (e) { break; }
      const ex = extract(nd, nx.url);
      const more = ex.blocks.filter((b) => !seenText.has(b));
      if (nx.all) {                       // a single-page version: use it instead if it really is longer
        const full = ex.blocks;
        if (full.join(' ').length > blocks.join(' ').length * 1.2) { blocks = full; pages = 1; }
        break;
      }
      if (more.join(' ').length < 200) break;        // not a continuation (same text again, or an index page)
      more.forEach((b) => seenText.add(b));
      blocks = blocks.concat(more);
      pages += 1; d = nd; u = nx.url; pageWithin = ex.within;
      if (opts.onPage) opts.onPage(pages);
    }
    return { title: first.title, blocks: blocks, pages: pages, chars: blocks.join('\n').length, others: first.others };
  }

  // Pieces of about `size` characters, cut between paragraphs, for the summariser.
  function chunks(blocks, size) {
    size = size || 5000;
    const out = []; let cur = '';
    blocks.forEach((b) => {
      if (cur.length + b.length > size && cur) { out.push(cur); cur = ''; }
      if (b.length > size) { for (let i = 0; i < b.length; i += size) out.push(b.slice(i, i + size)); return; }
      cur += b + '\n';
    });
    if (cur) out.push(cur);
    return out;
  }

  root.TLDRExtract = { extract: extract, nextPageUrl: nextPageUrl, collect: collect, chunks: chunks,
                       mainHeading: mainHeading, nextHeadline: nextHeadline, slugWords: slugWords };
})(typeof globalThis !== 'undefined' ? globalThis : this);
