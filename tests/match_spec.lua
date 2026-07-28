local t = require 'tests.runner'
local match = require 'tour.match'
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
}

t.describe('match: the certain rungs', function()
  t.it('finds a line quoted verbatim, and reports no drift', function()
    local got, err = match.find('  return totals', LINES)
    falsy(err)
    eq(got.line, 7)
    eq(got.confidence, 1)
  end)

  t.it('finds a line that has only been reindented', function()
    local got, err = match.find('        return totals', LINES)
    falsy(err)
    eq(got.line, 7)
    eq(got.confidence, 1)
  end)

  t.it('treats a run of internal whitespace as one space', function()
    local got = match.find('const  totals   =  decks.reduce(function(acc, d)', LINES)
    eq(got.line, 4)
    eq(got.confidence, 1)
  end)

  t.it('reports a whitespace-only difference as exact, not as drift', function()
    -- The distinction the renderer depends on: 1 means show nothing.
    eq(match.find('return totals', LINES).confidence, 1)
  end)
end)

t.describe('match: the fuzzy rung', function()
  t.it('finds a line that gained an argument, below full confidence', function()
    local got, err = match.find('function M.compute(decks)', {
      'function M.compute(decks, opts)',
    })
    falsy(err)
    eq(got.line, 1)
    truthy(got.confidence < 1)
    truthy(got.confidence > 0.6)
  end)

  t.it('finds a line whose variable was renamed', function()
    local got = match.find('  const totals = decks.reduce(function(acc, d)', {
      '  const sums = decks.reduce(function(acc, d)',
    })
    truthy(got ~= nil)
    eq(got.line, 1)
    truthy(got.confidence > 0.8)
  end)

  t.it('refuses when the line is gone rather than taking the least-bad one', function()
    local got, err = match.find('  const totals = decks.reduce(function(acc, d)', {
      'local x = 1',
      'print(x)',
    })
    falsy(got)
    contains(err, 'no line matching this text')
  end)

  t.it('honours a caller-supplied floor', function()
    local lines = { 'function M.compute(decks, opts, extra, more)' }
    falsy(match.find('function M.compute(decks)', lines, { floor = 0.95 }))
    truthy(match.find('function M.compute(decks)', lines, { floor = 0.5 }))
  end)
end)

t.describe('match: choosing between candidates', function()
  local DUPES = {
    '  return totals', -- 1
    'x', -- 2
    '  return totals', -- 3
    'y', -- 4
    '  return totals', -- 5
  }

  t.it('takes the first occurrence when there is no hint', function()
    eq(match.find('  return totals', DUPES).line, 1)
  end)

  t.it('takes the occurrence nearest the hint', function()
    eq(match.find('  return totals', DUPES, { hint = 4 }).line, 3)
    eq(match.find('  return totals', DUPES, { hint = 5 }).line, 5)
  end)

  t.it('uses the hint for fuzzy candidates too', function()
    local drifted = { '  return total', 'x', '  return total' }
    eq(match.find('  return totals', drifted, { hint = 3 }).line, 3)
  end)

  t.it('does not let a wild hint override a better score', function()
    local lines = { 'completely unrelated line here', '  return totals' }
    eq(match.find('  return totals', lines, { hint = 1 }).line, 2)
  end)
end)

t.describe('match: refusals', function()
  t.it('rejects empty text', function()
    local got, err = match.find('', LINES)
    falsy(got)
    contains(err, 'non-empty')
  end)

  t.it('reports an empty file rather than erroring', function()
    local got, err = match.find('anything', {})
    falsy(got)
    contains(err, 'no line matching this text')
  end)

  t.it('survives a pathologically long line without hanging', function()
    local huge = string.rep('x', 200000)
    local started = vim.uv.hrtime()
    match.find('  return totals', { huge, '  return totals' })
    -- Bounded by MAX_LEN, so this is milliseconds rather than minutes.
    truthy((vim.uv.hrtime() - started) / 1e9 < 2)
  end)
end)
