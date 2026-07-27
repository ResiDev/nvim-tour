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
    { '^\\s*return\\b', '^\\s*return>' },
    { '\\bexport\\b', '<export>' },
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
      local got, err = resolve.js_to_vim(case[1])
      falsy(err)
      eq(got, case[2])
    end)
  end

  local unsupported = {
    { '(?=foo)', 'lookaround' },
    { '(?<name>x)', 'lookaround' },
    { '(a)\\1', 'backreference' },
    { '\\Bfoo', '\\B' },
    { 'a\\', 'trailing backslash' },
    { '[abc', 'unterminated' },
    { '[\\S]', 'negated class' },
    { '\\u0041', 'unsupported escape' },
  }
  for _, case in ipairs(unsupported) do
    t.it(string.format('refuses /%s/ rather than mistranslating it', case[1]), function()
      local got, err = resolve.js_to_vim(case[1])
      falsy(got)
      contains(err, case[2])
    end)
  end

  t.it('produces patterns Vim actually accepts', function()
    for _, case in ipairs(cases) do
      local re, err = resolve.compile(case[1])
      falsy(err, case[1])
      truthy(re, case[1])
    end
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
