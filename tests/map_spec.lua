local t = require 'tests.runner'
local parse = require 'tour.parse'
local map = require 'tour.map'
local eq, contains, truthy, falsy = t.expect.eq, t.expect.contains, t.expect.truthy, t.expect.falsy

local function tour(spec)
  local tr, err = parse.validate(spec)
  if not tr then
    error('expected a valid tour, got: ' .. err, 2)
  end
  return tr
end

local function step(file, extra)
  return vim.tbl_extend('force', { file = file, line = 1, description = 'about ' .. file }, extra or {})
end

local STAGED = {
  title = 'T',
  overview = {
    description = 'First the wire, then the store.',
    diagram = {
      kind = 'flow',
      direction = 'right',
      nodes = { { id = 'w', label = 'wire', stage = 1 }, { id = 's', label = 'store', stage = 2 } },
      edges = { { from = 'w', to = 's' } },
    },
  },
  steps = {
    step('src/wire.lua', { stage = 'The wire' }),
    step('src/codec.lua'),
    step('src/wire.lua'),
    step('src/store.lua', { stage = 'The store' }),
  },
}

t.describe('map: the overview field', function()
  t.it('accepts prose alone, or prose with a diagram of the stages', function()
    eq(tour({ title = 'T', overview = 'Just prose.', steps = { step 'a' } }).overview.description, 'Just prose.')
    local tr = tour(STAGED)
    local nodes = require('tour.diagram').nodes(tr.overview.diagram)
    eq(nodes[1].step, 1) -- a stage link becomes the step that opens it
    eq(nodes[2].step, 4)
  end)

  t.it('rejects a stage that does not exist, and a node linked twice', function()
    local spec = vim.deepcopy(STAGED)
    spec.overview.diagram.nodes[2].stage = 3
    local _, err = parse.validate(spec)
    contains(err, 'links stage 3 of 2')
    spec.overview.diagram.nodes[2] = { id = 's', label = 'store', stage = 2, step = 4 }
    _, err = parse.validate(spec)
    contains(err, 'pick one')
    _, err = parse.validate { title = 'T', overview = { diagram = {} }, steps = { step 'a' } }
    contains(err, 'overview.description')
  end)

  t.it('lets step diagrams link stages too', function()
    local tr = tour {
      title = 'T',
      steps = {
        step('a', {
          stage = 'One',
          diagram = { kind = 'flow', nodes = { { id = 'x', label = 'two', stage = 2 } }, edges = {} },
        }),
        step('b', { stage = 'Two' }),
      },
    }
    eq(require('tour.diagram').nodes(tr.steps[1].diagram)[1].step, 2)
  end)
end)

t.describe('map: stages', function()
  t.it('lists each stage with its parts, files and progress', function()
    local tr = tour(STAGED)
    local stages = map.stages(tr, { current = 4, visited = { [1] = true, [2] = true, [3] = true, [4] = true } })
    eq(#stages, 2)
    eq(stages[1].title, 'The wire')
    eq(stages[1].parts, 3)
    eq(stages[1].files, { 'wire.lua', 'codec.lua' })
    eq(stages[1].state, 'done')
    eq(stages[2].state, 'current')
    eq(map.stages(tr, { visited = { [1] = true } })[1].state, 'started')
  end)

  t.it('titles a legacy step-per-stage tour by its prose', function()
    local tr = tour { title = 'T', steps = { step('a', { description = '`M.load` reads **the** file.\nMore.' }) } }
    eq(map.stages(tr)[1].title, 'M.load reads the file.')
  end)
end)

t.describe('map: layout', function()
  t.it('tells what is coming: prose, the diagram, then the stages', function()
    local built = map.build(tour(STAGED), '/nowhere', { width = 60, current = 2 })
    local text = table.concat(map.text(built), '\n')
    contains(text, 'First the wire, then the store.')
    contains(text, '│ wire ├')
    truthy(text:find '▸  1  The wire%s+3 parts  wire.lua, codec.lua')
    truthy(text:find '   2  The store%s+1 part   store.lua')
    -- Every row is exactly the map's width, so the float never wraps.
    for _, row in ipairs(built.rows) do
      local w = 0
      for _, c in ipairs(row) do
        w = w + vim.fn.strdisplaywidth(c[1])
      end
      eq(w, 60)
    end
  end)

  t.it('points each stage row at its first step, and remembers the current one', function()
    local built = map.build(tour(STAGED), '/nowhere', { width = 60, current = 4 })
    local steps = {}
    for _, s in pairs(built.targets) do
      steps[#steps + 1] = s
    end
    table.sort(steps)
    eq(steps, { 1, 4 })
    eq(built.targets[built.current_row], 4)
  end)

  t.it('marks the current stage on the diagram', function()
    local tr = tour(STAGED)
    local built = map.build(tr, '/nowhere', { width = 60, current = 4 })
    local here
    for _, row in ipairs(built.rows) do
      for _, c in ipairs(row) do
        if vim.trim(c[1]) == 'store' then
          here = c[2]
        end
      end
    end
    eq(here, 'TourDiagramHere')
  end)

  t.it('gives up the files column before the title in a narrow map', function()
    local text = table.concat(map.text(map.build(tour(STAGED), '/nowhere', { width = 40 })), '\n')
    falsy(text:find 'codec.lua', 'files should be dropped at 40 columns')
    contains(text, 'The wire')
  end)

  t.it('falls back to the tour description without an overview', function()
    local tr = tour { title = 'T', description = 'The description.', steps = { step 'a', step 'b' } }
    contains(table.concat(map.text(map.build(tr, '/nowhere', { width = 50 })), '\n'), 'The description.')
  end)

  t.it('splits a review tour’s diff by stage, and says what it leaves out', function()
    local tr = tour(STAGED)
    tr.diff = { base = 'x' }
    local stats = {
      stages = { [1] = { added = 12, removed = 3 } },
      total = { added = 20, removed = 3, files = { a = true, b = true } },
      left = { added = 8, removed = 0, hunks = 2, files = { 'b.lua' }, seen = {} },
    }
    local text = table.concat(map.text(map.build(tr, '/nowhere', { width = 70, stats = stats })), '\n')
    contains(text, '2 files  ·  +20 −3')
    truthy(text:find 'The wire.-%+12 −3')
    truthy(text:find 'The store.-·')
    contains(text, 'Not in the tour: 2 hunks in b.lua  +8 −0')
  end)
end)
