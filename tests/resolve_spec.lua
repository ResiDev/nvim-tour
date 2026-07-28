local t = require 'tests.runner'
local resolve = require 'tour.resolve'
local eq, contains, truthy, falsy = t.expect.eq, t.expect.contains, t.expect.truthy, t.expect.falsy

local LINES = {
  'local M = {}', -- 1
  '', -- 2
  'function M.compute(decks)', -- 3
  '  const totals = decks.reduce(function(acc, d)', -- 4
  '    return acc + d.count', -- 5
  '  end, 0)', -- 6
  '  return totals', -- 7
  'end', -- 8
  '', -- 9
  '-- const totals = decks.reduce -- a decoy, later in the file', -- 10
}

t.describe('resolve: js_to_vim', function()
  local cases = {
    { 'const totals', 'const totals' },
    { 'decks\\.reduce', 'decks\\.reduce' },
    { 'foo\\(bar\\)', 'foo\\(bar\\)' },
    { 'a|b', 'a|b' },
    { '(a|b)+', '(a|b)+' },
    { '(?:ab)*', '%(ab)*' },
    { 'a{2,3}', 'a{2,3}' },
    { 'a+?', 'a{-1,}' },
    { 'a*?', 'a{-}' },
    -- `\b` and `\B` are asserted by behaviour, not by text: they expand to a
    -- lookaround pair that says nothing useful when spelled out here. See
    -- 'JavaScript flavour fidelity' below.
    { '[a-z_]+', '[a-z_]+' },
    { '[\\w]+', '[0-9A-Za-z_]+' },
    { 'x = {}', 'x \\= \\{\\}' },
    { 'a>b', 'a\\>b' },
    { 'path/to/file', 'path\\/to\\/file' },
    { '100%', '100\\%' },
    { 'a & b', 'a \\& b' },
    { 'obj\\[0\\]', 'obj\\[0\\]' },
  }
  for _, case in ipairs(cases) do
    t.it(string.format('translates /%s/', case[1]), function()
      local got, err = resolve._internal.js_to_vim(case[1])
      falsy(err)
      eq(got, case[2])
    end)
  end

  local unsupported = {
    { '(?=foo)', 'lookaround' },
    { '(?<name>x)', 'lookaround' },
    { '(a)\\1', 'backreference' },
    { 'a\\', 'trailing backslash' },
    { '[abc', 'unterminated' },
    { '[\\S]', 'negated class' },
    { '\\u0041', 'unsupported escape' },
  }
  for _, case in ipairs(unsupported) do
    t.it(string.format('refuses /%s/ rather than mistranslating it', case[1]), function()
      local got, err = resolve._internal.js_to_vim(case[1])
      falsy(got)
      contains(err, case[2])
    end)
  end

  t.it('produces patterns Vim actually accepts', function()
    for _, case in ipairs(cases) do
      local re, err = resolve._internal.compile(case[1])
      falsy(err, case[1])
      truthy(re, case[1])
    end
  end)
end)

-- Lines chosen so that every word boundary in the cases below falls in a
-- different kind of place: against punctuation, whitespace, a line edge, a
-- hyphen, and the start of the string.
local BLINES = {
  'local M = {}', -- 1
  'function M.compute(decks)', -- 2
  '  end, 0)', -- 3
  '  matched? yes!', -- 4
  'export function step(', -- 5
  '  a\tb', -- 6
  'prefix-suffix ~= end', -- 7
}

t.describe('resolve: JavaScript flavour fidelity', function()
  -- Every expectation here is what a real JS engine returns, taken from
  -- `make fuzz` (see tests/fuzz/differential.mjs). Each line is a case the
  -- translator got wrong before that harness existed, so they are regressions
  -- rather than examples -- the shape of the pattern is the point, not the text.
  local cases = {
    -- `\b` used to be guessed as either `\<` or `\>` by peeking at the
    -- neighbouring source characters. Every case where the neighbour is not a
    -- plain word character was silently wrong or refused outright.
    { [[\bexport\b]], 5, 0, 6 },
    { [[\b\.]], 2, 10, 11 },
    { [[\b\)]], 2, 24, 25 },
    { [[\s\b]], 1, 5, 6 },
    { [[\b\b]], 1, 0, 0 },
    { [[\bend\b]], 3, 2, 5 },
    { [[\bx?$]], 6, 5, 5 },
    { [==[[A-Z\s]\b]==], 1, 5, 6 },
    { [[\b-]], 7, 6, 7 },
    { [[\bsuffix]], 7, 7, 13 },
    -- `\B` was refused as having no equivalent; it is the same assertion with
    -- both negations flipped.
    { [[\Bnd]], 3, 3, 5 },
    { [[\B\B]], 1, 1, 1 },
    -- Expanding `\w` and friends inside `[...]` leaves a bare character next to
    -- any `-`, which Vim reads as a range: `[\s-z]` became "tab through z".
    -- JS cannot range to or from a shorthand class, so the `-` is a literal.
    { [==[[\s-z]]==], 1, 5, 6 },
    { [==[[\w-]+]==], 1, 0, 5 },
    { [==[[a-\w]]==], 1, 0, 1 },
    -- ...but a `-` between two real endpoints is still a range.
    { [==[[a-z]+]==], 1, 0, 5 },
    -- `[^]` is JS for "any character", not "not a literal ]".
    { '[^]', 1, 0, 1 },
  }
  for _, case in ipairs(cases) do
    local pat, line, col, end_col = case[1], case[2], case[3], case[4]
    t.it(string.format('matches /%s/ where JavaScript does', pat), function()
      local loc, err = resolve.find_pattern(pat, BLINES)
      falsy(err, pat)
      truthy(loc, pat)
      eq(loc.line, line, pat)
      eq(loc.col, col, pat)
      eq(loc.end_col, end_col, pat)
    end)
  end

  local no_match = {
    { [[M\B]], 'M is always at the end of a word here' },
    { [[x\Bb]], 'the boundary between x and b is a real one' },
    { [==[[\d]-[\d]]==], 'no digit-hyphen-digit anywhere' },
    { 'a{,3}', 'JS needs a lower bound, so this is the literal text `a{,3}`' },
    { '[^]a]', '"any character" then a literal `a]`' },
  }
  for _, case in ipairs(no_match) do
    t.it(string.format('finds no match for /%s/, as JavaScript does not (%s)', case[1], case[2]), function()
      local loc, err = resolve.find_pattern(case[1], BLINES)
      falsy(loc, case[1])
      contains(err, 'did not match')
    end)
  end

  t.it('refuses `[]`, which can never match anything', function()
    local got, err = resolve._internal.js_to_vim '[]x]'
    falsy(got)
    contains(err, 'empty character class')
  end)

  t.it('answers a pathological pattern instead of hanging on it', function()
    -- A quantified group whose body is also quantified is exponential to
    -- backtrack. Vim's NFA engine handles it; left on 'auto', Vim silently falls
    -- back to its backtracking engine for patterns it finds too complex, and
    -- this one then never returns -- a frozen editor on arrival at the step,
    -- which is why `compile` pins the engine with `\%#=2`.
    --
    -- If this regresses, it hangs rather than fails. That is the nature of the
    -- bug being guarded against.
    local re = assert(resolve._internal.compile [[(\b[^.]{2,})+\b\([-a]{2}?]])
    local started = vim.uv.hrtime()
    re:match_str '  private readonly cache = new Map<string, number>();'
    local ms = (vim.uv.hrtime() - started) / 1e6
    truthy(ms < 3000, string.format('took %.0f ms', ms))
  end)

  t.it('never emits a pattern Vim cannot compile', function()
    -- The `[\w-\]]` shape used to produce the invalid collection
    -- `[0-9A-Za-z_-\]]`. Reported as broken rather than mistranslated, which
    -- held the invariant, but it is a legal JS pattern.
    for _, pat in ipairs { [==[[\w-\]]]==], [==[[\s-]]==], [==[[\d-\w]]==], [[\b\b\b]], [[\B\b]] } do
      local re, err = resolve._internal.compile(pat)
      falsy(err, pat)
      truthy(re, pat)
    end
  end)
end)

t.describe('resolve: text anchoring', function()
  t.it('finds the quoted line and spans it', function()
    local loc, err = resolve.step({ file = 'a', text = '  return totals' }, LINES)
    falsy(err)
    eq(loc.line, 7)
    eq(loc.col, 0)
    eq(loc.end_col, #LINES[7])
    eq(loc.via, 'text')
    eq(loc.confidence, 1)
  end)

  t.it('carries a confidence below 1 when the line has been edited', function()
    local edited = vim.deepcopy(LINES)
    edited[7] = '  return grandTotals'
    local loc = resolve.step({ file = 'a', text = '  return totals' }, edited)
    eq(loc.line, 7)
    truthy(loc.confidence < 1)
    truthy(loc.confidence >= 0.6)
  end)

  t.it('uses `line` to break a tie without treating it as a fallback', function()
    -- Line 4 and the decoy on line 10 both quote the same text.
    local text = '  const totals = decks.reduce(function(acc, d)'
    local dupes = vim.deepcopy(LINES)
    dupes[10] = text
    eq(resolve.step({ file = 'a', text = text }, dupes).line, 4)
    eq(resolve.step({ file = 'a', text = text, line = 9 }, dupes).line, 10)
  end)

  t.it('does NOT fall back to `line` when the text is gone', function()
    local loc, err = resolve.step({ file = 'a', text = 'nothing remotely like this at all', line = 3 }, LINES)
    falsy(loc)
    contains(err, 'no line matching this text')
  end)

  t.it('wins over pattern, symbol and selection', function()
    local loc = resolve.step({
      file = 'a',
      text = '  return totals',
      pattern = 'local M',
      selection = { start = { line = 1, character = 1 }, end_ = { line = 1, character = 4 } },
    }, LINES)
    eq(loc.line, 7)
    eq(loc.via, 'text')
  end)

  t.it('reports an empty file rather than defaulting to the top', function()
    local loc, err = resolve.step({ file = 'a', text = 'anything' }, {})
    falsy(loc)
    contains(err, 'no line matching this text')
  end)
end)

t.describe('resolve: pattern anchoring', function()
  t.it('finds a matching pattern and reports the match span', function()
    local loc, err = resolve.step({ file = 'a', pattern = 'const totals = decks\\.reduce' }, LINES)
    falsy(err)
    eq(loc.line, 4)
    eq(loc.col, 2)
    eq(loc.end_line, 4)
    eq(loc.end_col, 29) -- 2 + #'const totals = decks.reduce'
    eq(loc.via, 'pattern')
  end)

  t.it('takes the first match when a pattern matches more than once', function()
    -- Documented rule: first match wins. Line 10 holds a decoy.
    local loc = resolve.step({ file = 'a', pattern = 'const totals' }, LINES)
    eq(loc.line, 4)
  end)

  t.it('survives lines being inserted above the anchor', function()
    local shifted = vim.list_extend({ 'x', 'y', 'z' }, vim.deepcopy(LINES))
    local before = resolve.step({ file = 'a', pattern = 'return totals' }, LINES)
    local after = resolve.step({ file = 'a', pattern = 'return totals' }, shifted)
    eq(before.line, 7)
    eq(after.line, 10)
  end)

  t.it('reports a pattern that matches nothing', function()
    local loc, err = resolve.step({ file = 'a', pattern = 'nothing like this', line = 3 }, LINES)
    falsy(loc)
    contains(err, 'did not match')
  end)

  t.it('does NOT fall back to `line` when the pattern fails', function()
    -- The whole point: a stale pattern must never land us on line 3 as if
    -- nothing were wrong.
    local loc = resolve.step({ file = 'a', pattern = 'gone', line = 3 }, LINES)
    falsy(loc)
  end)

  t.it('does NOT fall back to `selection` when the pattern fails', function()
    local loc = resolve.step({
      file = 'a',
      pattern = 'gone',
      selection = { start = { line = 2, character = 1 }, end_ = { line = 2, character = 4 } },
    }, LINES)
    falsy(loc)
  end)

  t.it('reports an untranslatable pattern as broken rather than guessing', function()
    local loc, err = resolve.step({ file = 'a', pattern = 'foo(?=bar)', line = 1 }, LINES)
    falsy(loc)
    contains(err, 'lookaround')
  end)

  t.it('matches case-sensitively regardless of ignorecase', function()
    local saved = vim.o.ignorecase
    vim.o.ignorecase = true
    local loc = resolve.step({ file = 'a', pattern = 'LOCAL M' }, LINES)
    vim.o.ignorecase = saved
    falsy(loc)
  end)

  t.it('reports a pattern against an empty file', function()
    local loc, err = resolve.step({ file = 'a', pattern = 'x' }, {})
    falsy(loc)
    contains(err, 'did not match')
  end)
end)

t.describe('resolve: line and selection anchoring', function()
  t.it('resolves a plain line number', function()
    local loc, err = resolve.step({ file = 'a', line = 3 }, LINES)
    falsy(err)
    eq(loc.line, 3)
    eq(loc.col, 0)
    eq(loc.end_col, #LINES[3])
    eq(loc.via, 'line')
  end)

  t.it('reports a line past the end of the file', function()
    local loc, err = resolve.step({ file = 'a', line = 999 }, LINES)
    falsy(loc)
    contains(err, 'past the end')
  end)

  t.it('accepts a line on the last line of the file', function()
    local loc, err = resolve.step({ file = 'a', line = #LINES }, LINES)
    falsy(err)
    eq(loc.line, #LINES)
  end)

  t.it('prefers selection.start over line', function()
    local loc = resolve.step({
      file = 'a',
      line = 8,
      selection = { start = { line = 4, character = 3 }, end_ = { line = 6, character = 9 } },
    }, LINES)
    eq(loc.line, 4)
    eq(loc.col, 2) -- 1-based character -> 0-based column
    eq(loc.end_line, 6)
    eq(loc.end_col, 8)
    eq(loc.via, 'selection')
  end)

  t.it('clamps a selection that runs past the end of the file', function()
    local loc, err = resolve.step({
      file = 'a',
      selection = { start = { line = 9, character = 1 }, end_ = { line = 400, character = 1 } },
    }, LINES)
    falsy(err)
    eq(loc.end_line, #LINES)
  end)

  t.it('reports a selection starting past the end of the file', function()
    local loc, err = resolve.step({
      file = 'a',
      selection = { start = { line = 99, character = 1 }, end_ = { line = 99, character = 2 } },
    }, LINES)
    falsy(loc)
    contains(err, 'selection starts')
  end)

  t.it('defaults to the top of the file with no anchor at all', function()
    local loc, err = resolve.step({ file = 'a' }, LINES)
    falsy(err)
    eq(loc.line, 1)
    eq(loc.via, 'default')
  end)
end)

t.describe('resolve: files on disk', function()
  local tmp = vim.fn.tempname()

  t.it('reads a real file and resolves against it', function()
    vim.fn.mkdir(tmp, 'p')
    vim.fn.writefile({ 'alpha', 'beta', 'gamma' }, tmp .. '/sample.txt')
    local loc, err = resolve.locate({ file = 'sample.txt', pattern = 'beta' }, tmp)
    falsy(err)
    eq(loc.line, 2)
  end)

  t.it('reports a file that does not exist', function()
    local loc, err = resolve.locate({ file = 'nope/missing.ts', line = 1 }, tmp)
    falsy(loc)
    contains(err, 'not found')
    contains(err, 'nope/missing.ts')
  end)

  t.it('reports a directory given where a file was expected', function()
    local loc, err = resolve.locate({ file = '.', line = 1 }, tmp)
    falsy(loc)
    contains(err, 'directory')
  end)

  t.it('handles CRLF files without leaving carriage returns in the content', function()
    local path = tmp .. '/crlf.txt'
    local fd = assert(vim.uv.fs_open(path, 'w', 420))
    vim.uv.fs_write(fd, 'one\r\ntwo\r\nthree\r\n', 0)
    vim.uv.fs_close(fd)
    local lines = resolve.read_lines(path)
    eq(lines[2], 'two')
  end)
end)
