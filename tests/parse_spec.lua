local t = require 'tests.runner'
local parse = require 'tour.parse'
local eq, contains, truthy, falsy = t.expect.eq, t.expect.contains, t.expect.truthy, t.expect.falsy

local function json(tbl)
  return vim.json.encode(tbl)
end

local VALID = {
  ['$schema'] = 'https://aka.ms/codetour-schema',
  title = 'Where collection stats get computed',
  description = 'Shown when the tour starts.',
  steps = {
    {
      file = 'convex/decks/resolve.ts',
      line = 125,
      title = 'The wire',
      description = '`stats` ships **raw accumulators**.',
    },
    {
      file = 'src/components/Card.tsx',
      pattern = 'const totals = decks\\.reduce',
      description = "Here's who.",
    },
  },
}

t.describe('parse: valid tours', function()
  t.it('round-trips a well-formed tour', function()
    local tour, err = parse.tour(json(VALID))
    falsy(err)
    eq(tour.title, 'Where collection stats get computed')
    eq(tour.description, 'Shown when the tour starts.')
    eq(#tour.steps, 2)
    eq(tour.steps[1].file, 'convex/decks/resolve.ts')
    eq(tour.steps[1].line, 125)
    eq(tour.steps[1].title, 'The wire')
    eq(tour.steps[2].pattern, 'const totals = decks\\.reduce')
    -- Fields the author did not set stay absent rather than being invented.
    falsy(tour.steps[2].line)
  end)

  t.it('keeps a `text` anchor verbatim, whitespace and all', function()
    local tour, err = parse.tour(json {
      title = 'T',
      steps = { { file = 'a.lua', text = '  const totals = decks.reduce(', description = 'd' } },
    })
    falsy(err)
    eq(tour.steps[1].text, '  const totals = decks.reduce(')
  end)

  t.it('rejects a `text` anchor spanning more than one line', function()
    local tour, err = parse.tour(json {
      title = 'T',
      steps = { { file = 'a.lua', text = 'first\nsecond', description = 'd' } },
    })
    falsy(tour)
    contains(err, 'single line')
  end)

  t.it('rejects an empty `text` anchor', function()
    local tour, err = parse.tour(json {
      title = 'T',
      steps = { { file = 'a.lua', text = '', description = 'd' } },
    })
    falsy(tour)
    contains(err, 'non-empty')
  end)

  t.it('carries margin notes through, anchored like text anchors', function()
    local tour, err = parse.tour(json {
      title = 'T',
      steps = {
        {
          file = 'a.lua',
          line = 3,
          description = 'd',
          notes = {
            { text = '  acc.new += d.newCount', line = 4, note = 'denormalised on the deck row' },
            { text = 'return acc', note = 'raw counts, no division yet' },
          },
        },
      },
    })
    falsy(err)
    eq(#tour.steps[1].notes, 2)
    eq(tour.steps[1].notes[1].text, '  acc.new += d.newCount')
    eq(tour.steps[1].notes[1].line, 4)
    eq(tour.steps[1].notes[2].note, 'raw counts, no division yet')
    falsy(tour.steps[1].notes[2].line)
  end)

  t.it('groups steps into stages by the `stage` field', function()
    local tour, err = parse.tour(json {
      title = 'T',
      steps = {
        { file = 'a.lua', line = 1, description = 'solo, before any stage' },
        { file = 'a.lua', line = 2, description = 'opens', stage = 'The wire shape' },
        { file = 'a.lua', line = 3, description = 'part two' },
        { file = 'b.lua', line = 1, description = 'part three, another file' },
        { file = 'c.lua', line = 1, description = 'opens the next', stage = 'The rollup' },
      },
    })
    falsy(err)
    truthy(tour.staged)
    eq(#tour.stages, 3)
    -- A step before any `stage` field is a stage of its own, untitled.
    eq(tour.stages[1], { title = nil, from = 1, to = 1 })
    eq(tour.stages[2], { title = 'The wire shape', from = 2, to = 4 })
    eq(tour.stages[3], { title = 'The rollup', from = 5, to = 5 })
    eq(tour.steps[3].stage_index, 2)
    eq(tour.steps[3].part, 2)
    eq(tour.steps[4].part, 3)
    eq(tour.steps[5].part, 1)
  end)

  t.it('degrades a stageless tour to one stage per step, unstaged', function()
    local tour, err = parse.tour(json(VALID))
    falsy(err)
    falsy(tour.staged)
    eq(#tour.stages, #tour.steps)
    for i, step in ipairs(tour.steps) do
      eq(step.stage_index, i)
      eq(step.part, 1)
    end
  end)

  t.it('rejects an empty `stage` title', function()
    local _, err = parse.tour(json {
      title = 'T',
      steps = { { file = 'a.lua', description = 'd', stage = '' } },
    })
    contains(err, '`stage`')
  end)

  t.it('rejects a note without its quoted line or its remark', function()
    local _, err = parse.tour(json {
      title = 'T',
      steps = { { file = 'a.lua', description = 'd', notes = { { note = 'orphaned' } } } },
    })
    contains(err, 'notes[1].text')
    local _, err2 = parse.tour(json {
      title = 'T',
      steps = { { file = 'a.lua', description = 'd', notes = { { text = 'x' } } } },
    })
    contains(err2, 'notes[1].note')
  end)

  t.it('rejects a multi-line remark, pointing at `description` instead', function()
    local _, err = parse.tour(json {
      title = 'T',
      steps = { { file = 'a.lua', description = 'd', notes = { { text = 'x', note = 'a\nb' } } } },
    })
    contains(err, 'description')
  end)

  t.it('drops an empty notes array rather than keeping it', function()
    local tour, err = parse.tour(json {
      title = 'T',
      steps = { { file = 'a.lua', description = 'd', notes = {} } },
    })
    falsy(err)
    falsy(tour.steps[1].notes)
  end)

  t.it('ignores unknown top-level and step fields', function()
    local raw = vim.deepcopy(VALID)
    raw.isPrimary = true
    raw.ref = 'main'
    raw.steps[1].view = 'explorer'
    local tour, err = parse.tour(json(raw))
    falsy(err)
    truthy(tour)
    eq(tour.steps[1].ignored, { 'view' })
  end)

  t.it('accepts a step with only file and description', function()
    local tour = parse.tour(json {
      title = 'Minimal',
      steps = { { file = 'a.lua', description = 'hi' } },
    })
    truthy(tour)
    falsy(tour.steps[1].line)
  end)

  t.it('normalises a selection to 1-based lines and 1-based characters', function()
    local tour, err = parse.tour(json {
      title = 'Sel',
      steps = {
        {
          file = 'a.lua',
          description = 'hi',
          selection = { start = { line = 3, character = 5 }, ['end'] = { line = 4, character = 2 } },
        },
      },
    })
    falsy(err)
    eq(tour.steps[1].selection, {
      start = { line = 3, character = 5 },
      end_ = { line = 4, character = 2 },
    })
  end)
end)

t.describe('parse: malformed input', function()
  t.it('rejects invalid JSON without a stack trace', function()
    local tour, err = parse.tour '{ "title": "oops", '
    falsy(tour)
    contains(err, 'invalid JSON')
  end)

  t.it('rejects an empty file', function()
    local tour, err = parse.tour '   \n '
    falsy(tour)
    contains(err, 'empty')
  end)

  t.it('rejects a JSON array at the top level', function()
    local tour, err = parse.tour '[]'
    falsy(tour)
    contains(err, 'object')
  end)

  t.it('reports a missing title', function()
    local tour, err = parse.tour(json { steps = { { file = 'a', description = 'b' } } })
    falsy(tour)
    contains(err, 'title')
  end)

  t.it('reports missing steps', function()
    local tour, err = parse.tour(json { title = 'T' })
    falsy(tour)
    contains(err, 'steps')
  end)

  t.it('reports an empty steps array', function()
    local tour, err = parse.tour '{"title":"T","steps":[]}'
    falsy(tour)
    contains(err, 'no steps')
  end)

  t.it('names the offending step index for a missing file', function()
    local tour, err = parse.tour(json {
      title = 'T',
      steps = {
        { file = 'a.lua', description = 'ok' },
        { description = 'no file here' },
      },
    })
    falsy(tour)
    contains(err, 'step 2')
    contains(err, 'file')
  end)

  t.it('names the offending step index for a missing description', function()
    local tour, err = parse.tour(json {
      title = 'T',
      steps = { { file = 'a.lua' } },
    })
    falsy(tour)
    contains(err, 'step 1')
    contains(err, 'description')
  end)

  t.it('rejects a non-integer line', function()
    local tour, err = parse.tour '{"title":"T","steps":[{"file":"a","description":"d","line":12.5}]}'
    falsy(tour)
    contains(err, 'step 1')
    contains(err, 'line')
  end)

  t.it('rejects a zero or negative line', function()
    local tour, err = parse.tour '{"title":"T","steps":[{"file":"a","description":"d","line":0}]}'
    falsy(tour)
    contains(err, 'line')
  end)

  t.it('rejects a malformed selection', function()
    local tour, err = parse.tour '{"title":"T","steps":[{"file":"a","description":"d","selection":{"start":{"line":1}}}]}'
    falsy(tour)
    contains(err, 'step 1')
    contains(err, 'selection.end')
  end)

  t.it('explains that directory-anchored steps are unsupported', function()
    local tour, err = parse.tour '{"title":"T","steps":[{"directory":"src","description":"d"}]}'
    falsy(tour)
    contains(err, 'directory')
  end)

  t.it('treats JSON null as absent', function()
    local tour, err = parse.tour '{"title":"T","steps":[{"file":"a","description":"d","line":null,"title":null}]}'
    falsy(err)
    falsy(tour.steps[1].line)
    falsy(tour.steps[1].title)
  end)
end)
