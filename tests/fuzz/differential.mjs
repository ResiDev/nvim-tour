// Differential test for `resolve.js_to_vim`: the same regex, matched by a real
// JavaScript engine and by the Vim pattern we translate it into, against the
// same lines. Any difference in where the match lands is a mistranslation.
//
// `pattern` in a .tour file is a JS regex -- that is CodeTour's format, and the
// agents writing tours think in JS. Neovim has no JS regex engine, so the
// pattern is rewritten into Vim's very-magic syntax. That rewrite is the one
// place in the plugin where being subtly wrong is both easy and invisible: a
// pattern that still matches, but a line or a column off, puts confident prose
// next to the wrong code. Unit tests only cover the cases someone thought of;
// this covers the ones nobody did.
//
// Needs `node`. `make fuzz` skips cleanly when it is absent, so it is not a
// dependency of `make check`.
//
// Usage:
//   node tests/fuzz/differential.mjs [count]     # default 2000 patterns
//   FUZZ_SEED=99 node tests/fuzz/differential.mjs
//
// Exits non-zero if the two engines disagree anywhere, or if a translation
// produces a pattern Vim cannot compile.

import { mkdtempSync, writeFileSync, readFileSync, existsSync, rmSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..');

// ---------------------------------------------------------------------------
// Corpus
// ---------------------------------------------------------------------------

// Real-ish source lines: the point is to hit the characters that mean something
// different to the two engines -- braces, brackets, `<`, `=`, `%`, `&`, `~`,
// tabs, and the word boundaries between them.
const LINES = [
  'local M = {}',
  'function M.compute(decks)',
  '  const totals = decks.reduce(function(acc, d)',
  '    return acc + d.count',
  '  end, 0)',
  '  return totals',
  'end',
  'export function step(step, lines, lang) {',
  'export default class Foo extends Bar {',
  '  private readonly cache = new Map<string, number>();',
  '  if (x >= 10 && y <= 20) { return x / y; }',
  '  const re = /a[b-z]+\\d*/g;',
  "import { useState } from 'react';",
  '  #define MAX_SIZE 100%',
  '  foo(bar, baz)',
  '  obj[0] = obj[1] ~= nil',
  "  path = 'path/to/file.lua'",
  '  x = a{b}c',
  '  @decorator({ inject: true })',
  '  await Promise.all([p1, p2]);',
  '  return 100% of nothing',
  '  a & b | c ^ d',
  '  <div className="foo">',
  '  let x: Array<Record<string, unknown>> = [];',
  '  TODO: fix this later',
  '  self.assertEqual(a, b)',
  '  def __init__(self, *args, **kwargs):',
  '  fn main() -> Result<(), Box<dyn Error>> {',
  '  type Handler = (req: Request) => Response;',
  '  x=1; y=2',
  '  matched? yes!',
  '  a\\b escaped',
  '  end',
  '',
  '   ',
  '\ta-b_c.d/e',
  'AAA{2}BBB',
  'n{,3}m',
  ']a[',
  '~=',
  '%%',
  '&&',
  '@!x',
  '<>',
  '$var',
  '^caret',
  'prefix-suffix',
];

function makeRandom(seed) {
  let s = seed >>> 0;
  return () => {
    s = (s + 0x6d2b79f5) >>> 0;
    let t = s;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function makeGenerator(rnd) {
  const pick = (a) => a[Math.floor(rnd() * a.length) % a.length];
  const WORDISH = 'abcxyz01_ .:'.split('');
  const PUNCT = 'abcxyz01_ .,;:()[]{}<>=+-*/%&|^~!?@#$"\'\\ \t'.split('');
  const CLASSES = ['\\d', '\\w', '\\s', '\\D', '\\W', '\\S'];
  const ESCAPED = ['\\.', '\\(', '\\)', '\\[', '\\]', '\\{', '\\}', '\\|', '\\*', '\\+', '\\?', '\\^', '\\$', '\\/', '\\\\', '\\-', '\\n', '\\t'];
  // Constructs with no faithful Vim equivalent. They must be *refused*, never
  // translated into something that happens to match; generating them keeps that
  // promise under test rather than assumed.
  const UNTRANSLATABLE = ['\\x41', '\\u0041', '\\0', '\\cJ', '\\1', '\\k<n>', '\\p{L}'];
  // Shapes where JS and Vim read the same text differently.
  const DIVERGENT = ['[]', '[^]', '[]a]', '[^]a]', '{,3}', '{2}?', 'a{,}', '{}', '[a-]', '[-a]', '[\\w-]', '[\\s-z]', '[\\w-\\]]', '$', '^'];
  let nameSeq = 0;

  const literal = (chars) => pick(chars).replace(/[.\\^$*+?()[\]{}|/]/, (m) => '\\' + m);

  function collection() {
    const neg = rnd() < 0.3 ? '^' : '';
    let body = '';
    for (let i = 0, n = 1 + Math.floor(rnd() * 3); i < n; i++) {
      const r = rnd();
      if (r < 0.35) body += pick('abcxyz019_ .:'.split(''));
      else if (r < 0.55) body += pick(['a-z', 'A-Z', '0-9', 'a-f']);
      else if (r < 0.75) body += pick(['\\d', '\\w', '\\s']);
      else body += pick(['\\]', '\\\\', '\\-', '\\^', '-', '.', '$', '^', '+', '*', '(', ')', '{', '}', '|', '/', '=', '<', '>', '&', '~', '@', '%', '!']);
    }
    return '[' + neg + body + ']';
  }

  function quantifier() {
    const r = rnd();
    if (r < 0.25) return '*';
    if (r < 0.45) return '+';
    if (r < 0.6) return '?';
    if (r < 0.7) return '{2}';
    if (r < 0.8) return '{1,3}';
    if (r < 0.86) return '{2,}';
    if (r < 0.93) return pick(['*?', '+?', '??']);
    return pick(['{1,3}?', '{2}?']);
  }

  function atom(depth) {
    const r = rnd();
    if (r < 0.28) return literal(WORDISH);
    if (r < 0.40) return literal(PUNCT);
    if (r < 0.50) return pick(CLASSES);
    if (r < 0.60) return pick(ESCAPED);
    if (r < 0.67) return '.';
    if (r < 0.75) return collection();
    if (r < 0.82) return pick(['\\b', '\\B']);
    if (r < 0.87 && depth < 3) return '(' + expr(depth + 1) + ')';
    if (r < 0.90 && depth < 3) return '(?:' + expr(depth + 1) + ')';
    if (r < 0.93 && depth < 3) return pick(['(?=', '(?!', '(?<=', '(?<!']) + expr(depth + 1) + ')';
    if (r < 0.945 && depth < 3) return '(?<n' + nameSeq++ + '>' + expr(depth + 1) + ')';
    if (r < 0.965) return pick(UNTRANSLATABLE);
    if (r < 0.99) return pick(DIVERGENT);
    return literal(WORDISH);
  }

  // ECMAScript refuses an iteration of a quantified group that matched nothing,
  // and backtracks into a longer one instead; Vim has no such rule. So `(.*?)?`
  // matches one character in JS and none in Vim. Only quantifying atoms that
  // cannot match empty keeps that quirk out of the corpus -- it is a real
  // difference, but confined to patterns that already match at position 0 of
  // every line, which no tour anchor is. Recorded in doc/tour.txt.
  function canMatchEmpty(atomText) {
    try {
      return new RegExp('^(?:' + atomText + ')$').test('');
    } catch {
      return true;
    }
  }

  function expr(depth) {
    const parts = [];
    for (let i = 0, n = 1 + Math.floor(rnd() * 4); i < n; i++) {
      let a = atom(depth);
      if (rnd() < 0.35 && !canMatchEmpty(a)) a += quantifier();
      parts.push(a);
    }
    let s = parts.join('');
    if (rnd() < 0.12) s += '|' + expr(depth);
    return s;
  }

  return () => (rnd() < 0.12 ? '^' : '') + expr(0) + (rnd() < 0.12 ? '$' : '');
}

function generate(count, seed) {
  const next = makeGenerator(makeRandom(seed));
  const out = new Set();
  // A generated string is only a case if JS itself accepts it; the point of
  // comparison is patterns an author could really have written.
  for (let guard = 0; out.size < count && guard < count * 200; guard++) {
    const p = next();
    if (!p) continue;
    try {
      new RegExp(p);
    } catch {
      continue;
    }
    out.add(p);
  }
  return [...out];
}

// ---------------------------------------------------------------------------
// The two engines
// ---------------------------------------------------------------------------

/** First line a pattern matches, as JavaScript sees it. */
function matchInJs(patterns, lines) {
  const out = [];
  for (const p of patterns) {
    const re = new RegExp(p);
    let hit = null;
    for (let i = 0; i < lines.length; i++) {
      const m = re.exec(lines[i]);
      if (m) {
        hit = [i + 1, m.index, m.index + m[0].length];
        break;
      }
    }
    out.push([p, hit]);
  }
  return out;
}

// A generated pattern can be catastrophic to backtrack, and there is no way to
// interrupt a running regex in JS. So the reference side runs in child slices:
// a slice that hangs is retried one pattern at a time and only the offending
// pattern is dropped -- from both sides, since it says nothing about the
// translation either way.
function jsReference(dir, patterns, lines) {
  const CHUNK = 25;
  const results = new Map();
  const dropped = [];
  const slice = (start, count) => {
    const r = spawnSync(process.execPath, [fileURLToPath(import.meta.url), '--slice', dir, String(start), String(count)], {
      timeout: 5000 + count * 200,
      encoding: 'utf8',
      maxBuffer: 64 * 1024 * 1024,
    });
    if (r.status !== 0 || r.error) return null;
    return r.stdout.trim().split('\n').filter(Boolean).map((l) => JSON.parse(l));
  };
  for (let i = 0; i < patterns.length; i += CHUNK) {
    const count = Math.min(CHUNK, patterns.length - i);
    const rows = slice(i, count);
    if (rows) {
      for (const [p, hit] of rows) results.set(p, hit);
      continue;
    }
    for (let j = i; j < i + count; j++) {
      const one = slice(j, 1);
      if (one) results.set(one[0][0], one[0][1]);
      else dropped.push(patterns[j]);
    }
  }
  return { results, dropped };
}

// Vim's regex engine can hang too, and `vim.regex()` has no timeout to hand,
// so the Neovim side is sliced and bounded exactly like the JS side. A pattern
// that hangs is reported rather than skipped: it means a tour containing it would
// freeze Neovim on arrival at the step, which is worse than a mistranslation.
function vimSide(dir, nvim, total) {
  const CHUNK = 250;
  const rows = [];
  const hangs = [];
  const slice = (start, count) => {
    const out = join(dir, `vim-${start}-${count}.jsonl`);
    spawnSync(nvim, ['--headless', '--noplugin', '--cmd', `set rtp+=${REPO}`, '-l', join(HERE, 'translate.lua'), dir, String(start), String(count), out], {
      encoding: 'utf8',
      maxBuffer: 64 * 1024 * 1024,
      timeout: 20000 + count * 200,
    });
    // translate.lua flushes each row, so a killed slice still yields the rows
    // before the pattern that hung it.
    if (!existsSync(out)) return [];
    return readFileSync(out, 'utf8').trim().split('\n').filter(Boolean).map((l) => JSON.parse(l));
  };
  for (let i = 0; i < total; i += CHUNK) {
    const count = Math.min(CHUNK, total - i);
    const got = slice(i, count);
    rows.push(...got);
    if (got.length === count) continue;
    // Something in this slice did not come back. Re-run the remainder one at a
    // time to find which, and keep going past it.
    for (let j = i + got.length; j < i + count; j++) {
      const one = slice(j, 1);
      if (one.length) rows.push(...one);
      else hangs.push(j);
    }
  }
  return { rows, hangs };
}

// ---------------------------------------------------------------------------
// Entry points
// ---------------------------------------------------------------------------

// Child mode: match one slice of the corpus and print it as JSON lines.
if (process.argv[2] === '--slice') {
  const dir = process.argv[3];
  const { lines, patterns } = JSON.parse(readFileSync(join(dir, 'corpus.json'), 'utf8'));
  const start = Number(process.argv[4]);
  const count = Number(process.argv[5]);
  for (const row of matchInJs(patterns.slice(start, start + count), lines)) {
    // Written one at a time: if a later pattern hangs, the earlier results in
    // this slice are still readable.
    process.stdout.write(JSON.stringify(row) + '\n');
  }
  process.exit(0);
}

const count = Number(process.argv[2] || process.env.FUZZ_COUNT || 2000);
const seed = Number(process.env.FUZZ_SEED || 12345);
const nvim = process.env.NVIM || 'nvim';

// The corpus and both sides' results live in a scratch directory. It is kept on
// failure -- the corpus is what makes a mismatch reproducible -- and removed
// when everything agreed, so a habit of running this does not fill /tmp.
const dir = mkdtempSync(join(tmpdir(), 'tour-fuzz-'));
const patterns = generate(count, seed);
writeFileSync(join(dir, 'corpus.json'), JSON.stringify({ lines: LINES, patterns }));
console.log(`fuzz: ${patterns.length} patterns, seed ${seed}, ${LINES.length} lines`);

const { results: js, dropped } = jsReference(dir, patterns, LINES);
const { rows: vim, hangs } = vimSide(dir, nvim, patterns.length);

const show = (x) => JSON.stringify(x ?? null);
const mismatches = [];
const compileFailures = [];
const refusals = new Map();
let agreed = 0;

for (const [pattern, status, detail, vimPattern] of vim) {
  if (dropped.includes(pattern)) continue;
  if (status === 'refused') {
    refusals.set(detail, (refusals.get(detail) || 0) + 1);
    continue;
  }
  if (status === 'uncompilable') {
    compileFailures.push([pattern, detail]);
    continue;
  }
  const expected = js.get(pattern);
  if (show(expected) === show(detail)) agreed++;
  else mismatches.push([pattern, vimPattern, expected, detail]);
}

for (const index of hangs) {
  console.log(`HANGS VIM     /${patterns[index]}/\n              Neovim did not come back. A step with this pattern would freeze the editor.`);
}
for (const [pattern, reason] of compileFailures) {
  console.log(`UNCOMPILABLE  /${pattern}/\n              ${reason}`);
}
for (const [pattern, vimPattern, expected, got] of mismatches) {
  console.log(`MISMATCH      /${pattern}/\n  translated  /${vimPattern}/\n  javascript  ${show(expected)}\n  neovim      ${show(got)}`);
}

// Refusals are the design working, not failures: a construct with no faithful
// Vim equivalent is reported to the tour author instead of approximated. They
// are worth reading, though -- a common construct showing up here is a gap.
console.log('\nrefused (reported to the author rather than approximated):');
for (const [reason, n] of [...refusals].sort((a, b) => b[1] - a[1])) {
  console.log(`  ${String(n).padStart(5)}  ${reason}`);
}
if (dropped.length) {
  console.log(`\n${dropped.length} pattern(s) dropped: catastrophic backtracking in JavaScript itself.`);
}

console.log(`\nagreed ${agreed}  mismatched ${mismatches.length}  uncompilable ${compileFailures.length}  hung ${hangs.length}  refused ${[...refusals.values()].reduce((a, b) => a + b, 0)}`);
if (mismatches.length || compileFailures.length || hangs.length) {
  console.log(`\ncorpus and results kept in ${dir}`);
  console.log('fuzz: FAILED');
  process.exit(1);
}
rmSync(dir, { recursive: true, force: true });
console.log('fuzz: ok');
