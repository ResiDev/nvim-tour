local t = require 'tests.runner'
local resolve = require 'tour.resolve'
local parse = require 'tour.parse'
local inline = require 'tour.inline'
local check = require 'tour.check'
local eq, contains, truthy, falsy = t.expect.eq, t.expect.contains, t.expect.truthy, t.expect.falsy

local LUA = {
  'local M = {}', -- 1
  '', -- 2
  'local function helper(x)', -- 3
  '  return x + 1', -- 4
  'end', -- 5
  '', -- 6
  'function M.start(name)', -- 7
  '  return helper(name)', -- 8
  'end', -- 9
  '', -- 10
  'function M.stop()', -- 11
  'end', -- 12
  '', -- 13
  '-- a mention of M.start in a comment, and a call to helper()', -- 14
  'return M', -- 15
}

t.describe('symbol anchors', function()
  t.it('finds a dotted definition by its full name', function()
    local loc, err = resolve._internal.find_symbol('M.start', LUA, 'lua')
    falsy(err)
    eq(loc.line, 7)
    eq(loc.via, 'symbol')
  end)

  t.it('finds a dotted definition by its last component', function()
    eq(resolve._internal.find_symbol('start', LUA, 'lua').line, 7)
  end)

  t.it('finds a plain local function', function()
    eq(resolve._internal.find_symbol('helper', LUA, 'lua').line, 3)
  end)

  t.it('anchors to the definition, not to a mention of it', function()
    -- Line 14 names both symbols; a regex would be at risk of landing there.
    truthy(resolve._internal.find_symbol('M.stop', LUA, 'lua').line == 11)
  end)

  t.it('anchors to the definition, not to a call to it earlier in the file', function()
    local lines = {
      'local M = {}',
      'function M.load(path)',
      '  return M.parse(path)', -- a call, and before the definition
      'end',
      'function M.parse(path)',
      'end',
    }
    eq(resolve._internal.find_symbol('M.parse', lines, 'lua').line, 5)
  end)

  t.it('reports a symbol that is not defined', function()
    local loc, err = resolve._internal.find_symbol('nowhere', LUA, 'lua')
    falsy(loc)
    contains(err, 'no definition named')
  end)

  t.it('reports an unknown language rather than guessing', function()
    local loc, err = resolve._internal.find_symbol('M.start', LUA, nil)
    falsy(loc)
    contains(err, 'unknown language')
  end)

  t.it('reports a language with no parser', function()
    local loc, err = resolve._internal.find_symbol('M.start', LUA, 'definitely-not-a-language')
    falsy(loc)
    contains(err, 'no Treesitter parser')
  end)

  t.it('is used by `step`, after `pattern` and before `line`', function()
    local loc = resolve.step({ file = 'a.lua', symbol = 'M.stop', line = 1 }, LUA, 'lua')
    eq(loc.line, 11)
    -- ...and pattern still wins over symbol.
    eq(resolve.step({ file = 'a.lua', pattern = 'local M = ', symbol = 'M.stop' }, LUA, 'lua').line, 1)
  end)

  t.it('does NOT fall back to `line` when the symbol is missing', function()
    local loc, err = resolve.step({ file = 'a.lua', symbol = 'nowhere', line = 4 }, LUA, 'lua')
    falsy(loc)
    contains(err, 'no definition named')
  end)

  t.it('is accepted and validated by the parser', function()
    local tour = parse.tour '{"title":"T","steps":[{"file":"a.lua","symbol":"M.start","description":"d"}]}'
    eq(tour.steps[1].symbol, 'M.start')
    local bad, err = parse.tour '{"title":"T","steps":[{"file":"a.lua","symbol":"","description":"d"}]}'
    falsy(bad)
    contains(err, 'symbol')
  end)
end)

t.describe('references', function()
  t.it('collects links in reading order', function()
    local links = inline.links 'see [the parser](lua/tour/parse.lua) then [step 4](#4)'
    eq(#links, 2)
    eq(links[1], { label = 'the parser', target = 'lua/tour/parse.lua' })
    eq(links[2], { label = 'step 4', target = '#4' })
  end)

  t.it('finds no links in prose that has none', function()
    eq(inline.links 'nothing to see, array[0] included', {})
  end)

  t.it('handles a link spanning the whole line', function()
    eq(inline.links('[all of it](a.lua)')[1].target, 'a.lua')
  end)

  t.it('finds the link the cursor is inside', function()
    local line = 'see [the parser](lua/tour/parse.lua) then stop'
    -- `[` is at byte 5, so 0-indexed column 4; the span runs to just before ' then'.
    eq(inline.link_at(line, 4), 'lua/tour/parse.lua')
    eq(inline.link_at(line, 10), 'lua/tour/parse.lua')
    eq(inline.link_at(line, 34), 'lua/tour/parse.lua')
    falsy(inline.link_at(line, 0))
    falsy(inline.link_at(line, 40))
  end)

  t.it('picks the right link when a line has several', function()
    local line = '[a](one.lua) and [b](two.lua)'
    eq(inline.link_at(line, 1), 'one.lua')
    eq(inline.link_at(line, 20), 'two.lua')
    falsy(inline.link_at(line, 13))
  end)
end)

t.describe('check: reporting', function()
  local repo = vim.fn.tempname()

  local function write_tour(name, tbl)
    vim.fn.mkdir(repo .. '/.tours', 'p')
    vim.fn.writefile({ vim.json.encode(tbl) }, repo .. '/.tours/' .. name .. '.tour')
  end

  t.it('formats a clean report', function()
    local report = { ok = true, dir = '/x', tours = { { name = 'a', ok = true, steps = { { index = 1, ok = true } } } } }
    local lines = check.format(report)
    contains(lines[1], 'ok')
    contains(lines[1], '1 step,')
    contains(lines[1], '0 problems')
    contains(lines[#lines], '1 tour(s) ok')
  end)

  t.it('names the failing step and its reason', function()
    local report = {
      ok = false,
      problems = 1,
      dir = '/x',
      tours = {
        {
          name = 'a',
          ok = false,
          steps = {
            { index = 1, ok = true, file = 'x.lua' },
            { index = 2, ok = false, file = 'y.lua', error = 'pattern did not match' },
          },
        },
      },
    }
    local text = table.concat(check.format(report), '\n')
    contains(text, 'FAIL')
    contains(text, 'step 2')
    contains(text, 'y.lua')
    contains(text, 'pattern did not match')
    contains(text, '1 problem')
  end)

  t.it('reports a tour that did not parse at all', function()
    local text = table.concat(
      check.format { ok = false, problems = 1, dir = '/x', tours = { { name = 'a', ok = false, error = 'invalid JSON' } } },
      '\n'
    )
    contains(text, 'FAIL a: invalid JSON')
  end)

  t.it('says so when there are no tours', function()
    contains(check.format({ ok = true, dir = '/nowhere', tours = {} })[1], 'no .tour files')
  end)

  t.it('turns broken steps into quickfix entries pointing at the .tour file', function()
    local items = check.quickfix {
      tours = {
        { name = 'a', path = '/x/a.tour', steps = { { index = 1, ok = false, file = 'y.lua', error = 'boom' } } },
      },
    }
    eq(#items, 1)
    eq(items[1].filename, '/x/a.tour')
    eq(items[1].type, 'E')
    contains(items[1].text, 'boom')
  end)

  t.it('locates a step inside the .tour file by counting `file` keys', function()
    vim.fn.mkdir(repo, 'p')
    local path = repo .. '/pretty.tour'
    vim.fn.writefile({
      '{',
      '  "title": "T",',
      '  "steps": [',
      '    {',
      '      "file": "one.lua",',
      '      "description": "a"',
      '    },',
      '    {',
      '      "file": "two.lua",',
      '      "description": "b"',
      '    }',
      '  ]',
      '}',
    }, path)
    eq(check.step_line(path, 1), 5)
    eq(check.step_line(path, 2), 9)
  end)

  t.it('resolves anchors across a real repo and flags only the broken ones', function()
    vim.fn.mkdir(repo .. '/src', 'p')
    vim.fn.writefile({ 'local M = {}', 'function M.go() end', 'return M' }, repo .. '/src/a.lua')
    write_tour('mixed', {
      title = 'Mixed',
      steps = {
        { file = 'src/a.lua', symbol = 'M.go', description = 'ok by symbol' },
        { file = 'src/a.lua', pattern = 'local M = ', description = 'ok by pattern' },
        { file = 'src/a.lua', pattern = 'nope nope', description = 'broken' },
        { file = 'src/missing.lua', line = 1, description = 'missing file' },
      },
    })

    local cwd = vim.fn.getcwd()
    vim.cmd('cd ' .. vim.fn.fnameescape(repo))
    local report = check.run 'mixed'
    vim.cmd('cd ' .. vim.fn.fnameescape(cwd))

    falsy(report.ok)
    eq(report.problems, 2)
    local steps = report.tours[1].steps
    truthy(steps[1].ok)
    eq(steps[1].via, 'symbol')
    truthy(steps[2].ok)
    eq(steps[2].via, 'pattern')
    falsy(steps[3].ok)
    contains(steps[3].error, 'did not match')
    falsy(steps[4].ok)
    contains(steps[4].error, 'not found')
  end)
end)

t.describe('margin notes', function()
  t.it('resolves a note by its quoted line', function()
    local loc, err = resolve.note({ text = '  return x + 1', note = 'n' }, LUA)
    falsy(err)
    eq(loc.line, 4)
  end)

  t.it('breaks ties with the note line hint', function()
    local lines = { 'local a = 1', 'local a = 1' }
    eq(resolve.note({ text = 'local a = 1', line = 2, note = 'n' }, lines).line, 2)
  end)

  t.it('reports a note whose line is gone rather than guessing', function()
    local loc, err = resolve.note({ text = 'this line was deleted entirely', note = 'n' }, LUA)
    falsy(loc)
    truthy(err)
  end)

  t.it('check counts a dead note as a problem', function()
    local root = vim.fn.tempname()
    vim.fn.mkdir(root, 'p')
    vim.fn.writefile({ 'local x = 1', 'return x' }, root .. '/a.lua')
    local problems = check.check_notes({
      file = 'a.lua',
      description = 'd',
      notes = {
        { text = 'return x', note = 'fine' },
        { text = 'nothing like this anywhere at all', note = 'dead' },
      },
    }, root)
    eq(#problems, 1)
    contains(problems[1], 'dead')
  end)
end)

t.describe('dim scope', function()
  t.it('expands a paragraph to the nearest blank lines', function()
    local from, to = resolve.paragraph_range(LUA, 4)
    eq(from, 3)
    eq(to, 5)
  end)

  t.it('handles a paragraph touching the ends of the file', function()
    local from, to = resolve.paragraph_range({ 'a', 'b', 'c' }, 2)
    eq(from, 1)
    eq(to, 3)
  end)

  t.it('lights the enclosing function, not just the anchored line', function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, LUA)
    vim.bo[buf].filetype = 'lua'
    -- Anchored to the body of M.start; the scope is the whole function.
    local from, to = resolve.scope(buf, { line = 8, col = 2, end_line = 8, end_col = 10, via = 'line' })
    eq(from, 7)
    eq(to, 9)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  t.it('falls back to the paragraph without a parser', function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, LUA)
    -- No filetype: no parser to consult.
    local from, to = resolve.scope(buf, { line = 4, col = 0, end_line = 4, end_col = 5, via = 'line' })
    eq(from, 3)
    eq(to, 5)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  t.it('never crops the anchored range out of the scope', function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, LUA)
    local from, to = resolve.scope(buf, { line = 3, col = 0, end_line = 8, end_col = 5, via = 'selection' })
    truthy(from <= 3)
    truthy(to >= 8)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

t.describe('term links', function()
  local code_terms = inline.code_terms

  t.it('collects identifier-shaped code spans, in order, once each', function()
    eq(code_terms 'The `guard` calls `M.helper()` before `guard` returns.', { 'guard', 'M.helper' })
  end)

  t.it('ignores phrases, operators and fenced blocks', function()
    local terms = code_terms 'Not `a + b`, not `two words`, not `--`, and not:\n```lua\nlocal fenced = 1\n```\nbut `job_id` yes.'
    eq(terms, { 'job_id' })
  end)

  t.it('drops the trailing call parens prose likes to add', function()
    eq(code_terms 'see `helper()`', { 'helper' })
  end)

  t.it('finds whole-word occurrences only, within the given lines', function()
    local ranges = resolve.term_ranges(LUA, 7, 9, { 'helper' })
    -- Line 8 is `  return helper(name)`; line 3 defines helper but is outside.
    eq(#ranges, 1)
    eq(ranges[1].line, 8)
    eq(LUA[8]:sub(ranges[1].col + 1, ranges[1].end_col), 'helper')
  end)

  t.it('does not light a term inside a longer name', function()
    eq(#resolve.term_ranges({ 'local restart = start()' }, 1, 1, { 'start' }), 1)
  end)

  t.it('matches dotted names as written', function()
    local ranges = resolve.term_ranges(LUA, 7, 7, { 'M.start' })
    eq(#ranges, 1)
    eq(LUA[7]:sub(ranges[1].col + 1, ranges[1].end_col), 'M.start')
  end)
end)
