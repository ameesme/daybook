// Finds the parts of a line of code that get a colour. The same rules as clients/apple/Core/Syntax.swift.

const double = { open: '"', close: '"' }, single = { open: "'", close: "'" }, raw = { ...single, literal: true };
const triple = { open: '"""', close: '"""', many: true }, tick = { open: '`', close: '`', many: true };
const slashes = ['/*', '*/'];
const words = (s) => new Set(s.split(' '));

const languages = {
  js: { words: words('abstract as async await break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let namespace new null of private protected public readonly return satisfies set static super switch this throw true try type typeof undefined var void while yield'), line: ['//'], block: slashes, quotes: [double, single, tick], extra: '$' },
  swift: { words: words('actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func guard if import in init inout internal is isolated lazy let mutating nil nonisolated open operator override private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias unowned var weak where while'), line: ['//'], block: slashes, quotes: [triple, double] },
  python: { words: words('and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return self True try while with yield'), line: ['#'], quotes: [triple, { open: "'''", close: "'''", many: true }, double, single] },
  go: { words: words('break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var'), line: ['//'], block: slashes, quotes: [double, single, { ...tick, literal: true }] },
  shell: { words: words('alias break case cd continue declare do done echo elif else esac eval exec exit export fi for function if in local read return set shift source then trap unset until while'), line: ['#'], quotes: [double, raw], extra: '-', spaced: true },
  c: { words: words('auto bool break case catch char class const constexpr continue default delete do double else enum explicit extern false float for foreach friend get goto if in inline int internal interface is let long namespace new noexcept null nullptr operator out override private protected public readonly record ref return sealed set short signed sizeof static string struct switch template this throw true try typedef typename union unsigned using var virtual void volatile while async await #include #define #undef #if #ifdef #ifndef #else #elif #endif #pragma #region #endregion'), line: ['//'], block: slashes, quotes: [double, single], extra: '#' },
  java: { words: words('abstract assert boolean break byte case catch char class const continue default do double else enum extends false final finally float for if implements import instanceof int interface long native new null package permits private protected public record return sealed short static super switch synchronized this throw throws transient true try var void volatile while yield'), line: ['//'], block: slashes, quotes: [triple, double, single] },
  kotlin: { words: words('abstract as break by catch class companion const constructor continue data do else enum false final finally for fun get if import in init inline interface internal is it lateinit null object open operator out override package private protected public reified return sealed set super suspend this throw true try typealias val var vararg when where while'), line: ['//'], block: slashes, quotes: [triple, double, single] },
  rust: { words: words('as async await break const continue crate dyn else enum extern false fn for if impl in let loop macro_rules match mod move mut pub ref return self Self static struct super trait true type union unsafe use where while'), line: ['//'], block: slashes, quotes: [{ ...double, many: true }] },
  php: { words: words('abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enum extends false final finally fn for foreach function global if implements include include_once instanceof insteadof interface isset match namespace new null or print private protected public readonly require require_once return static switch throw trait true try unset use var while yield'), line: ['//', '#'], block: slashes, quotes: [double, single], extra: '$' },
  ruby: { words: words('alias and begin break case class def defined do else elsif end ensure extend false for if in include module next nil not or private protected public raise redo require require_relative rescue retry return self super then true undef unless until when while yield attr_reader attr_writer attr_accessor'), line: ['#'], quotes: [double, single] },
  json: { words: words('true false null'), line: ['//'], block: slashes, quotes: [double], keys: true },
  yaml: { words: words('true false null yes no on off'), line: ['#'], quotes: [double, raw], extra: '-', keys: true, spaced: true },
  html: { block: ['<!--', '-->'], quotes: [double, single], extra: '-', tags: true },
  css: { block: slashes, quotes: [double, single], extra: '-@#', keys: true },
  sql: { words: words('add all alter and as asc begin between by case check column commit constraint create cross default delete desc distinct drop else end exists foreign from full group having if in index inner insert into is join key left like limit not null offset on or order outer primary references returning right rollback select set table then union unique update using values view when where with'), line: ['--'], block: slashes, quotes: [raw, { ...double, literal: true }], anyCase: true },
};

const names = {
  javascript: 'js', jsx: 'js', mjs: 'js', ts: 'js', tsx: 'js', typescript: 'js',
  py: 'python', python3: 'python', golang: 'go',
  sh: 'shell', bash: 'shell', zsh: 'shell',
  jsonc: 'json', yml: 'yaml', xml: 'html', svg: 'html', scss: 'css', postgres: 'sql', mysql: 'sql', sqlite: 'sql',
  cpp: 'c', cc: 'c', h: 'c', hpp: 'c', cs: 'c', csharp: 'c', objc: 'c', kt: 'kotlin', kts: 'kotlin', rs: 'rust', rb: 'ruby',
};

export function language(fence) {
  const name = /^\s*[`~]+ *([\p{L}\p{N}]*)/u.exec(fence)?.[1].toLowerCase() ?? '';
  return languages[Object.hasOwn(names, name) ? names[name] : Object.hasOwn(languages, name) ? name : ''] ?? null;
}

const LETTER = /[\p{L}\p{N}\p{M}_]/u, DIGIT = /[0-9]/, HEX = /^#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$/i;

// scan returns the coloured parts as [from, to, kind], and the comment or string the line leaves open.
export function scan(s, lang, open) {
  const out = [], end = s.length;
  let i = 0;
  const at = (mark) => s.startsWith(mark, i);
  const space = (c) => c === ' ' || c === '\t';
  const letter = (c) => c !== undefined && (LETTER.test(c) || !!lang.extra?.includes(c));
  const digit = (c) => c !== undefined && DIGIT.test(c);
  const add = (from, kind) => i > from && out.push([from, i, kind]);
  const finish = (o) => {
    while (i < end) {
      if (!o.literal && s[i] === '\\') {
        i = Math.min(end, i + 2);
        continue;
      }
      if (at(o.close)) {
        i += o.close.length;
        return true;
      }
      i++;
    }
    return false;
  };
  if (open) {
    const o = open;
    if (finish(o)) open = null;
    add(0, o.comment ? 'comment' : 'string');
  }
  while (i < end) {
    const from = i;
    let q;
    if (lang.line?.some(at) && (!lang.spaced || !i || space(s[i - 1]))) {
      i = end;
      add(from, 'comment');
    } else if (lang.block && at(lang.block[0])) {
      i += lang.block[0].length;
      const o = { close: lang.block[1], comment: true, literal: true };
      if (!finish(o)) open = o;
      add(from, 'comment');
    } else if ((q = lang.quotes.find((q) => at(q.open))) && (!lang.spaced || !letter(s[i - 1])) && (!lang.tags || s[i - 1] === '=')) {
      i += q.open.length;
      if (!finish(q) && q.many) open = q;
      add(from, lang.keys && /^[ \t]*:/.test(s.slice(i)) ? 'key' : 'string');
    } else if (letter(s[i])) {
      while (letter(s[i]) || (digit(s[from]) && s[i] === '.' && digit(s[i + 1]))) i++;
      const word = s.slice(from, i), before = s[from - 1];
      const tag = lang.tags && (before === '<' || (before === '/' && s[from - 2] === '<'));
      const named = lang.keys && s[i] === ':' && (i + 1 === end || space(s[i + 1]));
      if (tag || named) add(from, 'key');
      else if ((before !== '.' && before !== '$' && lang.words?.has(lang.anyCase ? word.toLowerCase() : word)) || word[0] === '@') add(from, 'keyword');
      else if (!lang.tags && (digit(s[from]) || (word[0] === '-' && digit(s[from + 1])) || HEX.test(word))) add(from, 'number');
    } else i += s[i] === '\\' ? Math.min(2, end - i) : 1;
  }
  return [out, open];
}
