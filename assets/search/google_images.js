// Read the rendered Google Images page. Hosts poll this expression while the
// page loads; it never submits a search, refreshes a page or handles a CAPTCHA.
(() => {
  const result = (status, items) => JSON.stringify(items ? {status, items} : {status});
  if (location.pathname.startsWith('/sorry')) return result('captcha');
  if (location.hostname !== 'www.google.com' || location.pathname !== '/search') {
    return result(location.href === 'about:blank' ? 'pending' : 'unreadable');
  }
  const body = document.body;
  if (!body) return result('pending');
  const displayed = el => {
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && r.bottom > 0 && r.top < innerHeight &&
        r.right > 0 && r.left < innerWidth;
  };
  const text = body.innerText || '';
  if (document.querySelector('form[action*="/sorry/"], iframe[src*="/recaptcha/"]') ||
      /our systems have detected unusual traffic|시스템[이에서 ]+.*비정상적인 트래픽을 감지/i.test(text)) {
    return result('captcha');
  }
  const url = value => {
    if (!value) return null;
    try {
      const u = new URL(value, location.href);
      return /^https?:$/.test(u.protocol) && !u.username && !u.password ? u : null;
    } catch (_) { return null; }
  };
  const external = href => {
    let u = url(href);
    if (u?.hostname === location.hostname) {
      u = url(u.searchParams.get('imgrefurl') || u.searchParams.get('url') ||
          (u.pathname === '/url' && u.searchParams.get('q')));
    }
    if (!u || /(^|\.)(google\.com|gstatic\.com)$/.test(u.hostname)) return null;
    return u.href;
  };
  // The rendered grid's jsdata key points to a JSON image tuple in the page's
  // inline data table. Read that exact row, rather than opening eight previews
  // one at a time or confusing a related preview with the selected image.
  const gridItems = () => {
    const cards = [...document.querySelectorAll('[jsdata*="XZxcdf;"]')].slice(0,80);
    if (!cards.length) return [];
    const scripts = [...document.scripts].map(s => s.textContent || '')
        .filter(s => s.includes('"2003"') && s.length < 3000000);
    const rows = [], seen = new Set();
    const readRow = (text, key) => {
      const marker = JSON.stringify(key) + ':';
      let start = text.indexOf(marker);
      if (start < 0) return null;
      start += marker.length;
      while (/\s/.test(text[start] || '') && start < text.length) start++;
      if (text[start] !== '[') return null;
      let depth = 0, quoted = false, escaped = false;
      for (let i=start; i<Math.min(text.length,start+100000); i++) {
        const c=text[i];
        if (quoted) {
          if (escaped) escaped=false;
          else if (c==='\\') escaped=true;
          else if (c==='"') quoted=false;
        } else if (c==='"') quoted=true;
        else if (c==='[' || c==='{') depth++;
        else if (c===']' || c==='}') {
          if (--depth===0) {
            try { return JSON.parse(text.slice(start,i+1)); } catch (_) { return null; }
          }
        }
      }
      return null;
    };
    for (const card of cards) {
      const token = (card.getAttribute('jsdata') || '').split(/\s+/)
          .find(s=>s.startsWith('XZxcdf;'))?.split(';');
      if (!token?.[1] || !token[2]) continue;
      for (const script of scripts) {
        let row = readRow(script,token[2]);
        if (Array.isArray(row?.[1])) row=row[1];
        if (!Array.isArray(row) || row[1]!==token[1]) continue;
        const thumb=row[2], image=row[3], source=row[9]?.['2003'];
        if (!Array.isArray(image) || !Array.isArray(source) ||
            !(image[1]>0 && image[2]>0) || typeof source[3]!=='string') continue;
        const original=external(image[0]), link=external(source[2]);
        if (!original || !link || seen.has(original)) continue;
        seen.add(original);
        rows.push({original,link,title:source[3],thumbnail:url(thumb?.[0])?.href || original});
        break;
      }
      if (rows.length>=32) break;
    }
    return rows;
  };
  const visibleCards = () => [...document.images].filter(img => {
    const r = img.getBoundingClientRect();
    return r.width >= 72 && r.height >= 72 && displayed(img) && img.closest('button,[role=button],a');
  });
  const key = '__memeSnatcherImageResults';
  let state = window[key];
  if (!state) {
    const structured=gridItems();
    if (structured.length) return result('results',structured);
    // Explicit result-page messages only. The query, related-search chips and
    // publisher titles can themselves contain "no results".
    const cards = visibleCards();
    if (!cards.length) {
      if (document.readyState !== 'complete') return result('pending');
      const message = [...document.querySelectorAll('#topstuff,#search,#res,main,[role="main"]')]
          .map(el => el.innerText || '').join('\n');
      const lines = message.split(/\n/).map(s => s.trim());
      const noResults = lines.some(s => /^(?:No (?:image )?results (?:found|for)(?:\b|$)|(?:Your search .{1,600} )?did not match any (?:documents|images)\.?$|(?:.{1,600}에 (?:대한|일치하는) )?(?:이미지 )?검색결과가 없습니다[.!]?$|검색어.{0,600}와 일치하는 (?:이미지|검색결과|문서)가 없습니다[.!]?$)/i.test(s));
      return result(noResults ? 'empty' : 'pending');
    }
    state = window[key] = {cards: cards.slice(0, 8), index: 0, items: [],
      seen: new Set(), openedAt: 0, started: Date.now()};
    // Older/mobile layouts expose both the original and publisher in a link.
    for (const a of document.querySelectorAll('a[href*="imgurl="]')) {
      const href = url(a.href);
      const image = a.querySelector('img');
      const original = external(href?.searchParams.get('imgurl'));
      const link = external(href?.searchParams.get('imgrefurl'));
      if (!original || !link || state.seen.has(original)) continue;
      state.seen.add(original);
      state.items.push({original, link, title: image?.alt || a.innerText,
        thumbnail: url(image?.currentSrc)?.href || original});
      if (state.items.length >= 32) break;
    }
    if (state.items.length) return result('results', state.items);
  }
  const sameTitle = (a,b) => a && b && a.trim().toLowerCase() === b.trim().toLowerCase();
  const card = state.cards[state.index];
  const elapsed = Date.now() - state.started;
  if (!card || elapsed >= 7000) {
    return state.items.length ? result('results', state.items) : result('unreadable');
  }
  if (!state.openedAt) {
    if (state.index > 0 && innerWidth < 720 && location.hash.startsWith('#sv=') &&
        state.closedFor !== state.index) {
      const close = [...document.querySelectorAll('button[aria-label],[role=button][aria-label]')]
          .find(b => displayed(b) && /^(닫기|뒤로|close|back)$/i.test(b.getAttribute('aria-label')));
      if (close) {
        state.closedFor = state.index;
        close.click();
        return result('pending');
      }
    }
    const control = card.closest('button,[role=button],a');
    // Only select in-page previews. Never follow a publisher link.
    if (!control || (control.href && url(control.href)?.origin !== location.origin)) {
      state.index++;
      return result('pending');
    }
    state.openedAt = Date.now();
    control.click();
    return result('pending');
  }
  const title = card.alt || card.getAttribute('aria-label') || '';
  const images = [...document.images].filter(img => img !== card && displayed(img) &&
      img.clientWidth >= 120 && img.clientHeight >= 85 && external(img.currentSrc) &&
      !state.seen.has(img.currentSrc)).sort((a,b) => b.clientWidth*b.clientHeight-a.clientWidth*a.clientHeight);
  for (const img of images) {
    const accept = link => {
      const original = img.currentSrc;
      state.items.push({original, link, title, thumbnail: url(card.currentSrc)?.href || original});
      state.seen.add(original);
      state.index++;
      state.openedAt = 0;
      return result('pending');
    };
    // Mobile uses a carousel: the publisher's link can sit in a sibling of
    // the image beside dozens of related thumbnails. Match the visible
    // caption to BOTH the selected card and the loaded full-size image.
    if (sameTitle(title, img.alt)) {
      const publishers = new Set([...document.querySelectorAll('a[href]')]
          .filter(a => displayed(a) && (sameTitle(title, a.innerText) ||
              sameTitle(title, a.getAttribute('aria-label'))))
          .map(a => external(a.href)).filter(Boolean));
      if (publishers.size === 1) return accept([...publishers][0]);
    }
    // A previous preview may still be visible after selecting the next card.
    // Associate the publisher and title with this preview before accepting it.
    for (let p = img; p && p !== body; p = p.parentElement) {
      if (p.contains(card) || p.querySelectorAll('img').length > 12) break;
      const links = [...(p.matches('a[href]') ? [p] : []), ...p.querySelectorAll('a[href]')];
      const publisher = links.find(a => displayed(a) && external(a.href));
      if (!publisher) continue;
      const labels = [img.alt, img.getAttribute('aria-label'), publisher.getAttribute('aria-label'),
        publisher.innerText, ...(p.innerText || '').split('\n')];
      if (!labels.some(s => sameTitle(title,s))) continue;
      return accept(external(publisher.href));
    }
  }
  if (Date.now()-state.openedAt > (state.items.length ? 1800 : 4200)) {
    state.index++;
    state.openedAt = 0;
  }
  return result('pending');
})()
