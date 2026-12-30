// daybook in the browser. No framework, no build step: this file is the app.
//
// The server holds the notes. This page keeps one note open, sends what is
// typed a moment after typing stops, and listens for changes from elsewhere.

import { language, scan } from './syntax.js';
import { words } from './words.js';

const $ = (id) => document.getElementById(id);
const ed = $('text');
const pad = (n) => String(n).padStart(2, '0');
const ymd = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
const dayPath = (day, name = 'note') => `daily/${day.slice(0, 4)}/${day}/${name}.md`;
const dayOf = (path) => /^daily\/\d{4}\/(\d{4}-\d\d-\d\d)\/([^/]+)$/.exec(path);
const enc = (path) => path.split('/').map(encodeURIComponent).join('/');
const esc = (s) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const date = (day) => new Date(day + 'T12:00:00');

// The first language the browser asks for that is here. Texts are looked up by their English.
const known = (tag) => {
  if (/^zh/i.test(tag)) return /hant|tw|hk|mo/i.test(tag) ? 'zh-Hant' : 'zh-Hans';
  const short = tag.slice(0, 2).toLowerCase();
  return short === 'pt' ? 'pt-BR' : short === 'en' || words[short] ? short : '';
};
const wanted = navigator.languages.find(known) ?? 'en', tongue = known(wanted), english = tongue === 'en';
const t = (text, ...given) => {
  let n = 0;
  return (words[tongue]?.[text] ?? text).replace(/%(?:(\d)\$)?(?:@|lld)/g, (all, i) => given[i ? i - 1 : n++] ?? all);
};
const locale = english ? 'en-GB' : wanted;
// Lowercase like everything else here, except in German, where nouns keep their capital.
const styled = (text) => (tongue === 'de' ? text : text.toLocaleLowerCase(wanted));
const alone = (d, weekday) => new Intl.DateTimeFormat(locale, { weekday }).format(d);
// A weekday keeps the form it has on its own, and a year needs no word behind it.
const spoken = (d, opt) => styled(new Intl.DateTimeFormat(locale, opt).formatToParts(d).map((p) => (p.type === 'weekday' ? alone(d, opt.weekday) : p.value)).join('').replace(/\s[\u0433\u0440]\.$/, ''));
const fmt = (day, opt) => spoken(date(day), opt);
const longDay = (day) => (english ? `${fmt(day, { weekday: 'long' })}, ${fmt(day, { day: 'numeric', month: 'long' })}` : fmt(day, { weekday: 'long', day: 'numeric', month: 'long' }));

document.documentElement.lang = tongue;
if (!english) {
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  while (walk.nextNode()) {
    const text = walk.currentNode.data.trim();
    if (words[tongue][text]) walk.currentNode.data = t(text);
  }
  for (const name of ['title', 'aria-label', 'placeholder', 'data-hint'])
    for (const el of document.querySelectorAll(`[${name}]`)) el.setAttribute(name, t(el.getAttribute(name)));
}
$('pair-how').innerHTML = esc(t('run %@ where the server runs, or look in its log, and enter the code here.')).replace('%@', '<code>daybook code</code>');

const narrow = matchMedia('(max-width: 820px)');
const files = new Map(); // path -> {hash, size, by, time}: what the server has
let seq = 0;             // how far we have followed the server's changes
let doc = null;          // the open note
let online = true;
let month = new Date();  // the month the calendar shows
let trail = null;        // where cmd-Z is, once it has left the browser's own undo
let pane = 'calendar';   // what the side pane shows

async function call(method, path, body, keepalive) {
  const res = await fetch('api/v1/' + path, { method, body, keepalive, headers: { 'X-Daybook': '1' } });
  if (res.status === 401) {
    if (!$('pair').open) $('pair').showModal();
    throw new Error('not paired');
  }
  return res;
}

// ---- The editor ----
//
// The note is a string. The page shows it as one element per line, drawn as
// Markdown: headings are headings, boxes are boxes. A line shows its Markdown
// characters only while the cursor or the selection is on it. The browser
// does the typing; after every change the string is read back from the page
// and the lines that changed are drawn again.

let value = '';   // the text of the open note
let plain = false; // not Markdown: show it as it is
let sel = [0, 0]; // the selection, as offsets into value: where it started, where it ends
let composing = false, dragging = false, typing = false, lastEdit = 0, stepStart = 0;
const undo = [], redo = [];

const TODO = /^(\s*)([-*+]) \[([ xX])\]( .*|)$/;
const FENCE = /^\s*(```|~~~)/, QUOTE = /^(\s*>+ ?)(.*)$/;
const INLINE = /(`[^`\n]+`)|(\*\*[^*\n]+?\*\*)|(~~[^~\n]+?~~)|(<u>[^<\n]+<\/u>)|(\[[^\]\n]+\]\([^)\s]+\))|(https?:\/\/[^\s<>)\]]+)|(\*[^*\s](?:[^*\n]*[^*\s])?\*|(?<!\w)_[^_\s](?:[^_\n]*[^_\s])?_(?!\w))/g;

const mk = (s) => `<span class="mk">${esc(s)}</span>`;

function inline(s) {
  let out = '', last = 0;
  for (const m of s.matchAll(INLINE)) {
    out += esc(s.slice(last, m.index));
    last = m.index + m[0].length;
    const t = m[0];
    if (m[1]) out += `<span class="c">${mk('`')}${esc(t.slice(1, -1))}${mk('`')}</span>`;
    else if (m[2]) out += `<b>${mk('**')}${esc(t.slice(2, -2))}${mk('**')}</b>`;
    else if (m[3]) out += `<s>${mk('~~')}${esc(t.slice(2, -2))}${mk('~~')}</s>`;
    else if (m[4]) out += `<u>${mk('<u>')}${esc(t.slice(3, -4))}${mk('</u>')}</u>`;
    else if (m[5]) {
      const i = t.indexOf('](');
      out += `${mk('[')}<span class="link" data-href="${esc(t.slice(i + 2, -1))}">${esc(t.slice(1, i))}</span>${mk(t.slice(i))}`;
    } else if (m[6]) out += `<span class="link" data-href="${esc(t)}">${esc(t)}</span>`;
    else out += `<i>${mk(t[0])}${esc(t.slice(1, -1))}${mk(t[0])}</i>`;
  }
  return out + esc(s.slice(last));
}

// mark draws one line: its class and its HTML. The text of the HTML is always
// exactly the line, so positions on the page are positions in the note.
function mark({ text: l, code, fence, tokens }) {
  let m;
  if (fence) return [code ? 'fence shut' : 'fence', esc(l)];
  if (code) return ['code', colored(l, tokens)];
  if ((m = /^(#{1,6}\s+)(.*)$/.exec(l))) return ['h h' + m[1].trim().length, mk(m[1]) + inline(m[2])];
  if ((m = TODO.exec(l)))
    return ['li todo' + (m[3] === ' ' ? '' : ' done'), `${m[1]}<span class="mk box">${m[2]} [${m[3]}]${m[4] ? ' ' : ''}</span>${inline(m[4].slice(1))}`];
  if ((m = /^(\s*)([-*+] )(.*)$/.exec(l))) return ['li', `${m[1]}<span class="mk dot">${m[2]}</span>${inline(m[3])}`];
  if ((m = QUOTE.exec(l))) return ['quote', mk(m[1]) + inline(m[2])];
  return ['', inline(l)];
}

function colored(l, tokens = []) {
  let out = '', last = 0;
  for (const [from, to, kind] of tokens) {
    out += `${esc(l.slice(last, from))}<span class="${kind}">${esc(l.slice(from, to))}</span>`;
    last = to;
  }
  return out + esc(l.slice(last));
}

// parse says what each line is drawn from: its text, the code block it sits in, and the room around that.
function parse(v, asIs) {
  let code = false, lang = null, open = null;
  const ls = v.split('\n').map((text) => {
    const l = { text, code, fence: !asIs && FENCE.test(text) };
    if (l.fence) {
      code = !code;
      lang = code ? language(text) : null;
      open = null;
    } else if (lang) [l.tokens, open] = scan(text, lang, open);
    l.quote = !asIs && !l.fence && !l.code && QUOTE.test(text);
    return l;
  });
  ls.forEach((l, i) => {
    const p = ls[i - 1];
    if (!p || asIs) return;
    p.below = (p.fence && p.code) || (p.quote && !l.quote);
    l.above = !p.below && ((l.fence && !l.code) || (l.quote && !p.quote));
  });
  for (const l of ls) {
    const [cls, html] = asIs ? ['', esc(l.text)] : mark(l);
    l.cls = ['line', cls, l.above && 'above', l.below && 'below'].filter(Boolean).join(' ');
    // A line with nothing to show still needs a place for the cursor.
    l.html = /^(<span class="mk">[^<]*<\/span>)?$/.test(html) ? html + '<br>' : html;
    l.key = l.cls + '\n' + l.html;
  }
  return ls;
}

// page draws a whole text for reading.
const page = (v, asIs) => parse(v, asIs).map((l) => `<div class="${l.cls}">${l.html}</div>`).join('');

// reconcile makes the page show these lines, touching only the ones that differ.
function reconcile() {
  const ls = parse(value, plain), kids = [...ed.childNodes];
  const ok = (k, i) => k._key === ls[i].key && k.textContent === ls[i].text;
  let p = 0, s = 0;
  while (p < kids.length && p < ls.length && ok(kids[p], p)) p++;
  while (s < kids.length - p && s < ls.length - p && ok(kids[kids.length - 1 - s], ls.length - 1 - s)) s++;
  for (const k of kids.slice(p, kids.length - s)) k.remove();
  const before = kids[kids.length - s] ?? null;
  for (let i = p; i < ls.length - s; i++) {
    const d = document.createElement('div');
    d.className = ls[i].cls;
    d.innerHTML = ls[i].html;
    d.spellcheck = !(plain || ls[i].code || ls[i].fence);
    d._key = ls[i].key;
    ed.insertBefore(d, before);
  }
  ed.classList.toggle('empty', value === '');
}

// Positions: the page's (node, offset) to an offset in the note, and back.
function offsetOf(n, o, root = ed) {
  let total = 0;
  if (n === root) {
    for (let i = 0; i < o; i++) total += root.childNodes[i].textContent.length + 1;
    return o && o === root.childNodes.length ? total - 1 : total;
  }
  let line = n;
  while (line.parentNode !== root) line = line.parentNode;
  for (let k = root.firstChild; k !== line; k = k.nextSibling) total += k.textContent.length + 1;
  const r = document.createRange();
  r.selectNodeContents(line);
  r.setEnd(n, o);
  return total + r.toString().length;
}

function point(pos) {
  let line = ed.firstChild;
  while (line.nextSibling && pos > line.textContent.length) {
    pos -= line.textContent.length + 1;
    line = line.nextSibling;
  }
  const w = document.createTreeWalker(line, NodeFilter.SHOW_TEXT);
  let t, last = null;
  while ((t = w.nextNode())) {
    if (pos <= t.length) return [t, pos];
    pos -= t.length;
    last = t;
  }
  return last ? [last, last.length] : [line, 0];
}

function getSel() {
  const s = getSelection();
  if (!s.rangeCount || !ed.contains(s.anchorNode)) return null;
  return [offsetOf(s.anchorNode, s.anchorOffset), offsetOf(s.focusNode, s.focusOffset)];
}

// activate shows the Markdown characters of the lines the selection touches.
function activate() {
  const lineOf = (pos) => value.slice(0, pos).split('\n').length - 1;
  const a = lineOf(Math.min(...sel)), b = lineOf(Math.max(...sel));
  for (const k of ed.querySelectorAll(':scope > .on')) k.classList.remove('on');
  if (document.activeElement !== ed) return;
  const touched = ed.children[a]?.matches('.code, .fence');
  // A keyboard that corrects words must not do so in code.
  for (const name of ['autocorrect', 'autocapitalize']) touched || plain ? ed.setAttribute(name, 'off') : ed.removeAttribute(name);
  for (let i = a; i <= b; i++) if (!ed.children[i]?.classList.contains('fence')) ed.children[i]?.classList.add('on');
  // The fences of a code block show while the cursor is anywhere in it.
  const kids = [...ed.children];
  let from = -1;
  kids.forEach((k, i) => {
    if (!k.classList.contains('fence')) return;
    if (from < 0) return void (from = i);
    if (from <= b && i >= a) kids[from].classList.add('on'), k.classList.add('on');
    from = -1;
  });
  if (from >= 0 && b >= from) kids[from].classList.add('on');
  // A new note gets its name once the cursor leaves its first line.
  if (doc?.fresh && a > value.split('\n').findIndex((l) => l.trim())) settle(doc);
}

function setSel(a, b = a) {
  sel = [a, b];
  ed.focus({ preventScroll: true });
  activate();
  const [n1, o1] = point(a), [n2, o2] = point(b);
  getSelection().setBaseAndExtent(n1, o1, n2, o2);
  (n2.nodeType === 3 ? n2.parentElement : n2).scrollIntoView({ block: 'nearest' });
}

// remember keeps the text as it was, for undo. A burst of typing is one step;
// anything else (enter, paste, a button) is a step of its own.
function remember(step) {
  const now = Date.now();
  if (step || !typing || now - lastEdit > 700 || now - stepStart > 2500) {
    undo.push({ value, sel });
    if (undo.length > 300) undo.shift();
    stepStart = now;
  }
  typing = !step;
  lastEdit = now;
  redo.length = 0;
}

// change replaces a range of the note and puts the cursor at a (to b).
function change(start, end, insert, a = start + insert.length, b = a) {
  remember(true);
  value = value.slice(0, start) + insert + value.slice(end);
  reconcile();
  if (a != null) setSel(a, b);
  changed();
}

// sync reads back what the browser did to the page.
function sync() {
  const s = getSel(), next = [...ed.childNodes].map((n) => n.textContent).join('\n');
  if (next !== value) remember();
  value = next;
  reconcile();
  if (s) setSel(...s);
  changed();
}

// changed runs after every edit made here: save soon, and keep a copy in case
// the server cannot be reached.
function changed() {
  if (!doc || doc.text === value) return;
  trail = null;
  doc.turns = (doc.turns ?? 0) + 1;
  doc.note = '';
  doc.text = value;
  doc.dirty = true;
  try {
    if (doc.fresh) localStorage.setItem('daybook:new:' + doc.dir, value);
    else localStorage.setItem('daybook:' + doc.path, JSON.stringify({ base: doc.base, text: doc.text }));
  } catch {}
  if (!doc.fresh) later(doc, 700);
  tag();
  status();
}

// load puts a text in the editor: a note being opened, or a change from elsewhere.
function load(next, keep) {
  const old = value, s = keep && document.activeElement === ed ? getSel() : null;
  value = next;
  undo.length = redo.length = 0;
  reconcile();
  if (!s) return activate();
  // Keep the cursor on the text it was on.
  let pre = 0, suf = 0;
  while (pre < old.length && pre < next.length && old[pre] === next[pre]) pre++;
  while (suf < old.length - pre && suf < next.length - pre && old[old.length - 1 - suf] === next[next.length - 1 - suf]) suf++;
  const move = (p) => (p <= pre ? p : p >= old.length - suf ? p + next.length - old.length : pre);
  setSel(move(s[0]), move(s[1]));
}

function lineAt(pos) {
  const start = value.lastIndexOf('\n', pos - 1) + 1;
  let end = value.indexOf('\n', pos);
  if (end < 0) end = value.length;
  return { start, end, text: value.slice(start, end) };
}

function toggleTodo(l, a, b) {
  const m = TODO.exec(l.text);
  if (m) return change(l.start + m[1].length + 3, l.start + m[1].length + 4, m[3] === ' ' ? 'x' : ' ', a, b);
  const bullet = /^(\s*)([-*+] )?/.exec(l.text);
  const at = l.start + bullet[0].length, marker = bullet[2] ? '[ ] ' : '- [ ] ';
  change(at, at, marker, a + marker.length, b + marker.length);
}

// Opening a code block closes it too, unless a fence further down already does.
function fence() {
  const a = sel[0], l = lineAt(a), m = /^([ \t]*)(`{3,})[\p{L}\p{N}+#-]*$/u.exec(l.text);
  if (!m || a !== sel[1] || a !== l.end) return false;
  const ls = parse(value);
  if (ls[value.slice(0, l.start).split('\n').length - 1].code || ls.filter((x) => x.fence).length % 2 === 0) return false;
  const inside = '\n' + m[1];
  change(a, a, inside + '\n' + m[1] + m[2], a + inside.length, a + inside.length);
  return true;
}

// Enter continues a list, ends it on an empty item, and keeps the indent.
function enter() {
  const a = Math.min(...sel), b = Math.max(...sel), l = lineAt(a);
  const m = a === b && /^(\s*)([-*+] \[[ xX]\] |[-*+] |(\d+)([.)]) |> )(.*)$/.exec(l.text);
  if (m && a >= l.start + m[1].length + m[2].length) {
    if (!m[5].trim()) return change(l.start, l.end, '');
    let marker = m[2];
    if (m[3]) marker = Number(m[3]) + 1 + m[4] + ' ';
    else if (marker.includes('[')) marker = marker.slice(0, 2) + '[ ] ';
    return change(a, a, '\n' + m[1] + marker);
  }
  const indent = /^[ \t]*/.exec(l.text)[0];
  change(a, b, '\n' + (a >= l.start + indent.length ? indent : ''));
}

// wrap puts marks around the selection, or takes them off again. With nothing
// selected it leaves the cursor between a fresh pair.
function wrap(open, close = open) {
  const a = Math.min(...sel), b = Math.max(...sel);
  if (value.slice(a - open.length, a) === open && value.slice(b, b + close.length) === close)
    return change(a - open.length, b + close.length, value.slice(a, b), a - open.length, b - open.length);
  change(a, b, open + value.slice(a, b) + close, a + open.length, b + open.length);
}

// prefix swaps what a line starts with. Pressing heading again goes a level
// deeper, and after the third back to plain text.
function prefix(kind) {
  const l = lineAt(Math.min(...sel)), m = /^(\s*)(#{1,6} |[-*+] \[[ xX]\] |[-*+] )?/.exec(l.text), old = m[2] ?? '';
  const next = kind === 'heading' ? (!old.startsWith('#') ? '# ' : old.length < 4 ? '#' + old : '') : kind === 'todo' ? (old.includes('[') ? '' : '- [ ] ') : old === '- ' ? '' : '- ';
  const at = l.start + m[1].length, d = next.length - old.length;
  change(at, at + old.length, next, Math.max(at, sel[0] + d), Math.max(at, sel[1] + d));
}

// code makes part of a line inline code and whole lines a block. Inside a block it takes the fences off again.
function code() {
  const a = Math.min(...sel), top = Math.max(...sel), b = top - (top - a > 1 && value[top - 1] === '\n' ? 1 : 0);
  const ls = parse(value), index = (p) => value.slice(0, p).split('\n').length - 1;
  const start = (i) => ls.slice(0, i).reduce((n, l) => n + l.text.length + 1, 0);
  const text = (i, j) => ls.slice(i, j).map((l) => l.text).join('\n');
  const first = index(a), last = index(b);
  if (ls[first].code || ls[first].fence) {
    let open = first;
    while (!ls[open].fence || ls[open].code) open--;
    let close = ls.findIndex((l, i) => i > open && l.fence);
    if (close < 0) close = ls.length;
    const inner = text(open + 1, close), from = start(open), gone = ls[open].text.length + 1;
    const at = (p) => Math.min(Math.max(from, p - gone), from + inner.length);
    return change(from, from + text(open, close + 1).length, inner, at(a), at(b));
  }
  if (ls.slice(first, last + 1).some((l) => l.fence)) return;
  const from = start(first), whole = text(first, last + 1);
  if (first === last && b > a && b - a < whole.length) {
    sel = [a, b];
    return wrap('`');
  }
  change(from, from + whole.length, '```\n' + whole + '\n```', a + 4, b + 4);
}

const commands = {
  bold: () => wrap('**'),
  italic: () => wrap('*'),
  underline: () => wrap('<u>', '</u>'),
  heading: () => prefix('heading'),
  todo: () => prefix('todo'),
  list: () => prefix('list'),
  code,
  undo: () => undoStep(false),
  redo: () => undoStep(true),
};

// The bar keeps the keyboard up: a press must not take the cursor out of the note.
$('bar').addEventListener('pointerdown', (e) => {
  const name = e.target.closest('button')?.dataset.do;
  if (!name) return;
  e.preventDefault();
  sel = getSel() ?? sel;
  commands[name]();
});
ed.addEventListener('focus', () => document.body.classList.add('typing'));
ed.addEventListener('blur', () => document.body.classList.remove('typing'));
// Inside Home Assistant the page is a frame, and only the window around it knows about the keyboard.
function outer() {
  let w = window, bottom = innerHeight;
  try {
    while (w !== w.parent && w.frameElement) {
      const r = w.frameElement.getBoundingClientRect();
      bottom = r.top + Math.min(bottom, r.height);
      w = w.parent;
    }
  } catch {
    return [window, innerHeight];
  }
  return [w, bottom];
}
// Keep the bar on top of the keyboard, which covers the bottom of the page.
function lift() {
  let gap = 0;
  try {
    const [w, bottom] = outer(), v = w.visualViewport;
    // Browsers disagree on what a frame's position is measured from once the page is panned; page coordinates they agree on.
    if (v && w !== window) gap = bottom - w.document.documentElement.getBoundingClientRect().top - v.pageTop - v.height;
    else if (v) gap = bottom - v.height - v.offsetTop;
  } catch {}
  $('bar').style.bottom = Math.max(0, gap) + 'px';
}
for (const type of ['resize', 'scroll']) {
  outer()[0].visualViewport?.addEventListener(type, lift);
  outer()[0].addEventListener(type, lift, { passive: true });
}
// Not every pan of the page is announced, so look again while the keyboard is up.
let lifting = 0;
ed.addEventListener('focus', () => {
  clearInterval(lifting);
  lifting = setInterval(lift, 250);
  lift();
});
ed.addEventListener('blur', () => clearInterval(lifting));

// back takes one step from one stack to the other: undo, or redo.
function back(from, to) {
  if (!from.length) return false;
  to.push({ value, sel });
  const s = from.pop();
  value = s.value;
  reconcile();
  setSel(...s.sel);
  changed();
  return true;
}

// Undo first goes through what was typed since the note was opened, then on
// through every saved version of it. It does not run out.
// Steps through versions wait for each other, however fast the key repeats.
let walking = Promise.resolve();
const undoStep = (forward) => (forward ? back(redo, undo) : back(undo, redo)) || (walking = walking.then(() => travel(forward ? 1 : -1)));

ed.addEventListener('beforeinput', (e) => {
  const t = e.inputType;
  if (t === 'insertParagraph' || t === 'insertLineBreak') {
    e.preventDefault();
    sel = getSel() ?? sel;
    if (!fence()) enter();
  } else if (t === 'insertText' && e.data === ' ' && !composing) {
    sel = getSel() ?? sel;
    if (fence()) e.preventDefault();
  } else if (t === 'historyUndo' || t === 'historyRedo') {
    e.preventDefault();
    undoStep(t === 'historyRedo');
  } else if (t.startsWith('format') || t === 'insertFromDrop') e.preventDefault();
});

ed.addEventListener('compositionstart', () => (composing = true));
ed.addEventListener('compositionend', () => {
  composing = false;
  sync();
});
ed.addEventListener('input', (e) => e.isComposing || composing || sync());

ed.addEventListener('paste', (e) => {
  e.preventDefault();
  sel = getSel() ?? sel;
  change(Math.min(...sel), Math.max(...sel), e.clipboardData.getData('text/plain').replace(/\r\n?/g, '\n'));
});

ed.addEventListener('keydown', (e) => {
  const mod = e.metaKey || e.ctrlKey, key = e.key.toLowerCase();
  sel = getSel() ?? sel;
  activate(); // the line must show its Markdown before the key moves through it
  const a = Math.min(...sel), b = Math.max(...sel);
  if (mod && key === 's') {
    e.preventDefault();
    if (doc) push(doc);
  } else if (mod && key === 'z') {
    e.preventDefault();
    undoStep(e.shiftKey);
  } else if (mod && key === 'enter') {
    e.preventDefault();
    toggleTodo(lineAt(a), ...sel);
  } else if (mod && 'biu'.includes(key) && key.length === 1) {
    e.preventDefault();
    commands[{ b: 'bold', i: 'italic', u: 'underline' }[key]]();
  } else if (key === 'tab' && !mod && !e.altKey) {
    e.preventDefault();
    if (!e.shiftKey && fence()) return;
    const first = lineAt(a), last = lineAt(b), block = value.slice(first.start, last.end);
    const next = block.split('\n').map((l) => (e.shiftKey ? l.replace(/^(\t| {1,4})/, '') : '\t' + l)).join('\n');
    const d0 = next.split('\n')[0].length - block.split('\n')[0].length, d = next.length - block.length;
    const at = (p) => Math.max(first.start, p + (p === a ? d0 : d));
    if (d) change(first.start, last.end, next, at(sel[0]), at(sel[1]));
  }
});

// The lines that show their Markdown follow the cursor. While the mouse is
// down they stay put, so text does not move under the pointer.
document.addEventListener('selectionchange', () => {
  const s = !composing && !dragging && getSel();
  if (s) {
    sel = s;
    activate();
  }
});
ed.addEventListener('blur', activate);
ed.addEventListener('focus', activate);
document.addEventListener('mouseup', () => {
  if (!dragging) return;
  dragging = false;
  sel = getSel() ?? sel;
  activate();
});

// tick is a press on a box: it ticks, and nothing else. No cursor moves there and no keyboard comes up.
function tick(box) {
  const line = box.parentNode, md = line.parentNode;
  if (line.classList.contains('on')) return false;
  const start = offsetOf(line, 0, md);
  if (md === ed) {
    if (!ed.isContentEditable) return false;
    const focused = document.activeElement === ed;
    toggleTodo({ start, text: line.textContent }, focused ? sel[0] : null, focused ? sel[1] : null);
    return true;
  }
  const path = md.closest('.card[data-path]')?.dataset.path;
  if (!path || cards.get(path)?.text == null) return false;
  history.replaceState(null, '', '#' + enc(path));
  open(path, true).then(() => {
    if (doc?.path === path && ed.isContentEditable && start <= value.length) toggleTodo(lineAt(start), null, null);
  });
  return true;
}

$('scroll').addEventListener('mousedown', (e) => {
  if (e.target !== $('scroll') || !doc || !ed.isContentEditable) return;
  e.preventDefault();
  setSel(value.length);
});

ed.addEventListener('mousedown', (e) => {
  const box = e.target.closest?.('.box');
  if (box && tick(box)) return e.preventDefault();
  dragging = true;
});

// A finger gets there before the mouse events do, and before the browser decides to start typing.
let finger = null;
addEventListener('touchstart', (e) => (finger = e.touches.length === 1 ? e.touches[0] : null), { passive: true });
addEventListener('touchend', (e) => {
  const t = e.changedTouches[0], box = e.target.closest?.('.box');
  if (box && finger && Math.hypot(t.clientX - finger.clientX, t.clientY - finger.clientY) < 10 && tick(box)) e.preventDefault();
}, { passive: false });

ed.addEventListener('click', (e) => {
  const href = e.target.closest?.('.link')?.dataset.href;
  if (href && (e.metaKey || e.ctrlKey) && /^https?:\/\//.test(href)) window.open(href, '_blank', 'noopener');
});

// A click on the empty part of the card puts the cursor at the end of the note.
ed.parentNode.addEventListener('mousedown', (e) => {
  if (e.target === ed.parentNode && ed.isContentEditable) {
    e.preventDefault();
    setSel(value.length);
  }
});

// ---- Saving and syncing the open note ----

function later(d, ms) {
  clearTimeout(d.timer);
  d.timer = setTimeout(() => push(d), ms);
}

// push sends the note with the version it was based on. If the note changed
// on the server meanwhile, the server merges and returns the result.
// version is the text of one saved version. An error page is not one.
async function version(hash) {
  const res = await call('GET', 'object/' + hash);
  if (!res.ok) throw new Error('server error');
  return res.text();
}

async function push(d, keepalive) {
  clearTimeout(d.timer);
  if (d.sending || !d.dirty || d.fresh) return;
  d.sending = true;
  d.dirty = false;
  const sent = d.text;
  try {
    const res = await call('PUT', `file/${enc(d.path)}?base=${d.base}`, sent, keepalive);
    if (!res.ok) throw new Error((await res.json()).error);
    const r = await res.json();
    if (!r.merged) {
      d.base = r.hash;
    } else if (d.text === sent && !(d === doc && composing)) {
      const next = r.content ?? (await version(r.hash));
      if (d.text === sent && !(d === doc && composing)) {
        d.base = r.hash;
        show(d, next);
      } else d.base = r.sent;
    } else {
      // More was typed while the request was out. The server kept what was
      // sent, so the next push merges on top of exactly that.
      d.base = r.sent;
    }
    if (r.merged ? d.base !== r.hash : d.text !== sent) d.dirty = true;
    if (r.flag === 'overlap') d.note = t('merged with another device, both versions kept');
    d.failed = '';
    online = true;
  } catch (err) {
    d.dirty = true;
    d.failed = t(err.message);
    online = navigator.onLine && !(err instanceof TypeError);
  }
  d.sending = false;
  if (d.dirty) later(d, d.failed ? 4000 : composing ? 1000 : 0);
  else try { localStorage.removeItem('daybook:' + d.path); } catch {}
  status();
}

// show takes a text that came from the server.
function show(d, next) {
  d.text = next;
  if (d === doc) load(next, true);
}

// remote is called when the server reports a change to the open note.
async function remote(c) {
  const d = doc;
  if (c.hash === d.base) return;
  if (d.dirty || d.sending) return later(d, 0); // our push will come back merged
  const next = c.hash ? await version(c.hash) : '';
  if (d.dirty || d.sending) return later(d, 0);
  // A word that is still being composed would be thrown away.
  if (d === doc && composing) return void setTimeout(() => doc === d && remote(c).catch(() => {}), 500);
  d.base = c.hash;
  show(d, next);
}

// travel steps through the saved versions of the open note. Every step is an
// ordinary edit, so going back never throws anything away.
async function travel(step) {
  const d = doc;
  if (d.fresh) return;
  const turns = d.turns;
  try {
    if (!trail) {
      if (step > 0) return;
      await push(d);
      const list = [];
      const past = await (await call('GET', 'history/' + enc(d.path))).json();
      if (doc !== d || d.turns !== turns) return;
      for (const e of past) if (e.hash && e.hash !== list.at(-1)) list.push(e.hash);
      trail = { list, at: list.lastIndexOf(d.base) };
    }
    const at = trail.at + step;
    if (at < 0 || at >= trail.list.length) return;
    const body = await version(trail.list[at]);
    if (doc !== d || !trail || d.turns !== turns) return;
    trail.at = at;
    show(d, body);
    d.dirty = true;
    later(d, 700);
    status();
  } catch {}
}

// status says that a note is being saved, and shortly that it was; anything wrong stays in sight.
function status() {
  const el = $('status'), was = el._doc === doc ? el.textContent : '';
  const saving = t('saving'), saved = t('saved');
  let s = !doc || doc.fresh ? '' : !online ? t('offline, kept on this device') : doc.failed || (doc.dirty || doc.sending ? saving : doc.note);
  if (!s && (was === saving || was === saved)) s = saved;
  el._doc = doc;
  if (s === was) return;
  el.textContent = s;
  el.className = s === saved ? 'saved' : s === saving ? 'saving' : '';
}

// editable switches typing on, as plain text where the browser can.
function editable(yes) {
  try { ed.contentEditable = yes ? 'plaintext-only' : 'false'; } catch { ed.contentEditable = 'true'; }
}

// A new note has no file yet. Its first line becomes its name, so that is
// where it starts: with a heading to fill in. In a day it becomes one more
// card of that day; from the book it goes in book/.
const nameOf = (v) => bare((v.split('\n').find((l) => l.trim()) ?? '').replace(/^\s*(#{1,6}\s+|[-*+] (\[[ xX]\] )?|>+ ?)/, '')).replace(/[*_]/g, '')
  .split('/').map(clean).filter(Boolean).join('/').slice(0, 120);
const clean = (s) => s.replace(/[\\:*?"<>|#%\x00-\x1f]/g, ' ').replace(/\s+/g, ' ').trim().replace(/^\.+|[. ~]+$/g, '');

// where is the path of the open note, or for a new one a stand-in in its folder.
const where = () => (doc.fresh ? doc.dir + '\u0000' : doc.path);

function fresh(dir) {
  if (doc?.fresh && doc.dir === dir) return;
  leave();
  trail = null;
  let draft = '';
  try { draft = localStorage.getItem('daybook:new:' + dir) ?? ''; } catch {}
  doc = { path: '', dir, fresh: true, base: '', text: draft || '# ', dirty: false, sending: false, timer: 0, failed: '', note: '' };
  header();
  side();
  plain = false;
  ed.classList.remove('plain');
  editable(true);
  banner('');
  load(doc.text);
  stack();
  status();
  setSel(value.length);
}

// free is a path in a folder that nothing else has, with a number behind the name if need be.
function free(name, dir, taken, folder) {
  const dot = folder ? -1 : name.lastIndexOf('.'), stem = dot < 0 ? name : name.slice(0, dot), ext = dot < 0 ? '' : name.slice(dot);
  let path = dir + name;
  for (let n = 2; taken.has(path.toLowerCase()); n++) path = `${dir}${stem} ${n}${ext}`;
  return path;
}

// settle gives a new note its file, named after its first line. In the book a
// / in that line makes folders. From here on it is a note like any other.
function settle(d) {
  let name = d.fresh && nameOf(d.text);
  if (!name) return;
  if (d.dir !== 'book/') name = name.replaceAll('/', ' ');
  const path = free(name + '.md', d.dir, new Set([...files.keys()].map((p) => p.toLowerCase())));
  try {
    localStorage.setItem('daybook:' + path, JSON.stringify({ base: '', text: d.text }));
    localStorage.removeItem('daybook:new:' + d.dir);
  } catch {}
  d.path = path;
  d.fresh = false;
  d.dirty = true;
  if (d === doc) {
    history.replaceState(null, '', '#' + enc(path));
    header();
    tag();
    side();
    stack();
  }
  later(d, 0);
}

// leave is what happens to the open note when another takes its place: it is
// named if it was new, sent, and kept at hand to draw as a card.
function leave() {
  if (!doc) return;
  settle(doc);
  if (doc.path) cards.set(doc.path, { hash: files.get(doc.path)?.hash, text: doc.text });
  push(doc);
}

// open makes a note the one being edited. stay keeps the page where it is,
// for moving between the cards of a day.
async function open(path, stay) {
  leave();
  trail = null;
  const d = (doc = { path, base: '', text: '', dirty: false, sending: false, timer: 0, failed: '', note: '' });
  header();
  side();
  let body = '', base = '', binary = false;
  if (moving.has(path)) {
    editable(false);
    await moving.get(path);
    if (doc !== d) return;
  }
  const have = cards.get(path);
  if (have?.text != null && have.hash && have.hash === files.get(path)?.hash) {
    body = have.text; // drawn as a card a moment ago: no need to ask again
    base = have.hash;
  } else {
    editable(false);
    try {
      const res = await call('GET', 'file/' + enc(path));
      if (res.ok) {
        binary = !res.headers.get('Content-Type').startsWith('text/');
        body = binary ? '' : await res.text();
        base = res.headers.get('X-Daybook-Hash');
      }
      online = true;
    } catch {
      online = false;
    }
    if (doc !== d) return;
  }
  d.base = base;
  d.text = body;
  // Text typed earlier that never reached the server is still here.
  let draft = null;
  try { draft = JSON.parse(localStorage.getItem('daybook:' + path)); } catch {}
  if (draft && draft.text !== body) {
    d.base = draft.base;
    d.text = draft.text;
    d.dirty = true;
  }
  // Markdown gets drawn; other text files, and very large ones, show as they are.
  plain = !/\.(md|markdown)$/i.test(path) || d.text.length > 300000;
  ed.classList.toggle('plain', plain);
  editable(!binary);
  banner(binary ? t('this file is not text, so it cannot be edited here.') : '');
  load(d.text);
  tag();
  stack();
  if (!stay) $('scroll').scrollTop = 0;
  if (d.dirty) later(d, 0);
  status();
  if (!binary && !stay && matchMedia('(min-width: 821px)').matches) setSel(value.length);
}

// listen follows the server: one request that stays open until something changes.
async function listen() {
  for (;;) {
    try {
      const res = await call('GET', `changes?since=${seq}&wait=${seq ? 25 : 0}`);
      if (!res.ok) throw new Error('server error');
      const cs = await res.json();
      if (cs.reset) {
        seq = 0;
        files.clear();
        continue;
      }
      for (const c of cs.changes) {
        // An edit from elsewhere beats a delete that has not been sent yet.
        if (binned?.path === c.path && c.hash !== binned.base) restore(false);
        if (binned?.path === c.path) {
          binned.entry = c;
          continue;
        }
        if (c.hash) files.set(c.path, c);
        else files.delete(c.path);
        if (doc && c.path === doc.path) remote(c).catch(() => {});
      }
      const first = !seq;
      if (first || cs.changes.some((c) => !c.path.startsWith('daily/'))) await readTitles();
      seq = cs.seq;
      if (!online && doc?.dirty) later(doc, 0);
      online = true;
      if (cs.changes.length || first) {
        side();
        stack();
      }
    } catch (err) {
      if (err.message === 'not paired') return;
      online = false;
      await sleep(3000);
    }
    status();
  }
}

// ---- Header, calendar, book ----

function header() {
  const m = dayOf(where());
  if (m) {
    const near = { [ymd(new Date())]: t('today'), [ymd(shift(-1))]: t('yesterday'), [ymd(shift(1))]: t('tomorrow') }[m[1]];
    const long = longDay(m[1]);
    $('title').textContent = near ?? long;
    $('subtitle').textContent = `${near ? long : m[1].slice(0, 4)} \u00b7 ${t('week %lld', week(date(m[1])))}`;
  }
  document.body.classList.toggle('single', !m);
  $('delete').hidden = doc.fresh || (m && m[2] === 'note.md'); // a day keeps its own note
  $('add').hidden = !m || doc.fresh;
  marks();
  document.title = (m ? $('title').textContent : doc.fresh ? t('new note') : nameIn(doc.path)) + ' \u00b7 daybook';
}

// pill names a note of a day that does not open with its own name; a day's own note simply comes first.
function pill(path, text) {
  const m = dayOf(path), stem = m?.[2].replace(/\.md$/, ''), own = nameOf(text).replaceAll('/', ' ');
  return !m || m[2] === 'note.md' || own.toLowerCase() === stem.toLowerCase() ? '' : `<span class="pill"><span>${esc(stem)}</span></span>`;
}
const tag = () => ($('label').innerHTML = doc.fresh ? '' : pill(doc.path, doc.text));

// stack draws the rest of the day around the open note. Every file in the
// day's folder is a card: the day's own note first, then the others by name,
// whoever wrote them. A click in a card makes it the one being edited.
const cards = new Map(); // path -> {hash, text}
const TRASH = $('delete').innerHTML;
async function stack() {
  const d = doc, m = d && dayOf(where());
  if (!m) return void ($('above').innerHTML = $('others').innerHTML = '');
  const dir = `daily/${m[1].slice(0, 4)}/${m[1]}/`, first = dir + 'note.md';
  const list = [...files.keys()].filter((p) => p.startsWith(dir) && !p.slice(dir.length).includes('/'));
  if (!d.fresh && !list.includes(d.path)) list.push(d.path);
  list.sort((a, b) => (b === first) - (a === first) || a.localeCompare(b));
  try {
    for (const p of list) {
      const f = files.get(p);
      if (p === d.path || cards.get(p)?.hash === f.hash) continue;
      const res = await call('GET', 'object/' + f.hash);
      cards.set(p, { hash: f.hash, text: res.ok && res.headers.get('Content-Type').startsWith('text/') ? await res.text() : null });
    }
  } catch {
    return;
  }
  if (doc !== d) return;
  const draw = (p) => {
    const c = cards.get(p), asIs = !/\.(md|markdown)$/i.test(p);
    const bin = p === first ? '' : `<button class="ghost icon tool" data-delete="${esc(p)}" title="${esc(t('delete'))}" aria-label="${esc(t('delete'))}">${TRASH}</button>`;
    const body = c.text == null ? esc(t('not a text file')) : page(c.text.replace(/\n$/, ''), asIs);
    return `<section class="card" data-path="${esc(p)}">${bin}<div class="head">${pill(p, c.text ?? '')}</div><div class="md${asIs ? ' plain' : ''}${c.text === '' ? ' empty' : ''}" data-hint="${esc(t('empty'))}">${body}</div></section>`;
  };
  const at = d.fresh ? list.length : list.indexOf(d.path);
  $('above').innerHTML = list.slice(0, at).map(draw).join('');
  $('others').innerHTML = list.slice(at + 1).map(draw).join('');
}

// A click in a card of the day moves the editing there, cursor where you clicked.
$('scroll').addEventListener('mousedown', async (e) => {
  const card = e.target.closest('.card[data-path]');
  if (!card || e.target.closest('button') || cards.get(card.dataset.path)?.text == null) return;
  e.preventDefault();
  const md = card.querySelector('.md'), path = card.dataset.path, box = e.target.closest('.box');
  if (box) return void tick(box);
  const r = document.caretPositionFromPoint?.(e.clientX, e.clientY) ?? document.caretRangeFromPoint?.(e.clientX, e.clientY);
  const node = r?.offsetNode ?? r?.startContainer;
  const at = node && md.contains(node) ? offsetOf(node, r.offset ?? r.startOffset, md) : null;
  history.replaceState(null, '', '#' + enc(path));
  await open(path, true);
  if (doc?.path !== path || !ed.isContentEditable) return;
  setSel(Math.min(at ?? value.length, value.length));
});

function week(d) {
  const t = new Date(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()));
  t.setUTCDate(t.getUTCDate() + 4 - (t.getUTCDay() || 7));
  return Math.ceil(((t - Date.UTC(t.getUTCFullYear(), 0, 1)) / 864e5 + 1) / 7);
}

// The calendar and the book share a pane, and each keeps its own place in it.
const places = { calendar: 0, book: 0 };
let drawn = 'calendar';
function side() {
  const daily = pane === 'calendar', turned = pane !== drawn;
  if (turned) places[drawn] = $('side').scrollTop;
  drawn = pane;
  $('calendar').hidden = !daily;
  $('book').hidden = daily;
  marks();
  daily ? calendar() : book();
  if (turned) $('side').scrollTop = places[pane];
}

// marks shows on the rail where you are. On a phone the rail is the tab bar, and one tab is on at a time.
function marks() {
  const n = narrow.matches, shown = document.body.classList.contains('side'), finding = n && $('palette').open;
  const m = doc && dayOf(where());
  const today = !finding && !!m && m[1] === ymd(new Date()) && (!n || !shown);
  $('go-calendar').classList.toggle('on', !finding && pane === 'calendar' && (n ? shown : !today));
  $('go-book').classList.toggle('on', !finding && pane === 'book' && (!n || shown));
  $('go-search').classList.toggle('on', finding);
  $('go-today').classList.toggle('on', today);
  $('go-today').firstElementChild.textContent = new Date().getDate();
}

// calendar draws the month in view and the ones before it: the past is what
// you come back for. More months are drawn as the last ones scroll into view.
let shown = 3;
const more = new IntersectionObserver((seen) => {
  if ($('calendar').hidden || !seen.some((e) => e.isIntersecting)) return;
  shown += 6;
  calendar();
}, { root: $('side'), rootMargin: '600px' });

function calendar() {
  const marks = new Map(); // day -> what was written that day
  for (const [path, f] of files) {
    const m = dayOf(path);
    if (!m) continue;
    const k = marks.get(m[1]) ?? marks.set(m[1], {}).get(m[1]);
    if (m[2] !== 'note.md') k.agents = true;
    else if (f.size) k.note = true;
  }
  const open = doc && dayOf(where())?.[1], today = ymd(new Date());
  const name = (d) => spoken(d, { month: 'long', year: 'numeric' });
  $('month').dataset.first = name(month);
  if (!$('side').scrollTop) $('month').textContent = name(month);
  let html = '';
  for (let back = 0; back < shown; back++) {
    const first = new Date(month.getFullYear(), month.getMonth() - back, 1), d = new Date(first);
    d.setDate(1 - ((d.getDay() + 6) % 7)); // back to monday
    if (back) html += `<h3>${name(first)}</h3>`;
    html += '<div class="days"><span></span>' + t('mo tu we th fr sa su').split(' ').map((n) => `<span>${n}</span>`).join('');
    for (let i = 0; i < 42; i++) {
      if (i % 7 === 0) {
        if (i >= 28 && d.getMonth() !== first.getMonth()) break;
        html += `<span class="wk">${week(d)}</span>`;
      }
      const day = ymd(d), k = marks.get(day) ?? {};
      if (d.getMonth() !== first.getMonth()) html += '<i></i>';
      else html += `<a href="#${dayPath(day)}" class="${[day === today && 'today', day === open && 'open'].filter(Boolean).join(' ')}"><b>${d.getDate()}</b><em>${k.note ? '<i></i>' : ''}${k.agents ? '<i class="ring"></i>' : ''}</em></a>`;
      d.setDate(d.getDate() + 1);
    }
    html += '</div>';
  }
  $('months').innerHTML = html + '<div id="more"></div>';
  more.disconnect();
  more.observe($('more'));
}

// The header names the month that has scrolled up to it.
$('side').addEventListener('scroll', () => {
  if ($('calendar').hidden) return;
  const at = reading();
  $('month').textContent = at ? $('months').querySelectorAll('h3')[at - 1].textContent : $('month').dataset.first;
}, { passive: true });

function reading() {
  const edge = $('month').getBoundingClientRect().bottom + 16;
  let at = 0;
  for (const h of $('months').querySelectorAll('h3')) {
    if (h.getBoundingClientRect().top > edge) break;
    at++;
  }
  return at;
}

// A jump to another month starts the list again from there.
function turn(to) {
  month = to;
  shown = 3;
  $('side').scrollTop = 0;
  calendar();
}

// glide moves the list to a month that is near, and starts again from one that is far.
function glide(to) {
  let back = (month.getFullYear() - to.getFullYear()) * 12 + month.getMonth() - to.getMonth();
  const side = $('side'), days = () => $('months').querySelectorAll('.days');
  const top = (el) => side.scrollTop + el.getBoundingClientRect().top - $('month').parentElement.getBoundingClientRect().bottom - 8;
  if ($('calendar').hidden || !side.offsetParent || !days().length || back < -12 || back >= shown + 12) return turn(to);
  if (back >= shown) {
    shown = back + 2;
    calendar();
  }
  if (back < 0) {
    const at = reading();
    month = to;
    shown -= back;
    calendar();
    side.scrollTo({ top: top(days()[at - back]), behavior: 'instant' });
    back = 0;
  }
  side.scrollTo({ top: top(days()[back]), behavior: 'smooth' });
}

// bare strips Markdown marks, for places that show a line as plain words.
const bare = (s) => s.replace(/\[([^\]]+)\]\([^)]+\)/g, '$1').replace(/\*\*|~~|`/g, '').trim();

// Notes go by their first line, which the server reads for us; one without words goes by its file.
let titles = {};
const nameIn = (path) => titles[path] || path.slice(path.lastIndexOf('/') + 1).replace(/\.md$/i, '');
async function readTitles() {
  try {
    const res = await call('GET', 'titles');
    if (res.ok) titles = await res.json();
  } catch {}
}

// Folders are closed until they are opened, and then stay that way.
let unfolded = new Set();
try { unfolded = new Set(JSON.parse(localStorage.getItem('daybook:open')) ?? []); } catch {}
function fold(folder, open = !unfolded.has(folder)) {
  open ? unfolded.add(folder) : unfolded.delete(folder);
  try { localStorage.setItem('daybook:open', JSON.stringify([...unfolded])); } catch {}
  book();
}

const order = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' }).compare;
const parent = (id) => id.slice(0, id.replace(/\/$/, '').lastIndexOf('/') + 1);

// rows lists what the book shows: of each open folder its folders first, then its notes by name.
function rows(carrying) {
  const paths = [...files.keys()].filter((p) => !p.startsWith('daily/')), out = [];
  const level = (at, depth) => {
    const here = paths.filter((p) => p.startsWith(at)).map((p) => p.slice(at.length));
    const folders = new Set(here.filter((p) => p.includes('/')).map((p) => p.split('/')[0]));
    if (!at) folders.delete('book');
    for (const name of [...folders].sort(order)) {
      const id = at + name + '/';
      out.push({ id, name, depth, kind: 'folder', folder: id, home: at });
      if (unfolded.has(id)) level(id, depth + 1);
    }
    // No note is called this: a name cannot hold a colon.
    if (carrying && at.startsWith('book/')) out.push({ id: at + ':new', name: t('new folder'), depth, kind: 'fresh', folder: at, home: at });
    out.push(...here.filter((p) => !p.includes('/')).map((p) => ({ id: at + p, name: nameIn(at + p), depth, kind: 'note', folder: at, home: at }))
      .sort((a, b) => order(a.name, b.name) || order(a.id, b.id)));
  };
  level('book/', 0);
  level('', 0);
  return out;
}

const CHEVRON = '<svg viewBox="0 0 24 24"><path d="M9.5 6l6 6-6 6"/></svg>', PLUS = '<svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg>';
const rowHTML = (r) => `${{ folder: CHEVRON, fresh: PLUS, note: '' }[r.kind]}<span>${esc(r.name)}</span>`;

// book redraws the list around the rows that stay: the one under a finger must not leave the page.
function book() {
  const list = rows(drag?.up), box = $('rows'), have = new Map([...box.children].map((el) => [el.dataset.id, el]));
  const ids = new Set(list.map((r) => r.id));
  for (const [id, el] of have) if (!ids.has(id)) el.remove();
  list.forEach((r, i) => {
    const el = have.get(r.id) ?? document.createElement('a'), html = rowHTML(r);
    if (el._html !== html) el.innerHTML = el._html = html;
    el.dataset.id = r.id;
    el.draggable = false;
    if (r.kind === 'note') el.href = '#' + enc(r.id);
    else {
      el.tabIndex = 0;
      el.role = 'button';
      if (r.kind === 'folder') el.ariaExpanded = unfolded.has(r.id);
    }
    const aimed = drag?.up && r.kind !== 'note' && drag.target === r.folder && drag.making === (r.kind === 'fresh') && (drag.making || drag.held.home !== r.id);
    el.className = [r.kind, doc?.path === r.id && 'open', aimed && 'aimed', drag?.up && drag.held.id === r.id && 'held'].filter(Boolean).join(' ');
    el.style.marginLeft = `calc(${r.depth} * var(--p))`;
    if (box.children[i] !== el) box.insertBefore(el, box.children[i] ?? null);
  });
  $('no-notes').hidden = !seq || list.length > 0;
}

$('rows').addEventListener('click', (e) => {
  const el = e.target.closest('.folder');
  if (el) fold(el.dataset.id);
});
$('rows').addEventListener('keydown', (e) => {
  const el = e.target.closest('.folder');
  if (!el || (e.key !== 'Enter' && e.key !== ' ')) return;
  e.preventDefault();
  fold(el.dataset.id);
});

// ---- Carrying a note or folder to another folder ----
//
// A mouse picks a row up by dragging it, a finger by holding it. What counts is
// where the card is, not the pointer. A folder it rests on opens up, and closes
// again once the card is taken elsewhere.

const ROW = 32;
let drag = null, press = null;
const middle = (i) => (i + 0.5) * ROW;
const localY = (y) => y - $('rows').getBoundingClientRect().top;

function pickUp() {
  const list = rows(false), i = list.findIndex((r) => r.id === press.id);
  if (i < 0) return;
  const held = list[i], y = localY(press.y);
  drag = { up: true, held, y: middle(i), grab: localY(press.startY) - middle(i), start: y, target: held.home, making: false, opened: [], shut: held.kind === 'folder' && unfolded.has(held.id) };
  getSelection().removeAllRanges();
  document.body.classList.add('carrying');
  // A folder travels closed, so it cannot be put inside itself.
  if (drag.shut) unfolded.delete(held.id);
  const card = $('carried');
  card.hidden = false;
  card.className = held.kind;
  card.innerHTML = `${rowHTML(held)}<em></em>`;
  card.style.paddingLeft = `calc(12px + ${held.depth} * var(--p))`;
  book();
  place();
  navigator.vibrate?.(10);
  requestAnimationFrame(drift);
}

function place() {
  const { held, target, making, y } = drag, card = $('carried');
  card.style.top = y - ROW / 2 + 'px';
  // The card covers the row it is over, so it says itself where it would land.
  card.lastElementChild.textContent = making ? `\u2192 ${t('new folder')}` : target !== held.home ? `\u2192 ${target.split('/').at(-2) ?? ''}` : '';
}

function carry() {
  if (!drag?.up) return;
  const y = localY(press.y);
  drag.y = y - drag.grab;
  // The rows make room for the new folders on lifting, so a finger that rests has not chosen what came under it.
  if (drag.start != null && press.touch && Math.abs(y - drag.start) < 10) return place();
  drag.start = null;
  aim();
}

function aim() {
  const d = drag;
  if (!d?.up || d.start != null) return;
  const under = rows(true)[Math.floor(d.y / ROW)], itself = under?.id === d.held.id;
  let target = itself ? d.held.home : under?.folder ?? 'book/';
  if (!target && d.held.home) target = 'book/';
  const making = under?.kind === 'fresh';
  if (target !== d.target || making !== d.making) {
    Object.assign(d, { target, making });
    book();
  }
  place();
  const closed = !itself && under?.kind === 'folder' && !unfolded.has(under.id) ? under.id : null;
  if (closed !== d.resting) {
    clearTimeout(d.rest);
    d.resting = closed;
    if (closed) d.rest = setTimeout(() => {
      d.resting = null;
      d.opened.push(closed);
      fold(closed, true);
    }, 600);
  }
  if (!d.opened.some((f) => !d.target.startsWith(f))) {
    clearTimeout(d.leave);
    d.leave = null;
  } else d.leave ??= setTimeout(() => {
    d.leave = null;
    tidy(d);
    aim();
  }, 400);
}

function tidy(d) {
  for (const f of d.opened) if (!d.target.startsWith(f)) fold(f, false);
  d.opened = d.opened.filter((f) => d.target.startsWith(f));
}

// drift scrolls the book while the card is held at its top or bottom.
function drift() {
  if (!drag?.up) return;
  const box = $('side').getBoundingClientRect(), was = $('side').scrollTop;
  const top = box.top + 80 - press.y, bottom = press.y - box.bottom + 40;
  if (top > 0 || bottom > 0) $('side').scrollTop += top > 0 ? -Math.min(12, top / 4) : Math.min(12, bottom / 4);
  if ($('side').scrollTop !== was) carry();
  requestAnimationFrame(drift);
}

function drop(keeping) {
  clearTimeout(press?.hold);
  press = null;
  const d = drag;
  if (!d?.up) return;
  clearTimeout(d.rest);
  clearTimeout(d.leave);
  const { held, making } = d, dir = d.target;
  drag = null;
  document.body.classList.remove('carrying');
  $('carried').hidden = true;
  if (!keeping || making) d.target = held.home;
  let id = held.id;
  if (keeping && !making && dir !== held.home) id = move(held.id, dir) ?? id;
  tidy(d);
  if (d.shut) unfolded.add(id);
  book();
  if (keeping && making) ask(held.id, dir);
  // The click that ends a drag is not one on the row.
  carried = true;
  setTimeout(() => (carried = false), 60);
}
let carried = false;
$('side').addEventListener('click', (e) => {
  if (!carried) return;
  e.preventDefault();
  e.stopPropagation();
}, true);

$('rows').addEventListener('pointerdown', (e) => {
  const el = e.target.closest('a');
  if (!el || e.button || !e.isPrimary || drag) return;
  press = { id: el.dataset.id, pointer: e.pointerId, startX: e.clientX, startY: e.clientY, y: e.clientY, touch: e.pointerType !== 'mouse' };
  if (press.touch) press.hold = setTimeout(pickUp, 300);
});
addEventListener('pointermove', (e) => {
  if (!press || e.pointerId !== press.pointer) return;
  press.y = e.clientY;
  if (drag) return carry();
  const far = Math.hypot(e.clientX - press.startX, e.clientY - press.startY);
  if (!press.touch && far > 5) {
    pickUp();
    carry();
  } else if (press.touch && far > 10) drop(false);
});
addEventListener('pointerup', (e) => e.pointerId === press?.pointer && drop(true));
addEventListener('pointercancel', (e) => e.pointerId === press?.pointer && drop(false));
$('rows').addEventListener('touchmove', (e) => drag && e.preventDefault(), { passive: false });
$('rows').addEventListener('contextmenu', (e) => press?.touch && e.preventDefault());

// folderNamed is the folder a typed name stands for: one that is there under that name, or a new one.
function folderNamed(raw, dir) {
  const name = raw.includes('/') ? '' : clean(raw);
  if (!name) return null;
  const wanted = `${dir}${name}/`, there = [...files.keys()].find((p) => p.toLowerCase().startsWith(wanted.toLowerCase()));
  return there ? there.slice(0, wanted.length) : wanted;
}

let naming = null;
function ask(path, dir) {
  naming = { path, dir };
  $('naming').querySelector('input').value = '';
  $('naming').querySelector('[value=create]').disabled = true;
  $('naming').showModal();
}
const named = () => {
  const folder = folderNamed($('folder-name').value, naming.dir);
  return folder && !(naming.path.endsWith('/') && folder.toLowerCase().startsWith(naming.path.toLowerCase())) ? folder : null;
};
$('folder-name').addEventListener('input', () => ($('naming').querySelector('[value=create]').disabled = !named()));
$('naming').querySelector('[value=cancel]').onclick = () => $('naming').close();
$('naming').querySelector('form').addEventListener('submit', (e) => {
  const folder = e.submitter?.value === 'create' && named();
  if (!folder || !move(naming.path, folder)) return;
  folder.split('/').slice(0, -1).reduce((at, part) => (unfolded.add(at + part + '/'), at + part + '/'), '');
  fold(folder, true);
});

// move puts a note, or a folder with all that is in it, in another folder. The page shows it there at once;
// each file is written in its new place before the old one goes.
const moving = new Map();
function move(from, dir) {
  const whole = from.endsWith('/'), inside = [...files.keys()].filter((p) => (whole ? p.startsWith(from) : p === from));
  const name = from.replace(/\/$/, '').split('/').at(-1), end = whole ? '/' : '';
  if (!inside.length || dir + name + end === from || (whole && dir.startsWith(from)) || inside.some((p) => moving.has(p))) return null;
  if (binned && whole && binned.path.startsWith(from)) empty();
  const taken = new Set([...files.keys(), ...(binned ? [binned.path] : [])].map((p) => p.toLowerCase()));
  if (whole) for (const p of [...taken]) taken.add(p.split('/').slice(0, dir.split('/').length).join('/'));
  const to = free(name, dir, taken, whole) + end;
  for (const old of inside) {
    const next = to + old.slice(from.length), d = doc?.path === old ? doc : null, entry = files.get(old);
    const done = carryOver(old, next, d, entry).finally(() => moving.delete(next));
    moving.set(next, done);
    files.set(next, { ...entry, path: next });
    files.delete(old);
    if (titles[old]) titles[next] = titles[old];
    if (cards.has(old)) cards.set(next, cards.get(old));
    cards.delete(old);
    recent = recent.map((p) => (p === old ? next : p));
  }
  try { localStorage.setItem('daybook:recent', JSON.stringify(recent)); } catch {}
  return to;
}

async function carryOver(old, next, d, entry) {
  let sent = '';
  try {
    if (d) {
      while (d.sending) await sleep(50);
      await push(d);
      if (d.dirty || d.sending) throw new Error('not saved yet');
      d.sending = true;
    }
    const res = await must(call('GET', 'file/' + enc(old))), hash = res.headers.get('X-Daybook-Hash'), body = await res.blob();
    if (d && d.base !== hash) show(d, await body.text());
    sent = (await (await must(call('PUT', `file/${enc(next)}?base=`, body))).json()).hash;
    if (d) {
      d.path = next;
      d.base = sent;
      if (d === doc) history.replaceState(null, '', '#' + enc(next));
    }
    files.set(next, { ...entry, path: next, hash: sent });
    const gone = await (await must(call('DELETE', `file/${enc(old)}?base=${hash}`))).json();
    // Changed elsewhere in the meantime: that version stays where it was.
    if (gone.merged) files.set(old, { ...entry, hash: gone.hash });
    try { localStorage.removeItem('daybook:' + old); } catch {}
  } catch (err) {
    // Whatever is still in its old place shows there again.
    if (!sent) files.delete(next);
    files.set(old, entry);
    say(t('could not move %1$@: %2$@', nameIn(old), t(err.message)));
  }
  if (d) {
    d.sending = false;
    if (d.dirty) later(d, 0);
    if (d === doc) header();
    status();
  }
  side();
}

async function must(request) {
  const res = await request;
  if (!res.ok) throw new Error((await res.json().catch(() => ({}))).error ?? 'server error');
  return res;
}

function say(text) {
  if (binned) return;
  $('toast-text').textContent = text;
  $('toast-undo').hidden = true;
  $('toast').hidden = false;
  setTimeout(() => binned || ($('toast').hidden = true), 4000);
}

function banner(html) {
  $('banner').hidden = !html;
  $('banner').innerHTML = html;
}

// ---- Devices ----

async function devices() {
  $('drawer').hidden = false;
  const res = await call('GET', 'devices');
  if (!res.ok) return void ($('drawer-body').innerHTML = `<p>${esc(t('only a full device can manage devices.'))}</p>`);
  const list = await res.json();
  $('drawer-body').innerHTML = `<ul>${list.map((d) => `<li><a>${esc(d.name)}<small>${esc(d.revoked ? t('unpaired, no longer syncs') : t('paired %@', d.created.slice(0, 10)))}</small></a><button class="ghost" data-revoke="${esc(d.name)}"${d.revoked ? ' data-gone' : ''}><span>${esc(t(d.revoked ? 'remove' : 'unpair'))}</span></button></li>`).join('') || `<li class="empty">${esc(t('no devices paired.'))}</li>`}</ul><p><button id="new-code"><span>${esc(t('pair a device'))}</span></button></p>`;
}

$('drawer-close').onclick = () => ($('drawer').hidden = true);

$('drawer-body').addEventListener('click', async (e) => {
  const revoke = e.target.closest('button[data-revoke]');
  if (revoke && ('gone' in revoke.dataset || confirm(t('unpair %@?', revoke.dataset.revoke)))) {
    await call('DELETE', 'devices/' + encodeURIComponent(revoke.dataset.revoke));
    devices();
  }
  const more = e.target.closest('#new-code');
  if (more) {
    const r = await (await call('POST', 'devices')).json();
    more.insertAdjacentHTML('afterend', `<p class="code-big">${esc(r.code)}</p><p>${esc(t('valid for %lld minutes, for one device. on that device:', r.minutes))}</p><p><code>daybook pair ${esc(location.origin)} ${esc(r.code)} NAME</code></p>`);
  }
});
$('go-devices').onclick = devices;

$('pair-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const res = await fetch('api/v1/pair', { method: 'POST', body: JSON.stringify({ code: $('pair-code').value, name: $('pair-name').value, kind: 'web' }) });
  if (res.ok) return location.reload();
  $('pair-error').textContent = (await res.json()).error;
});
$('pair').addEventListener('cancel', (e) => e.preventDefault());

// ---- Navigation ----

let opening = Promise.resolve();
function route() {
  let path = '';
  try { path = decodeURIComponent(location.hash.slice(1)); } catch {}
  path ||= dayPath(ymd(new Date()));
  if (path === 'new') {
    pane = 'book';
    if (narrow.matches) showSide(false);
    return fresh('book/');
  }
  const m = dayOf(path);
  if (m) {
    glide(new Date(date(m[1]).getFullYear(), date(m[1]).getMonth(), 1));
  }
  pane = m ? 'calendar' : 'book';
  if (narrow.matches) showSide(false);
  if (doc?.path !== path) opening = open(path);
  recent = [path, ...recent.filter((p) => p !== path)];
  try { localStorage.setItem('daybook:recent', JSON.stringify(recent)); } catch {}
}
addEventListener('hashchange', route);

const go = (path) => (location.hash = '#' + enc(path));

$('go-today').onclick = () => {
  $('palette').close();
  go(dayPath(ymd(new Date())));
  glide(new Date());
  if (narrow.matches) showSide(false);
};
const step = (days, now) => {
  const m = doc && dayOf(where()), path = dayPath(ymd(shift(days, m ? date(m[1]) : new Date())));
  if (!now) return go(path);
  history.pushState(null, '', '#' + enc(path));
  route();
};

// closeNote leaves a note of the book for the book, with today behind it.
function closeNote() {
  const home = dayPath(ymd(new Date()));
  history.pushState(null, '', '#' + enc(home));
  opening = open(home, true);
  $('scroll').scrollTop = 0;
  pane = 'book';
  side();
  if (narrow.matches) showSide(true);
}

// ---- Swiping on a phone ----
//
// A note of the book slides off to the right, and the book lies under it. A day makes way for the one before or after.

let swipe = null;
const pull = (x, ms = 0) => {
  $('main').style.transition = ms ? `translate ${ms}ms cubic-bezier(.2, .8, .2, 1)` : 'none';
  $('main').style.translate = x ? `${x}px` : '';
  return ms ? sleep(ms) : null;
};

$('main').addEventListener('touchstart', (e) => {
  if (swipe?.busy) return;
  const t = e.touches[0], typing = document.body.classList.contains('typing'), day = doc && !!dayOf(where());
  swipe = null;
  if (!narrow.matches || !doc || e.touches.length > 1 || !getSelection().isCollapsed) return;
  if (typing && (day || t.clientX > 28)) return;
  swipe = { x: t.clientX, y: t.clientY, day, at: 0, last: t.clientX, when: e.timeStamp, speed: 0 };
}, { passive: true });

$('main').addEventListener('touchmove', (e) => {
  const s = swipe, t = e.touches[0];
  if (!s || s.busy) return;
  const x = t.clientX - s.x, y = t.clientY - s.y;
  if (!s.on) {
    if (Math.hypot(x, y) < 8) return;
    if (e.touches.length > 1 || Math.abs(x) < Math.abs(y) * 1.2 || (!s.day && x < 0)) return void (swipe = null);
    s.on = true;
    s.x = t.clientX;
    if (!s.day) document.body.classList.add('peek');
    return e.preventDefault();
  }
  e.preventDefault();
  if (e.timeStamp > s.when) s.speed = (t.clientX - s.last) / (e.timeStamp - s.when);
  s.last = t.clientX;
  s.when = e.timeStamp;
  s.at = s.day ? x : Math.max(0, x);
  pull(s.at);
}, { passive: false });

async function release(keeping) {
  const s = swipe, width = $('main').offsetWidth + 12;
  if (!s?.on || s.busy) return void (swipe = s?.busy ? s : null);
  s.busy = true;
  const way = Math.sign(s.at), flick = s.speed * way > 0.4, goes = keeping && way && s.speed * way > -0.2 && (flick || Math.abs(s.at) > width / 2);
  await pull(goes ? way * width : 0, 180);
  if (goes && s.day) {
    ed.blur();
    step(-way, true);
    await Promise.race([opening, sleep(400)]);
    pull(-way * width);
    $('main').offsetWidth;
    await pull(0, 180);
  } else if (goes) {
    ed.blur();
    closeNote();
  }
  pull(0);
  document.body.classList.remove('peek');
  swipe = null;
}
$('main').addEventListener('touchend', () => release(true));
$('main').addEventListener('touchcancel', () => release(false));

// The rail picks what the side pane shows. Pressing the one in view puts the
// pane away, which leaves the whole window to the note.
const showSide = (yes) => {
  document.body.classList.toggle('side', yes);
  if (!narrow.matches) try { localStorage.setItem('daybook:side', yes ? '1' : '0'); } catch {}
  marks();
};
for (const which of ['calendar', 'book']) {
  $('go-' + which).onclick = () => {
    const closing = pane === which && document.body.classList.contains('side') && !(narrow.matches && $('palette').open);
    $('palette').close();
    pane = which;
    side();
    showSide(!closing);
  };
}
$('side').addEventListener('click', (e) => {
  if (e.target.closest('a') && narrow.matches) showSide(false);
});

$('new').onclick = () => go('new');
$('add').onclick = () => {
  const m = dayOf(where());
  fresh(`daily/${m[1].slice(0, 4)}/${m[1]}/`);
};

// A deleted note is only put aside: the toast brings it back, and the server hears of the delete when the toast is gone.
let binned = null;

async function empty(keepalive) {
  const b = binned;
  if (!b) return;
  binned = null;
  clearTimeout(b.timer);
  $('toast').hidden = true;
  let r = null;
  try {
    const res = await call('DELETE', `file/${enc(b.path)}?base=${b.base}`, undefined, keepalive);
    if (res.ok) r = await res.json();
  } catch {}
  if (r && !r.merged) {
    try { localStorage.removeItem('daybook:' + b.path); } catch {}
    return;
  }
  if (b.entry) files.set(b.path, r?.hash ? { ...b.entry, hash: r.hash } : b.entry);
  side();
  stack();
}

function restore(reopen = binned?.mine) {
  const b = binned;
  if (!b) return;
  binned = null;
  clearTimeout(b.timer);
  $('toast').hidden = true;
  if (b.entry) files.set(b.path, b.entry);
  side();
  if (reopen) location.hash === '#' + enc(b.path) ? open(b.path) : go(b.path);
  else stack();
}
$('toast-undo').onclick = () => restore();

$('scroll').addEventListener('click', async (e) => {
  const button = e.target.closest('[data-delete]');
  if (!button) return;
  const d = doc, path = button.dataset.delete || d?.path;
  if (!path) return;
  const mine = path === d.path, m = dayOf(path);
  await empty();
  for (let i = 0; mine && i < 30 && (d.dirty || d.sending) && !d.failed; i++) {
    await push(d);
    if (d.sending) await sleep(100);
  }
  if (doc !== d || binned || (mine && (d.dirty || d.sending))) return;
  clearTimeout(d.timer);
  const base = mine ? d.base : files.get(path)?.hash;
  if (!base) return;
  binned = { path, base, mine, entry: files.get(path), timer: setTimeout(empty, 5000) };
  files.delete(path);
  cards.delete(path);
  $('toast-text').textContent = t('deleted %@', nameIn(path));
  $('toast-undo').hidden = false;
  $('toast').hidden = false;
  side();
  if (!mine) return stack();
  doc = null;
  if (!m) return closeNote();
  const home = dayPath(m[1]);
  location.hash === '#' + enc(home) ? open(home) : go(home);
});

// ---- Find, and getting around by keyboard ----
//
// One box finds everything: a day ("today", "fri", "24 dec", "2026-12-24"),
// a note by name, or any line in any note.

const mac = /Mac|iPhone|iPad/.test(navigator.platform);
const KEY = mac ? '\u2318' : 'ctrl ';
let hits = [], hit = 0, asked = null;
let recent = [];
try { recent = JSON.parse(localStorage.getItem('daybook:recent')) ?? []; } catch {}

const label = (path) => {
  const m = dayOf(path);
  return m ? fmt(m[1], { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric' }) + (m[2] === 'note.md' ? '' : ' \u00b7 ' + m[2].replace(/\.md$/, '')) : nameIn(path);
};

const shift = (days, from = new Date()) => new Date(from.getFullYear(), from.getMonth(), from.getDate() + days);

const near = [[t('today'), 0], [t('tomorrow'), 1], [t('yesterday'), -1]];
// The names of days and months in the language of the page, and in English.
const tags = [...new Set([locale, 'en-GB'])];
const names = (n, at, opt) => tags.map((l) => Array.from({ length: n }, (_, i) => new Date(2023, ...at(i)).toLocaleDateString(l, opt).toLowerCase().replace(/[\u2019\u02bc]/g, "'")));
const weekdays = ['long', 'short'].flatMap((weekday) => names(7, (i) => [0, 1 + i], { weekday }));
// Some languages write a month differently next to a day: 24 grudnia, but grudzień.
const months = tags.flatMap((l) => ['long', 'short'].flatMap((month) => [{ month }, { month, day: 'numeric' }].map((opt) =>
  Array.from({ length: 12 }, (_, i) => new Intl.DateTimeFormat(l, opt).formatToParts(new Date(2023, i, 15)).find((p) => p.type === 'month').value.toLowerCase()))));

// daysFor reads a query as a day, if it is one.
function daysFor(q) {
  const out = [], year = new Date().getFullYear();
  q = q.replace(/[\u2019\u02bc]/g, "'");
  for (const [name, d] of near) if (name.replaceAll('\u2019', "'").startsWith(q)) out.push([name, shift(d)]);
  // A weekday means the last one that was, today included.
  if (q.length > 1 || q > '\x7f') {
    const list = weekdays.find((l) => l.some((name) => name.startsWith(q))) ?? [];
    list.forEach((name, i) => name.startsWith(q) && out.push([name, shift(-((new Date().getDay() - i + 7) % 7))]));
  }
  let m;
  if ((m = /^(\d{4})-(\d\d?)-(\d\d?)$/.exec(q))) out.push([q, new Date(+m[1], m[2] - 1, +m[3])]);
  if ((m = /^(?:(\d{4})[\u5e74\ub144] ?)?(\d\d?)[\u6708\uc6d4] ?(\d\d?)[\u65e5\uc77c]?$/.exec(q))) out.push([q, new Date(m[1] ? +m[1] : year, m[2] - 1, +m[3])]);
  if ((m = /^(\d\d?)\.? (?:de )?(\p{L}{3,})\.?(?: (?:de )?(\d{4}))?$/u.exec(q))) {
    const list = months.find((l) => l.some((name) => name.startsWith(m[2])));
    if (list) out.push([q, new Date(m[3] ? +m[3] : year, list.findIndex((name) => name.startsWith(m[2])), +m[1])]);
  }
  return out.filter(([, d]) => !isNaN(d)).map(([name, d]) => ({ path: dayPath(ymd(d)), label: name, sub: label(dayPath(ymd(d))) }));
}

function results() {
  $('results').innerHTML = hits.map((h, i) => `<li class="${i === hit ? 'on' : ''}"><a href="#${esc(enc(h.path))}">${esc(h.label)}<small>${esc(h.sub)}</small></a>${h.past ? `<button class="ghost" data-forget="${esc(h.path)}" aria-label="${esc(t('remove from history'))}"><span>\u00d7</span></button>` : ''}</li>`).join('');
  $('results').children[hit]?.scrollIntoView({ block: 'nearest' });
}

$('query').addEventListener('input', async () => {
  const q = $('query').value.trim().toLowerCase(), words = q.split(/\s+/).filter(Boolean);
  asked?.abort();
  hit = 0;
  if (!q) {
    // Nothing typed: the days around now, then where you were last.
    hits = near.flatMap(([name]) => daysFor(name)).concat(recent.filter((p) => files.has(p)).map((p) => ({ path: p, label: label(p), sub: p, past: true })));
    return results();
  }
  const names = [...files.keys()].filter((p) => !/\/note\.md$/.test(p) || !dayOf(p)).filter((p) => words.every((w) => `${p} ${titles[p] ?? ''}`.toLowerCase().includes(w))).sort().reverse().slice(0, 8);
  const top = daysFor(q).concat(names.map((p) => ({ path: p, label: label(p), sub: p })));
  hits = top;
  results();
  if (q.length < 2) return;
  // Lines inside notes come from the server, as you type; a newer keystroke cancels the older question.
  asked = new AbortController();
  try {
    const res = await fetch('api/v1/search?q=' + encodeURIComponent(q), { signal: asked.signal });
    const found = await res.json();
    hits = top.concat(found.slice(0, 50).map((f) => ({ path: f.path, label: bare(f.text.replace(/^\s*([-*+] (\[[ xX]\] )?|#+ |> )/, '')), sub: label(f.path) })));
    results();
  } catch {}
});

$('query').addEventListener('keydown', (e) => {
  if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
    e.preventDefault();
    hit = Math.max(0, Math.min(hits.length - 1, hit + (e.key === 'ArrowDown' ? 1 : -1)));
    results();
  } else if (e.key === 'Enter' && hits[hit]) {
    go(hits[hit].path);
    $('palette').close();
  }
});
$('results').addEventListener('click', (e) => {
  const gone = e.target.closest('[data-forget]');
  if (!gone) return $('palette').close();
  e.preventDefault();
  recent = recent.filter((p) => p !== gone.dataset.forget);
  try { localStorage.setItem('daybook:recent', JSON.stringify(recent)); } catch {}
  $('query').dispatchEvent(new Event('input'));
});
$('palette').addEventListener('click', (e) => e.target === $('palette') && $('palette').close());

function find() {
  if ($('palette').open) return $('palette').close();
  $('query').value = '';
  narrow.matches ? $('palette').show() : $('palette').showModal();
  $('query').focus();
  $('query').dispatchEvent(new Event('input'));
  marks();
}
$('palette').addEventListener('close', marks);
$('go-search').onclick = find;
$('keys').textContent = t('%1$@K find \u00b7 %1$@\\ side pane \u00b7 %1$@< %1$@> day before, day after \u00b7 %1$@\u21b5 tick a box \u00b7 %1$@Z undo, without end', KEY);

// Shortcuts that work anywhere on the page.
addEventListener('keydown', (e) => {
  if (!(e.metaKey || e.ctrlKey) || e.altKey) return;
  const k = e.key;
  if (k === 'k') find();
  else if (k === '\\') $('go-' + pane).click();
  else if ((k === '<' || k === '>' || k === ',' || k === '.') && e.shiftKey) step(k === '<' || k === ',' ? -1 : 1);
  else return;
  e.preventDefault();
});

// ---- Start ----

// Leaving the page sends whatever is still unsent.
addEventListener('pagehide', () => {
  empty(true);
  if (doc) settle(doc);
  if (doc?.dirty) push(doc, true);
});
addEventListener('online', () => doc?.dirty && later(doc, 0));
// A page left open overnight moves to the new day when you come back to it.
let lastDay = ymd(new Date());
document.addEventListener('visibilitychange', () => {
  if (document.hidden) return doc?.dirty && !doc.fresh && push(doc, true);
  const now = ymd(new Date());
  if (now !== lastDay && doc?.path === dayPath(lastDay)) go(dayPath(now));
  lastDay = now;
});

let wantSide = '1';
try { wantSide = localStorage.getItem('daybook:side') ?? '1'; } catch {}
showSide(!narrow.matches && wantSide === '1');
route();
listen();
