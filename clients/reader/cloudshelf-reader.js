// CloudShelf reader engine, shared by the Android and macOS EPUB readers.
//
// Android loads this file as a Java resource (android/app/build.gradle.kts adds clients/reader to the
// main resources) and the Mac app bundles it (macos/project.yml). Both evaluate the whole file
// followed by one call, for example `CloudShelfReader.verticalPage(2)`, and read the call's result.
// Defining the namespace is idempotent within a document.
//
// Word ordinals from installWordMarkup index the server's narration timing arrays (wordStartsMs and
// wordEndsMs), so its tokenization must not change without regenerating every narration package.
// Publication scripts stay disabled; this code runs only as app-owned script without a native bridge.
(function () {
  if (window.CloudShelfReader) return;
  const CloudShelfReader = window.CloudShelfReader = { version: 1 };

  /** Wraps every word in a numbered span once per document and returns the spans. */
  CloudShelfReader.installWordMarkup = function () {
    if (!window.__csNarrationWords) {
      const nodes = [];
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        const node = walker.currentNode;
        const parent = node.parentElement;
        if (parent && !parent.closest('script,style,noscript')) nodes.push(node);
      }
      const words = [];
      const pattern = /[\p{L}\p{N}_]+(?:[’'-][\p{L}\p{N}_]+)*/gu;
      for (const node of nodes) {
        const text = node.nodeValue || '';
        pattern.lastIndex = 0;
        let match;
        let offset = 0;
        let changed = false;
        const fragment = document.createDocumentFragment();
        while ((match = pattern.exec(text)) !== null) {
          changed = true;
          fragment.appendChild(document.createTextNode(text.slice(offset, match.index)));
          const span = document.createElement('span');
          span.dataset.csWord = String(words.length);
          span.textContent = match[0];
          words.push(span);
          fragment.appendChild(span);
          offset = match.index + match[0].length;
        }
        if (changed) {
          fragment.appendChild(document.createTextNode(text.slice(offset)));
          node.parentNode.replaceChild(fragment, node);
        }
      }
      window.__csNarrationWords = words;
    }
    return window.__csNarrationWords;
  };

  /**
   * Installs narration highlighting on the page (or, with illustrationTranscript, on the scrolling
   * transcript over an illustration) and returns the word count, which must equal the chapter's
   * timing array length for highlighting to be trusted.
   */
  CloudShelfReader.installNarration = function (illustrationTranscript) {
    if (illustrationTranscript) {
      window.__csIllustrationTranscript = true;
      if (!document.getElementById('cloudshelf-illustration-transcript')) {
        const style = document.createElement('style');
        style.id = 'cloudshelf-illustration-transcript';
        style.textContent = `
          :root { --cloudshelf-page: #25221f !important; --cloudshelf-text: #f3ead8 !important;
            --cloudshelf-accent: #d3aa62 !important; }
          html { height: 100% !important; overflow-x: hidden !important; overflow-y: auto !important;
            touch-action: pan-y !important; scroll-behavior: smooth !important; background: transparent !important; }
          body { box-sizing: border-box !important; width: 100% !important; min-width: 0 !important;
            height: auto !important; min-height: 100% !important; column-width: auto !important;
            column-count: auto !important; column-gap: normal !important; column-fill: balance !important;
            padding: 18px 24px 72px !important; overflow: visible !important;
            background: rgba(24, 22, 20, .58) !important; color: var(--cloudshelf-text) !important;
            text-shadow: 0 1px 2px rgba(0, 0, 0, .9) !important; }
          body::after { display: none !important; }
          img, svg, video { display: none !important; }
        `;
        document.head.appendChild(style);
      }
      if (!window.__csTranscriptInteractionInstalled) {
        window.__csTranscriptInteractionInstalled = true;
        window.__csTranscriptBrowsing = false;
        window.__csTranscriptTouching = false;
        window.__csTranscriptMoved = false;
        window.__csTranscriptReturnTimer = null;
        window.__csTranscriptReveal = function(current, force) {
          if (!current) return;
          const rect = current.getBoundingClientRect();
          const upper = window.innerHeight * 0.28;
          const lower = window.innerHeight * 0.72;
          if (force || rect.top < upper || rect.bottom > lower) {
            const top = Math.max(0, window.scrollY + rect.top - window.innerHeight * 0.44);
            window.scrollTo({ left: 0, top: top, behavior: 'smooth' });
          }
        };
        const cancelReturn = function() {
          if (window.__csTranscriptReturnTimer !== null) {
            window.clearTimeout(window.__csTranscriptReturnTimer);
            window.__csTranscriptReturnTimer = null;
          }
        };
        const scheduleReturn = function() {
          cancelReturn();
          window.__csTranscriptBrowsing = true;
          window.__csTranscriptReturnTimer = window.setTimeout(function() {
            window.__csTranscriptReturnTimer = null;
            window.__csTranscriptBrowsing = false;
            const active = window.__csNarrationActive || [];
            window.__csTranscriptReveal(active[0], true);
          }, 1000);
        };
        document.addEventListener('touchstart', function() {
          cancelReturn();
          window.__csTranscriptTouching = true;
          window.__csTranscriptMoved = false;
          window.__csTranscriptBrowsing = true;
        }, { passive: true });
        document.addEventListener('touchmove', function() {
          cancelReturn();
          window.__csTranscriptMoved = true;
        }, { passive: true });
        const finishTouch = function() {
          window.__csTranscriptTouching = false;
          if (window.__csTranscriptMoved) scheduleReturn();
          else window.__csTranscriptBrowsing = false;
        };
        document.addEventListener('touchend', finishTouch, { passive: true });
        document.addEventListener('touchcancel', finishTouch, { passive: true });
        document.addEventListener('wheel', scheduleReturn, { passive: true });
        document.addEventListener('scroll', function() {
          if (window.__csTranscriptBrowsing && !window.__csTranscriptTouching) scheduleReturn();
        }, { passive: true });
      }
    } else {
      window.__csIllustrationTranscript = false;
    }
    CloudShelfReader.installWordMarkup();
    const words = window.__csNarrationWords || [];
    window.__csNarrationActive = [];
    window.__csNarrationHighlight = function(word) {
      for (const span of window.__csNarrationActive) span.classList.remove('cs-narration-word');
      const current = words[word];
      if (!current) return '';
      current.classList.add('cs-narration-word');
      window.__csNarrationActive = [current];
      if (window.__csIllustrationTranscript) {
        if (!window.__csTranscriptBrowsing) window.__csTranscriptReveal(current, false);
        return '';
      }
      const pageWidth = document.documentElement.clientWidth || visualViewport.width;
      const writingMode = getComputedStyle(document.documentElement).writingMode || '';
      const rect = current.getBoundingClientRect();
      // Return a semantic page index. Native WebView owns the horizontal column grid;
      // vertical pages follow the measured line grid published by the page script.
      if (writingMode.indexOf('vertical') === 0) {
        const grid = window.__csVerticalGrid;
        if (!grid || !(grid.stride > 0)) return 0;
        const centre = (rect.left + rect.right) / 2;
        const distance = (pageWidth - grid.originRight) - centre - (window.scrollX - (grid.start || 0));
        return Math.max(0, Math.min(grid.lastPage, Math.floor(distance / grid.stride)));
      }
      return Math.max(0, Math.floor((rect.left + window.scrollX) / pageWidth));
    };
    window.__csNarrationVisibleWords = function() {
      const viewport = window.visualViewport;
      const viewportLeft = window.scrollX + (viewport ? viewport.offsetLeft : 0);
      const viewportRight = viewportLeft + (viewport ? viewport.width : document.documentElement.clientWidth);
      const viewportTop = viewport ? viewport.offsetTop : 0;
      const viewportBottom = viewportTop + (viewport ? viewport.height : window.innerHeight);
      let first = -1;
      let last = -1;
      for (let index = 0; index < words.length; index++) {
        const rect = words[index].getBoundingClientRect();
        const left = rect.left + window.scrollX;
        const right = rect.right + window.scrollX;
        const visible = right > viewportLeft + 1 && left < viewportRight - 1 &&
          rect.bottom > viewportTop + 1 && rect.top < viewportBottom - 1;
        if (visible) {
          if (first < 0) first = index;
          last = index;
        }
      }
      return first < 0 ? null : { first: first, last: last };
    };
    return words.length;
  };

  /** Highlights a word ordinal and returns its semantic page, or '' when it is off the chapter. */
  CloudShelfReader.highlight = function (word) {
    if (!window.__csNarrationHighlight) return -1;
    return window.__csNarrationHighlight(word);
  };

  /**
   * The semantic page holding an element, by the rule __csNarrationHighlight uses: viewport-wide
   * columns for horizontal text, the measured line grid from verticalPage for vertical text.
   */
  CloudShelfReader.pageOf = function (element) {
    return pageOfRect(element.getBoundingClientRect());
  };

  function pageOfRect(rect) {
    const pageWidth = document.documentElement.clientWidth || visualViewport.width;
    const writingMode = getComputedStyle(document.documentElement).writingMode || '';
    if (writingMode.indexOf('vertical') === 0) {
      const grid = window.__csVerticalGrid;
      if (!grid || !(grid.stride > 0)) return 0;
      const centre = (rect.left + rect.right) / 2;
      const distance = (pageWidth - grid.originRight) - centre - (window.scrollX - (grid.start || 0));
      return Math.max(0, Math.min(grid.lastPage, Math.floor(distance / grid.stride)));
    }
    return Math.max(0, Math.floor((rect.left + window.scrollX) / pageWidth));
  }

  /** Returns "first:last" for the words physically visible now, or '' when none are. */
  CloudShelfReader.visibleWords = function () {
    if (!window.__csNarrationVisibleWords) return '';
    const value = window.__csNarrationVisibleWords();
    return value ? value.first + ':' + value.last : '';
  };

  /** Builds the RSVP token index over the narration word spans. Returns JSON {count, visible}. */
  CloudShelfReader.installRsvp = function () {
    CloudShelfReader.installWordMarkup();
    const words = window.__csNarrationWords || [];
    if (words.length > 100000) return JSON.stringify({ error: 'too-many-words' });
    if (!window.__csRsvpTokens) {
      const blockSelector = 'p,li,h1,h2,h3,h4,h5,h6,blockquote,pre,td,th,figcaption';
      const tokens = words.map(function(span, index) {
        const previous = span.previousSibling && span.previousSibling.nodeType === Node.TEXT_NODE ? span.previousSibling.nodeValue || '' : '';
        let following = span.nextSibling && span.nextSibling.nodeType === Node.TEXT_NODE ? span.nextSibling.nodeValue || '' : '';
        if (words[index + 1]) {
          const gap = document.createRange();
          gap.setStartAfter(span);
          gap.setEndBefore(words[index + 1]);
          following = gap.toString();
        }
        const prefix = (previous.match(/[“‘"'(\[{¿¡]+$/u) || [''])[0];
        const suffixMatch = following.match(/^\s*([,.;:!?…”’"')\]}]+)/u);
        const suffix = suffixMatch ? suffixMatch[1] : '';
        return { index: index, text: prefix + span.textContent + suffix,
          block: span.closest(blockSelector) || span.parentElement, sentenceStart: 0, sentenceEnd: 0, pauseWeight: 0 };
      });
      for (const visual of document.querySelectorAll('img,svg,table,math,video')) {
        let low = 0;
        let high = words.length;
        while (low < high) {
          const middle = (low + high) >>> 1;
          if (visual.compareDocumentPosition(words[middle]) & Node.DOCUMENT_POSITION_FOLLOWING) high = middle;
          else low = middle + 1;
        }
        if (tokens.length) tokens[Math.min(low, tokens.length - 1)].visualBreak = true;
      }
      let sentenceStart = 0;
      for (let index = 0; index < tokens.length; index++) {
        const token = tokens[index];
        const next = tokens[index + 1];
        const paragraphEnd = !next || token.block !== next.block;
        const sentenceEnd = paragraphEnd || /[.!?…][”’"')\]}]*$/u.test(token.text);
        if (paragraphEnd) token.pauseWeight = 4;
        else if (sentenceEnd) token.pauseWeight = 3;
        else if (/[,;:][”’"')\]}]*$/u.test(token.text)) token.pauseWeight = 2;
        else if (/\d/u.test(token.text) || Array.from(words[index].textContent || '').length >= 10) token.pauseWeight = 1;
        if (sentenceEnd) {
          for (let fill = sentenceStart; fill <= index; fill++) {
            tokens[fill].sentenceStart = sentenceStart;
            tokens[fill].sentenceEnd = index;
          }
          sentenceStart = index + 1;
        }
      }
      window.__csRsvpTokens = tokens;
    }
    window.__csRsvpVisibleIndex = function() {
      const viewport = window.visualViewport;
      const viewportLeft = window.scrollX + (viewport ? viewport.offsetLeft : 0);
      const viewportRight = viewportLeft + (viewport ? viewport.width : document.documentElement.clientWidth);
      const viewportTop = viewport ? viewport.offsetTop : 0;
      const viewportBottom = viewportTop + (viewport ? viewport.height : window.innerHeight);
      for (let index = 0; index < words.length; index++) {
        const rect = words[index].getBoundingClientRect();
        const left = rect.left + window.scrollX;
        const right = rect.right + window.scrollX;
        if (right > viewportLeft + 1 && left < viewportRight - 1 && rect.bottom > viewportTop + 1 && rect.top < viewportBottom - 1) return index;
      }
      return 0;
    };
    window.__csRsvpWindow = function(center) {
      const total = window.__csRsvpTokens.length;
      let start = Math.max(0, Math.min(total - 1, center) - 96);
      start = Math.min(start, Math.max(0, total - 384));
      const end = Math.min(total, start + 384);
      const pageWidth = document.documentElement.clientWidth || (window.visualViewport ? window.visualViewport.width : window.innerWidth) || 1;
      // Horizontal pages are viewport columns; vertical pages follow the measured line grid.
      const vertical = (getComputedStyle(document.documentElement).writingMode || '').indexOf('vertical') === 0;
      const grid = window.__csVerticalGrid;
      const pageOf = function(rect) {
        if (!vertical) return Math.max(0, Math.floor((rect.left + window.scrollX) / pageWidth));
        if (!grid || !(grid.stride > 0)) return 0;
        const centre = (rect.left + rect.right) / 2;
        const distance = (pageWidth - grid.originRight) - centre - (window.scrollX - (grid.start || 0));
        return Math.max(0, Math.min(grid.lastPage, Math.floor(distance / grid.stride)));
      };
      const values = [];
      for (let index = start; index < end; index++) {
        const token = window.__csRsvpTokens[index];
        values.push({ index: index, text: token.text, sentenceStart: token.sentenceStart,
          sentenceEnd: token.sentenceEnd, pauseWeight: token.pauseWeight, visualBreak: !!token.visualBreak,
          page: pageOf(words[index].getBoundingClientRect()) });
      }
      return JSON.stringify({ total: total, start: start, tokens: values });
    };
    return JSON.stringify({ count: words.length, visible: words.length ? window.__csRsvpVisibleIndex() : 0 });
  };

  /** Returns JSON for a bounded window of RSVP tokens around a word ordinal, or ''. */
  CloudShelfReader.rsvpWindow = function (center) {
    return window.__csRsvpWindow ? window.__csRsvpWindow(Math.max(0, center | 0)) : '';
  };

  /**
   * Lays vertical-rl pages on a whole-line grid, scrolls to a page and returns "page,lastPage".
   * The reader CSS must provide html::before/::after gutters sized by --cs-gutter-left and
   * --cs-gutter-right, and may use --cs-text-extent and p.cs-indent.
   */
  CloudShelfReader.verticalPage = function (requestedPage) {
    const root = document.documentElement, body = document.body;
    const requested = Math.max(0, Math.floor(Number(requestedPage) || 0));
    const width = root.clientWidth;
    if (!width || !body) return '0,0';
    const state = window.__csVerticalGrid || (window.__csVerticalGrid = {});
    const probe = document.createElement('div');
    probe.setAttribute('style', 'position:absolute;top:0;right:0;visibility:hidden;white-space:nowrap;' +
      'writing-mode:vertical-rl;margin:0;padding:0;border:0;width:auto;height:auto;text-indent:0;' +
      'line-height:inherit;font-size:inherit;font-family:inherit;');
    probe.innerHTML = 'あ<br>'.repeat(39) + 'あ';
    body.appendChild(probe);
    const pitch = probe.getBoundingClientRect().width / 40;
    body.removeChild(probe);
    if (!(pitch > 0)) return '0,0';
    if (state.baseRight === undefined) {
      const style = getComputedStyle(body);
      state.baseRight = parseFloat(style.paddingRight) || 0;
      state.baseLeft = parseFloat(style.paddingLeft) || 0;
    }
    const available = width - state.baseRight - state.baseLeft;
    // Facing pages (Android sets --cs-pages: 2): an even number of lines, half for each page of the pair.
    const pairs = (parseInt(getComputedStyle(root).getPropertyValue('--cs-pages'), 10) || 1) === 2;
    let lines = Math.max(1, Math.floor((available + 0.01) / pitch));
    if (pairs) lines = Math.max(2, lines - (lines % 2));
    const stride = lines * pitch;
    const slack = Math.max(0, available - stride);
    const padRight = state.baseRight + slack / 2;
    const padLeft = state.baseLeft + slack / 2;
    function setLength(target, prop, value) {
      const css = value.toFixed(3) + 'px';
      if (target.style.getPropertyValue(prop) !== css) target.style.setProperty(prop, css, 'important');
    }
    if (!state.indented) {
      state.indented = true;
      const opening = /^[\u3000\s「『（〈《【〔［｛〝“‘(\[{"']/;
      for (const p of body.querySelectorAll('p')) {
        const text = p.textContent.trim();
        if (text.length <= 2 || opening.test(text)) continue;
        if (parseFloat(getComputedStyle(p).textIndent) === 0) p.classList.add('cs-indent');
      }
    }
    setLength(root, '--cs-text-extent', stride);
    // Furigana. Chromium and WebKit widen any line holding <ruby> so the annotation fits, which
    // pushes every later line off the grid. Each ruby becomes one inline-block line on the grid and
    // its <rt> is laid out of flow in the leading on the line's right, sized to fit that leading.
    const baseFont = parseFloat(getComputedStyle(body).fontSize) || 16;
    const rubyPx = Math.min(0.5 * baseFont, Math.max(0.4 * baseFont, pitch - baseFont));
    const rubyScale = rubyPx / baseFont;
    root.style.setProperty('--cs-ruby-scale', rubyScale.toFixed(4));
    root.style.setProperty('--cs-ruby-left', (0.5 / rubyScale).toFixed(4));
    // WebKit keeps its own ruby layout whatever display the CSS gives <ruby>, so rewrite each ruby
    // once into plain spans: span.cs-ruby holding the base text and span.cs-rt the annotation.
    if (!state.rubyRewritten) {
      state.rubyRewritten = true;
      for (const ruby of Array.from(body.querySelectorAll('ruby')).reverse()) {
        const box = document.createElement('span');
        box.className = 'cs-ruby';
        const notes = [];
        for (const child of Array.from(ruby.childNodes)) {
          const tag = child.nodeType === 1 ? child.tagName.toLowerCase() : '';
          if (tag === 'rp') continue;
          if (tag === 'rt' || tag === 'rtc') { notes.push(child.textContent); continue; }
          if (tag === 'rb' || tag === 'rbc') { while (child.firstChild) box.appendChild(child.firstChild); continue; }
          box.appendChild(child);
        }
        if (notes.length) {
          const rt = document.createElement('span');
          rt.className = 'cs-rt';
          rt.textContent = notes.join('');
          box.appendChild(rt);
        }
        ruby.parentNode.replaceChild(box, ruby);
      }
    }
    if (!document.getElementById('cs-ruby-grid')) {
      const rubyStyle = document.createElement('style');
      rubyStyle.id = 'cs-ruby-grid';
      rubyStyle.textContent =
        '.cs-ruby{display:inline-block!important;position:relative!important;line-height:inherit!important;' +
        'text-indent:0!important;margin:0!important;padding:0!important;border:0!important;vertical-align:baseline!important}' +
        '.cs-rt{display:flex!important;justify-content:center!important;align-items:center!important;' +
        'position:absolute!important;top:0!important;bottom:0!important;right:auto!important;margin:0!important;padding:0!important;' +
        'left:calc(50% + var(--cs-ruby-left) * 1em)!important;font-size:calc(var(--cs-ruby-scale) * 1em)!important;' +
        'line-height:1!important;white-space:nowrap!important;text-indent:0!important;text-align:center!important;' +
        'font-weight:normal!important;letter-spacing:0!important}';
      (document.head || root).appendChild(rubyStyle);
    }
    // Emphasis dots (text-emphasis) widen lines exactly like ruby. Draw them as out-of-flow ruby.
    if (!state.emphasized) {
      state.emphasized = true;
      const marks = [];
      for (const el of body.querySelectorAll('*')) {
        if (el.closest('ruby, .cs-ruby')) continue;
        const cs = getComputedStyle(el);
        const mark = cs.webkitTextEmphasisStyle || cs.textEmphasisStyle || 'none';
        if (mark !== 'none') marks.push([el, mark]);
      }
      for (const [el, mark] of marks) {
        el.style.setProperty('-webkit-text-emphasis', 'none', 'important');
        el.style.setProperty('text-emphasis', 'none', 'important');
        const glyph = /^["'](.+)["']$/.test(mark) ? mark.slice(1, -1) : /open/.test(mark) ? '﹆' : /circle/.test(mark) ? '●' : '﹅';
        const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
        const texts = [];
        while (walker.nextNode()) if (!walker.currentNode.parentElement.closest('ruby, rt, .cs-ruby')) texts.push(walker.currentNode);
        for (const node of texts) {
          const frag = document.createDocumentFragment();
          for (const ch of Array.from(node.data)) {
            if (/\s/.test(ch)) { frag.appendChild(document.createTextNode(ch)); continue; }
            const ruby = document.createElement('span'), rt = document.createElement('span');
            ruby.className = 'cs-ruby cs-emphasis';
            rt.className = 'cs-rt';
            ruby.appendChild(document.createTextNode(ch));
            rt.textContent = glyph;
            ruby.appendChild(rt);
            frag.appendChild(ruby);
          }
          node.parentNode.replaceChild(frag, node);
        }
      }
    }
    // Snap top-level text blocks and media to whole lines. A block whose own line box cannot match
    // the pitch (a font-size:0 spacer paragraph, for example) would shift every later line.
    const blocks = Array.from(body.querySelectorAll('img, svg, video, canvas, table, figure, iframe, p, li, blockquote, h1, h2, h3, h4, h5, h6'))
      .filter((el) => !/^(?:IMG|SVG|VIDEO|CANVAS|TABLE|FIGURE|IFRAME)$/i.test(el.tagName) ?
        !el.parentElement.closest('p, li, blockquote, h1, h2, h3, h4, h5, h6, figure, table') : true)
      .reverse();
    for (const el of blocks) el.style.removeProperty('margin-left');
    for (const el of blocks) {
      const extent = el.getBoundingClientRect().width;
      if (!(extent > 0)) continue;
      const remainder = extent % pitch;
      if (remainder > 0.5 && pitch - remainder > 0.5) setLength(el, 'margin-left', pitch - remainder);
    }
    setLength(body, 'padding-right', padRight);
    setLength(body, 'padding-left', padLeft);
    // A heading's own line is taller than one pitch (two, with a spacer line on each side). On the
    // grid it can still straddle a page edge and show half its glyphs on each page, so move any
    // heading whose line would cross an edge to the start of the next page.
    const headings = Array.from(body.querySelectorAll('h1, h2, h3, h4, h5, h6'))
      .filter((el) => !el.parentElement.closest('h1, h2, h3, h4, h5, h6'));
    for (const el of headings) el.style.removeProperty('margin-right');
    for (const el of headings) {
      const r = el.getBoundingClientRect();
      if (!(r.width > 0)) continue;
      const startEdge = body.getBoundingClientRect().right - padRight;
      const from = startEdge - r.right;
      const spacer = (pseudo) => {
        const cs = getComputedStyle(el, pseudo);
        return cs.content && cs.content !== 'none' && cs.display === 'block' ? parseFloat(cs.lineHeight) || 0 : 0;
      };
      const before = spacer('::before'), after = spacer('::after');
      const lineStart = from + before, lineEnd = from + r.width - after;
      if (lineEnd - lineStart > stride) continue;
      const page = Math.floor((lineStart + 0.5) / stride);
      if (lineEnd - 0.5 > (page + 1) * stride) setLength(el, 'margin-right', (page + 1) * stride - lineStart);
    }
    let travel = Math.max(0, body.getBoundingClientRect().width - width);
    const overflow = root.scrollWidth - width;
    if (overflow > travel + 1) travel = overflow;
    const lastPage = travel <= 0.5 ? 0 : Math.ceil((travel - 0.5) / stride);
    // Pad the chapter end so the last page is a full stride. The padding was reset above, so
    // this measurement never includes a filler from an earlier call.
    state.filler = Math.max(0, lastPage * stride - travel);
    setLength(body, 'padding-left', padLeft + state.filler);
    // Glyph metric boxes can overshoot their line box by part of the leading. Leave a
    // quarter of the leading uncovered so the edge lines are never shaved while the
    // neighbouring lines' ink, which starts half a leading further out, stays hidden.
    const fontSize = parseFloat(getComputedStyle(body).fontSize) || 0;
    const inset = Math.max(0, (pitch - fontSize) / 4);
    // The spine of a pair: in the free left half of the leading of the right page's last line (furigana
    // sit in the right half of a line's leading).
    if (pairs) setLength(root, '--cs-spine-left', width - padRight - (lines / 2) * pitch + inset);
    // Furigana sit in the leading on the right of their column and can reach past the line box by
    // rubyOver. The next page's first column would show its furigana at the left edge, and this
    // page's first column would lose part of its furigana at the right edge, so with ruby the
    // gutters stop exactly where furigana end, which is the neighbouring glyph box's edge.
    const hasRuby = !!body.querySelector('.cs-rt');
    const rubyOver = hasRuby ? Math.max(0, rubyPx - (pitch - baseFont) / 2) : 0;
    // Ruby in text of another size (a bigger span, a heading) gets furigana sized so they never
    // reach further past their line than body furigana do, or the gutters would cut them.
    if (hasRuby) {
      for (const rt of body.querySelectorAll('.cs-rt')) {
        const box = rt.parentElement, f = parseFloat(getComputedStyle(box).fontSize) || baseFont;
        if (Math.abs(f - baseFont) < 0.5) { rt.style.removeProperty('font-size'); rt.style.removeProperty('left'); continue; }
        const line = box.getBoundingClientRect().width || pitch;
        const size = Math.max(0.3 * f, Math.min(rubyPx * f / baseFont, (line - f) / 2 + rubyOver));
        // Beside the glyph, but never past the line edge plus rubyOver, even when the floor size
        // would not fit there: then the furigana move in over the leading of their own line.
        const left = Math.min((line + f) / 2, line + rubyOver - size);
        rt.style.setProperty('font-size', size.toFixed(2) + 'px', 'important');
        rt.style.setProperty('left', left.toFixed(2) + 'px', 'important');
      }
    }
    setLength(root, '--cs-gutter-left', Math.max(0, hasRuby ? padLeft + rubyOver : padLeft - inset));
    setLength(root, '--cs-gutter-right', Math.max(0, hasRuby ? padRight - rubyOver : padRight - inset));
    state.rubyOver = rubyOver;
    // Chromium versions disagree on whether vertical-rl reading starts at scrollX 0 or at the
    // most negative offset, so locate the start where the body's right edge meets the viewport.
    const start = window.scrollX + body.getBoundingClientRect().right - width;
    const page = Math.min(requested, lastPage);
    window.scrollTo(start - page * stride, 0);
    Object.assign(state, { pitch: pitch, lines: lines, stride: stride, lastPage: lastPage, originRight: padRight, fontSize: fontSize, start: start });
    return page + ',' + lastPage;
  };

  /** Ends a horizontal multi-column chapter on a whole page boundary and returns the page count. */
  CloudShelfReader.fillHorizontalPages = function () {
    const root = document.documentElement, body = document.body;
    const old = document.getElementById('cs-page-fill');
    if (old) old.remove();
    if (!body) return 0;
    const pitch = body.getBoundingClientRect().width;
    if (!(pitch > 0)) return 0;
    const pages = Math.max(1, Math.ceil((root.scrollWidth - 2) / pitch));
    const fill = document.createElement('div');
    fill.id = 'cs-page-fill';
    fill.setAttribute('aria-hidden', 'true');
    fill.setAttribute('style', 'position:absolute;top:0;width:1px;height:1px;margin:0;padding:0;border:0;' +
      'visibility:hidden;pointer-events:none;left:' + (pages * pitch - 1).toFixed(3) + 'px;');
    root.appendChild(fill);
    return pages;
  };

  // Annotations. A highlight or note is anchored to an inclusive range of word ordinals from
  // installWordMarkup, the same numbering narration uses, so every device paints the same words.
  // Painting uses the CSS Custom Highlight API, which draws over ranges without changing the DOM,
  // so word spans, their ordinals, and the text-node neighbours RSVP reads are left untouched.

  const annotationColors = ['yellow', 'green', 'blue', 'pink', 'underline'];
  let annotationList = [];

  function wordAt(node) {
    const element = node && (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement);
    const span = element && element.closest('[data-cs-word]');
    return span ? Number(span.dataset.csWord) : -1;
  }

  /**
   * The current text selection as whole words: {startToken, endToken, quote, rect}, or null when
   * nothing is selected or the selection holds no words. rect is the selection's bounds in the
   * viewport, for placing a popover.
   */
  CloudShelfReader.selectionAnchor = function () {
    const words = CloudShelfReader.installWordMarkup();
    const selection = window.getSelection();
    if (!selection || selection.rangeCount === 0 || selection.isCollapsed) return null;
    const range = selection.getRangeAt(0);
    let start = -1, end = -1;
    for (let i = 0; i < words.length; i++) {
      if (range.intersectsNode(words[i])) {
        if (start < 0) start = i;
        end = i;
      } else if (start >= 0) {
        break;
      }
    }
    if (start < 0) return null;
    const whole = document.createRange();
    whole.setStartBefore(words[start]);
    whole.setEndAfter(words[end]);
    const quote = whole.toString().replace(/\s+/g, ' ').trim().slice(0, 4000);
    const box = range.getBoundingClientRect();
    return { startToken: start, endToken: end, quote: quote,
      rect: { x: box.left, y: box.top, width: box.width, height: box.height } };
  };

  /** Paints annotations given as [{id, startToken, endToken, color}] and returns how many were painted. */
  CloudShelfReader.paintAnnotations = function (list) {
    const words = CloudShelfReader.installWordMarkup();
    annotationList = (list || []).filter(function (a) {
      return a && a.startToken >= 0 && a.endToken >= a.startToken && a.endToken < words.length;
    });
    if (!(window.CSS && CSS.highlights && window.Highlight)) return 0;
    const byColor = {};
    for (const color of annotationColors) byColor[color] = new Highlight();
    for (const a of annotationList) {
      const range = document.createRange();
      range.setStartBefore(words[a.startToken]);
      range.setEndAfter(words[a.endToken]);
      (byColor[a.color] || byColor.yellow).add(range);
    }
    for (const color of annotationColors) CSS.highlights.set('cs-annotation-' + color, byColor[color]);
    if (!document.getElementById('cs-annotation-style')) {
      const style = document.createElement('style');
      style.id = 'cs-annotation-style';
      style.textContent =
        '::highlight(cs-annotation-yellow){background-color:rgba(250,204,21,.38)}' +
        '::highlight(cs-annotation-green){background-color:rgba(74,222,128,.32)}' +
        '::highlight(cs-annotation-blue){background-color:rgba(96,165,250,.34)}' +
        '::highlight(cs-annotation-pink){background-color:rgba(244,114,182,.32)}' +
        '::highlight(cs-annotation-underline){text-decoration:underline;text-decoration-color:#d3aa62;' +
        'text-decoration-thickness:2px;text-underline-offset:3px}';
      (document.head || document.documentElement).appendChild(style);
    }
    return annotationList.length;
  };

  /** The IDs of painted annotations that cover a word ordinal, innermost first. */
  CloudShelfReader.annotationsAt = function (ordinal) {
    return annotationList
      .filter(function (a) { return a.startToken <= ordinal && ordinal <= a.endToken; })
      .sort(function (x, y) { return (x.endToken - x.startToken) - (y.endToken - y.startToken); })
      .map(function (a) { return a.id; });
  };

  /** The word ordinal under a viewport point, or -1. */
  CloudShelfReader.wordAtPoint = function (x, y) {
    CloudShelfReader.installWordMarkup();
    return wordAt(document.elementFromPoint(x, y));
  };

  /** The element of a word ordinal, for paging to an annotation with pageOf. */
  CloudShelfReader.wordElement = function (ordinal) {
    const words = CloudShelfReader.installWordMarkup();
    return words[ordinal] || null;
  };

  // Search. The app finds matches in the chapter's source text and names one by its order in the
  // chapter; this folds the page's text the same way (SearchText.kt: case folded per character, runs of
  // \s as one space, zero-width marks and soft hyphens dropped, ruby readings and scripts skipped), so
  // the same number lands on the same words. Matches are painted with the CSS Custom Highlight API,
  // which leaves the DOM, word spans and their ordinals untouched.

  function ignorable(c) {
    return c === '\u200b' || c === '\u200c' || c === '\u200d' || c === '\u2060' || c === '\u00ad';
  }

  function searchText() {
    const nodes = [], offsets = [], parts = [];
    let lastSpace = false;
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const node = walker.currentNode;
      const parent = node.parentElement;
      // .cs-rt is a ruby reading (or an emphasis dot) after verticalPage rewrote <ruby> into spans.
      if (!parent || parent.closest('script,style,noscript,rt,rp,.cs-rt,title,template')) continue;
      const value = node.nodeValue || '';
      for (let i = 0; i < value.length; i++) {
        const c = value[i];
        if (ignorable(c)) continue;
        if (/\s/.test(c)) {
          if (lastSpace) continue;
          parts.push(' '); lastSpace = true;
        } else {
          const lower = c.toLowerCase();
          parts.push(lower.length === 1 ? lower : c); lastSpace = false;
        }
        nodes.push(node); offsets.push(i);
      }
    }
    return { text: parts.join(''), nodes: nodes, offsets: offsets };
  }

  function foldQuery(query) {
    const value = String(query || '');
    let out = '';
    for (let i = 0; i < value.length; i++) {
      const c = value[i];
      if (ignorable(c)) continue;
      if (/\s/.test(c)) { if (out && out[out.length - 1] !== ' ') out += ' '; continue; }
      const lower = c.toLowerCase();
      out += lower.length === 1 ? lower : c;
    }
    return out.replace(/ +$/, '');
  }

  function firstRect(range) {
    const rects = range.getClientRects();
    for (let i = 0; i < rects.length; i++) if (rects[i].width > 0 || rects[i].height > 0) return rects[i];
    return range.getBoundingClientRect();
  }

  /**
   * Paints every match of query in this chapter and marks match number occurrence as the current one.
   * When the page holds a different number of matches than expected (the app's count), the current one
   * is the match nearest fraction of the way through the chapter's text. colors is
   * {match, current, ink}. Returns JSON {count, current, page}; page is -1 when there is no current match.
   */
  CloudShelfReader.search = function (query, occurrence, expected, fraction, colors) {
    const needle = foldQuery(query);
    const result = { count: 0, current: -1, page: -1 };
    if (!needle || !document.body) { CloudShelfReader.clearSearch(); return JSON.stringify(result); }
    const source = searchText();
    const starts = [];
    for (let from = 0; ;) {
      const at = source.text.indexOf(needle, from);
      if (at < 0) break;
      starts.push(at); from = at + needle.length;
    }
    result.count = starts.length;
    let current = -1;
    if (occurrence >= 0 && starts.length) {
      if (starts.length === expected && occurrence < starts.length) current = occurrence;
      else {
        const want = fraction * Math.max(1, source.text.length);
        current = 0;
        for (let i = 1; i < starts.length; i++) if (Math.abs(starts[i] - want) < Math.abs(starts[current] - want)) current = i;
      }
    }
    const ranges = starts.map(function (at) {
      const end = at + needle.length - 1;
      const range = document.createRange();
      range.setStart(source.nodes[at], source.offsets[at]);
      range.setEnd(source.nodes[end], source.offsets[end] + 1);
      return range;
    });
    if (window.CSS && CSS.highlights && window.Highlight) {
      const all = new Highlight();
      ranges.forEach(function (range, index) { if (index !== current) all.add(range); });
      CSS.highlights.set('cs-search', all);
      const mark = new Highlight();
      if (current >= 0) mark.add(ranges[current]);
      CSS.highlights.set('cs-search-current', mark);
      let style = document.getElementById('cs-search-style');
      if (!style) {
        style = document.createElement('style');
        style.id = 'cs-search-style';
        (document.head || document.documentElement).appendChild(style);
      }
      const c = colors || {};
      style.textContent = '::highlight(cs-search){background-color:' + (c.match || 'rgba(255,201,77,.45)') + '}' +
        '::highlight(cs-search-current){background-color:' + (c.current || 'rgba(255,138,61,.75)') +
        ';color:' + (c.ink || '#1d1b16') + '}';
    }
    if (current >= 0) {
      result.current = current;
      result.page = pageOfRect(firstRect(ranges[current]));
    }
    return JSON.stringify(result);
  };

  // Selection. A long press picks the paragraph under the finger, as the page reader does on a PDF page:
  // its text (without ruby readings) and its page, and a mark painted over it with the Custom
  // Highlight API, so the DOM, word spans and their ordinals stay as they are.

  /**
   * A point on screen, given as fractions of the view, in client coordinates. Android scrolls pages by
   * moving the visual viewport, which can sit away from the layout viewport elementFromPoint uses.
   */
  function viewportPoint(xFraction, yFraction) {
    const v = window.visualViewport;
    const width = v ? v.width : window.innerWidth, height = v ? v.height : window.innerHeight;
    return { x: Number(xFraction) * width + (v ? v.offsetLeft : 0), y: Number(yFraction) * height + (v ? v.offsetTop : 0) };
  }

  const paragraphSelector = 'p,li,blockquote,h1,h2,h3,h4,h5,h6,figcaption,dd,dt,td,th,pre';

  function plainText(element) {
    const parts = [];
    const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const node = walker.currentNode;
      const parent = node.parentElement;
      if (parent && parent.closest('script,style,noscript,rt,rp,.cs-rt,title,template')) continue;
      parts.push(node.nodeValue || '');
    }
    return parts.join('').replace(/\s+/g, ' ').trim();
  }

  /**
   * Picks the paragraph at a point given as fractions of the viewport, marks it, and returns JSON
   * {text, page}, or '' when there is no text there. colors is {mark}.
   */
  CloudShelfReader.paragraphAt = function (xFraction, yFraction, colors) {
    const point = viewportPoint(xFraction, yFraction), x = point.x, y = point.y;
    const hit = document.elementFromPoint(x, y);
    let block = hit && hit.closest ? hit.closest(paragraphSelector) : null;
    if (!block && hit && hit !== document.body && hit !== document.documentElement && document.body.contains(hit)) block = hit;
    if (!block || !document.body.contains(block)) return '';
    const text = plainText(block);
    if (!text) return '';
    const range = document.createRange();
    range.selectNodeContents(block);
    if (window.CSS && CSS.highlights && window.Highlight) {
      CSS.highlights.set('cs-paragraph', new Highlight(range));
      let style = document.getElementById('cs-paragraph-style');
      if (!style) {
        style = document.createElement('style');
        style.id = 'cs-paragraph-style';
        (document.head || document.documentElement).appendChild(style);
      }
      style.textContent = '::highlight(cs-paragraph){background-color:' + ((colors && colors.mark) || 'rgba(96,165,250,.28)') + '}';
    }
    return JSON.stringify({ text: text.slice(0, 20000), page: pageOfRect(firstRect(range)) });
  };

  /** Removes the paragraph mark. */
  CloudShelfReader.clearParagraph = function () {
    if (window.CSS && CSS.highlights) CSS.highlights.delete('cs-paragraph');
    return true;
  };

  /** The URL of the picture at a point given as fractions of the viewport, or ''. */
  CloudShelfReader.imageAt = function (xFraction, yFraction) {
    const point = viewportPoint(xFraction, yFraction), x = point.x, y = point.y;
    const hit = document.elementFromPoint(x, y);
    if (!hit) return '';
    const image = hit.closest ? hit.closest('img, image') : null;
    if (image && image.tagName.toLowerCase() === 'img') return image.currentSrc || image.src || '';
    const svgImage = image || (hit.closest && hit.closest('svg') ? hit.closest('svg').querySelector('image') : null);
    if (!svgImage) return '';
    const href = svgImage.getAttribute('href') || svgImage.getAttribute('xlink:href') || '';
    try { return href ? new URL(href, document.baseURI).href : ''; } catch (e) { return ''; }
  };

  /** Removes the search marks from the page. */
  // The reader's place as text instead of a page. Pages differ with the screen, the font and a fold,
  // so "page 7 of 33" lands another device on different words. The count of characters before the
  // first one on the page does not differ. Counted like search text (searchText above) but without
  // any whitespace, so word markup, ruby rewriting and re-wrapped lines leave the count unchanged.
  function placeText() {
    const nodes = [], offsets = [];
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const node = walker.currentNode;
      const parent = node.parentElement;
      if (!parent || parent.closest('script,style,noscript,rt,rp,.cs-rt,title,template')) continue;
      const value = node.nodeValue || '';
      for (let i = 0; i < value.length; i++) {
        const c = value[i];
        if (ignorable(c) || /\s/.test(c)) continue;
        nodes.push(node); offsets.push(i);
      }
    }
    return { nodes: nodes, offsets: offsets };
  }

  /** The page of a counted character, or of the next one that is laid out. -1 when none is near. */
  function placePage(text, index) {
    const range = document.createRange();
    for (let k = index; k < text.nodes.length && k < index + 64; k++) {
      range.setStart(text.nodes[k], text.offsets[k]);
      range.setEnd(text.nodes[k], text.offsets[k] + 1);
      const rect = range.getClientRects()[0];
      if (rect && (rect.width > 0 || rect.height > 0)) return pageOfRect(rect);
    }
    return -1;
  }

  /** Vertical text has pages only once verticalPage has measured its line grid. */
  function placeReady() {
    const writingMode = getComputedStyle(document.documentElement).writingMode || '';
    if (writingMode.indexOf('vertical') !== 0) return true;
    const grid = window.__csVerticalGrid;
    return !!(grid && grid.stride > 0);
  }

  /** The place of the first character on a page, or -1 when the page starts with no text of its own. */
  CloudShelfReader.pageStart = function (page) {
    if (!placeReady()) return -1;
    const text = placeText(), wanted = Math.floor(Number(page));
    if (!(wanted >= 0)) return -1;
    let low = 0, high = text.nodes.length;
    while (low < high) {
      const mid = (low + high) >> 1, at = placePage(text, mid);
      if (at >= 0 && at < wanted) low = mid + 1; else high = mid;
    }
    return low < text.nodes.length && placePage(text, low) === wanted ? low : -1;
  };

  /** The page holding a place from pageStart, on this screen. -1 when it can't be told. */
  CloudShelfReader.pageOfOffset = function (offset) {
    if (!placeReady()) return -1;
    const text = placeText(), index = Math.floor(Number(offset));
    if (!(index >= 0) || index >= text.nodes.length) return -1;
    return placePage(text, index);
  };

  CloudShelfReader.clearSearch = function () {
    if (window.CSS && CSS.highlights) { CSS.highlights.delete('cs-search'); CSS.highlights.delete('cs-search-current'); }
    return true;
  };

  /** The painted search marks as "all:current", for tests. */
  CloudShelfReader.searchMarks = function () {
    if (!(window.CSS && CSS.highlights)) return '0:0';
    const all = CSS.highlights.get('cs-search'), mark = CSS.highlights.get('cs-search-current');
    return ((all ? all.size : 0) + (mark ? mark.size : 0)) + ':' + (mark ? mark.size : 0);
  };
})();
