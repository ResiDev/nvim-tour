local t = require 'tests.runner'
local diagram = require 'tour.diagram'
local parse = require 'tour.parse'
local inline = require 'tour.inline'
local check = require 'tour.check'
local eq, contains, truthy, falsy = t.expect.eq, t.expect.contains, t.expect.truthy, t.expect.falsy

local function valid(spec)
  local d, err = diagram.validate(spec)
  if not d then
    error('expected a valid diagram, got: ' .. err, 2)
  end
  return d
end

local function invalid(spec, needle)
  local d, err = diagram.validate(spec)
  falsy(d, 'diagram should not validate')
  contains(err, needle)
end

local function n(id, label, extra)
  return vim.tbl_extend('force', { id = id, label = label or id }, extra or {})
end

--- What may sit on a box's border: the border itself, or a port. Sets, not
--- Lua patterns -- a pattern class matches bytes, and every one of these
--- glyphs shares the same UTF-8 lead byte.
local BORDER = {}
for _, ch in ipairs(vim.fn.split('┌┐└┘─│┬├▼▶', '\\zs')) do
  BORDER[ch] = true
end
local LINE = {}
for _, ch in ipairs(vim.fn.split('╭╮╰╯┼╎╌┤┴', '\\zs')) do
  LINE[ch] = true
end

t.describe('diagram: validation', function()
  t.it('accepts each kind', function()
    valid { kind = 'calls', root = { label = 'main', children = { { label = 'a' } } } }
    valid {
      kind = 'sequence',
      participants = { n 'a', n 'b' },
      messages = { { from = 'a', to = 'b', label = 'hi' } },
    }
    valid { kind = 'flow', nodes = { n 'a', n 'b' }, edges = { { from = 'a', to = 'b' } } }
  end)

  t.it('rejects an unknown kind, naming the ones it knows', function()
    invalid({ kind = 'pie' }, '"calls", "sequence" or "flow"')
    invalid({}, 'kind')
  end)

  t.it('names the path of a node without a label', function()
    invalid({ kind = 'flow', nodes = { n 'a', { id = 'b' } } }, 'nodes[2].label')
  end)

  t.it('rejects an edge to a node that does not exist, quoting the id', function()
    invalid({ kind = 'flow', nodes = { n 'a' }, edges = { { from = 'a', to = 'rendr' } } }, 'edges[1].to "rendr"')
  end)

  t.it('rejects duplicate ids', function()
    invalid({ kind = 'flow', nodes = { n 'a', n 'a' } }, 'used twice')
  end)

  t.it('rejects an anchor with no file to look in', function()
    invalid({ kind = 'flow', nodes = { n('a', 'a', { symbol = 'M.x' }) } }, 'no `file`')
  end)

  t.it('rejects a node linking both to code and to a step', function()
    invalid({ kind = 'flow', nodes = { n('a', 'a', { file = 'x.lua', step = 2 }) } }, 'pick one')
  end)

  t.it('rejects a bad direction', function()
    invalid({ kind = 'flow', direction = 'up', nodes = { n 'a' } }, '"down" or "right"')
  end)

  t.it('needs a root for calls and messages for a sequence', function()
    invalid({ kind = 'calls' }, 'root')
    invalid({ kind = 'sequence', participants = { n 'a' }, messages = {} }, 'messages')
  end)

  t.it('allows multi-line labels in a flow, but not elsewhere', function()
    valid { kind = 'flow', nodes = { n('a', 'two\nlines') } }
    invalid({ kind = 'calls', root = { label = 'two\nlines' } }, 'single line')
  end)

  t.it('surfaces through the tour parser with the step number', function()
    local tour, err = parse.validate {
      title = 'T',
      steps = {
        {
          file = 'a.lua',
          description = 'x',
          diagram = { kind = 'flow', nodes = { n 'a' }, edges = { { from = 'a', to = 'b' } } },
        },
      },
    }
    falsy(tour)
    contains(err, 'step 1: diagram: edges[1].to')
  end)

  t.it('keeps a valid diagram on the parsed step', function()
    local tour = parse.validate {
      title = 'T',
      steps = { { file = 'a.lua', description = 'x', diagram = { kind = 'calls', root = { label = 'main' } } } },
    }
    eq(tour.steps[1].diagram.kind, 'calls')
  end)

  t.it('lists every node in reading order', function()
    local d = valid {
      kind = 'calls',
      root = { label = 'r', children = { { label = 'a', children = { { label = 'a1' } } }, { label = 'b' } } },
    }
    eq(
      vim.tbl_map(function(x)
        return x.label
      end, diagram.nodes(d)),
      { 'r', 'a', 'a1', 'b' }
    )
  end)
end)

t.describe('diagram: calls', function()
  local d = valid {
    kind = 'calls',
    root = {
      label = ':Tour',
      file = 'plugin/tour.lua',
      children = {
        {
          label = 'start',
          file = 'lua/init.lua',
          children = { { label = 'parse', file = 'lua/parse.lua' }, { label = 'go', file = 'lua/init.lua' } },
        },
        { label = 'stop' },
      },
    },
  }

  t.it('draws the tree, naming a file where the tree crosses into it', function()
    eq(diagram.text(diagram.render(d, { max_width = 80 })), {
      ':Tour         tour.lua ',
      '├─ start      init.lua ',
      '│  ├─ parse   parse.lua',
      '│  └─ go               ',
      '└─ stop                ',
    })
  end)

  t.it('shortens labels before it drops the file column', function()
    local r = diagram.render(d, { max_width = 20 })
    truthy(r.width <= 20)
    contains(diagram.text(r)[1], 'tour.lua')
  end)

  t.it('records where each node landed', function()
    local r = diagram.render(d, { max_width = 80 })
    eq(diagram.hit(r, 2, 6).label, 'parse')
    falsy(diagram.hit(r, 2, 0)) -- the tree's own lines are not a node
  end)
end)

t.describe('diagram: sequence', function()
  local d = valid {
    kind = 'sequence',
    participants = { n('s', 'session'), n('r', 'render') },
    messages = {
      { from = 's', to = 'r', label = 'show' },
      { from = 'r', to = 's', label = 'ok', reply = true },
      { from = 'r', to = 'r', label = 'self' },
    },
  }

  t.it('draws lifelines, arrows both ways, dashed replies and a self-message', function()
    eq(diagram.text(diagram.render(d, { max_width = 80 })), {
      '┌─────────┐  ┌────────┐   ',
      '│ session │  │ render │   ',
      '└────┬────┘  └────┬───┘   ',
      '     │    show    │       ',
      '     ├───────────▶│       ',
      '     │     ok     │       ',
      '     │◀╌╌╌╌╌╌╌╌╌╌╌┤       ',
      '     │            ├─╮ self',
      '     │            │◀╯     ',
      '     │            │       ',
    })
  end)

  t.it('widens a gap to fit the label spanning it', function()
    local wide = valid {
      kind = 'sequence',
      participants = { n 'a', n 'b' },
      messages = { { from = 'a', to = 'b', label = 'a rather long message label' } },
    }
    contains(diagram.text(diagram.render(wide, { max_width = 80 }))[4], 'a rather long message label')
  end)

  t.it('shortens labels to fit, and says so', function()
    local long = valid {
      kind = 'sequence',
      participants = { n('s', 'session'), n('r', 'render') },
      messages = { { from = 's', to = 'r', label = 'a label that is much too long' } },
    }
    local r = diagram.render(long, { max_width = 30 })
    truthy(r.width <= 30)
    contains(r.degraded, 'shortened')
    contains(diagram.text(r)[4], '…')
  end)
end)

t.describe('diagram: flow', function()
  t.it('draws a chain straight down, labels beside the lines', function()
    local d = valid {
      kind = 'flow',
      nodes = { n 'parse', n 'render' },
      edges = { { from = 'parse', to = 'render', label = 'loc' } },
    }
    eq(diagram.text(diagram.render(d, { max_width = 80 })), {
      ' ┌───────┐',
      ' │ parse │',
      ' └───┬───┘',
      '     │    ',
      '     │ loc',
      '┌────▼───┐',
      '│ render │',
      '└────────┘',
    })
  end)

  t.it('draws left to right, arrowhead outside the box', function()
    local d = valid {
      kind = 'flow',
      direction = 'right',
      nodes = { n 'a', n 'b' },
      edges = { { from = 'a', to = 'b', label = 'go' } },
    }
    local text = diagram.text(diagram.render(d, { max_width = 80 }))
    contains(text[2], '│ a ├')
    contains(text[2], '▶│ b │')
    contains(table.concat(text, '\n'), 'go')
  end)

  t.it('redraws a left-to-right flow top-down when it will not fit across', function()
    local d = valid {
      kind = 'flow',
      direction = 'right',
      nodes = { n 'first node', n 'second node', n 'third node' },
      edges = { { from = 'first node', to = 'second node' }, { from = 'second node', to = 'third node' } },
    }
    local r = diagram.render(d, { max_width = 30 })
    truthy(r.width <= 30)
    contains(r.degraded, 'top-down')
  end)

  t.it('turns a self-loop into an annotation beside the box', function()
    local d = valid { kind = 'flow', nodes = { n 'a' }, edges = { { from = 'a', to = 'a', label = 'again' } } }
    contains(diagram.text(diagram.render(d, { max_width = 80 }))[2], '↻ again')
  end)

  t.it('falls back to a list of connections when nothing fits, keeping every node', function()
    local d = valid {
      kind = 'flow',
      direction = 'right',
      nodes = { n('a', 'a very long node label'), n('b', 'another long one'), n('c', 'and a third') },
      edges = { { from = 'a', to = 'b' }, { from = 'a', to = 'c' } },
    }
    local r = diagram.render(d, { max_width = 16 })
    contains(r.degraded, 'list')
    truthy(r.width <= 16, 'the list itself must fit: ' .. r.width)
    local seen = {}
    for _, h in ipairs(r.hits) do
      seen[h.node.id] = true
    end
    eq(seen, { a = true, b = true, c = true })
  end)

  -- Properties over many shapes: whatever the layout does, it must never draw
  -- over a box, lose a node, or overflow its width.
  t.it('never draws through a box, loses a node, or overflows (random graphs)', function()
    math.randomseed(42)
    for _ = 1, 60 do
      local count = math.random(2, 7)
      local nodes = {}
      for i = 1, count do
        nodes[i] = n('n' .. i, ({ 'parse', 'go', 'render', 'resolve.step', 'x' })[math.random(5)])
      end
      local edges = {}
      for _ = 1, math.random(1, count + 3) do
        edges[#edges + 1] = {
          from = 'n' .. math.random(count),
          to = 'n' .. math.random(count),
          label = math.random() < 0.3 and 'lbl' or nil,
        }
      end
      local d = valid {
        kind = 'flow',
        direction = math.random() < 0.5 and 'down' or 'right',
        nodes = nodes,
        edges = edges,
      }
      local width = math.random(40, 100)
      local r = diagram.render(d, { max_width = width })
      truthy(r.width <= width, 'overflowed')
      -- In the list fallback a node appears once per connection; count each once.
      local drawn = {}
      for _, h in ipairs(r.hits) do
        drawn[h.node] = true
      end
      eq(vim.tbl_count(drawn), count, 'every node is drawn')
      if not r.degraded or not r.degraded:find 'list' then
        local text = diagram.text(r)
        for _, h in ipairs(r.hits) do
          for row = h.row, h.row + h.height - 1 do
            local line = vim.fn.split(text[row + 1], '\\zs')
            for col = h.col, h.col + h.width - 1 do
              local edge = row == h.row or row == h.row + h.height - 1 or col == h.col or col == h.col + h.width - 1
              if edge then
                truthy(BORDER[line[col + 1]], string.format('box border overdrawn: %q', line[col + 1]))
              else
                falsy(LINE[line[col + 1]], 'a line runs through a box')
              end
            end
          end
        end
      end
    end
  end)
end)

t.describe('diagram: status and highlights', function()
  t.it('draws a broken node in the broken colour and the current one bold', function()
    local d = valid { kind = 'flow', nodes = { n 'a', n 'b' }, edges = { { from = 'a', to = 'b' } } }
    local status = { [d.nodes[1]] = 'broken', [d.nodes[2]] = 'here' }
    local r = diagram.render(d, { max_width = 80, status = status })
    local groups = {}
    for _, row in ipairs(r.rows) do
      for _, chunk in ipairs(row) do
        groups[vim.trim(chunk[1])] = chunk[2]
      end
    end
    eq(groups['a'], 'TourBroken')
    eq(groups['b'], 'TourDiagramHere')
  end)

  t.it('marks linked nodes apart from plain labels', function()
    eq((diagram.node_hl { label = 'x', file = 'a.lua' }), 'TourDiagramNode')
    eq((diagram.node_hl { label = 'x', step = 2 }), 'TourDiagramNode')
    eq((diagram.node_hl { label = 'x' }), 'TourDiagramText')
  end)
end)

t.describe('diagram: in the card', function()
  local d = valid { kind = 'calls', root = { label = 'main', children = { { label = 'helper' } } } }

  t.it('sits under the prose, centred, inside the borders', function()
    local r = diagram.render(d, { max_width = 40 })
    local lines =
      inline.build { title = 'T', body = 'Prose.', width = 30, indent = '', border = 'rounded', diagram = r }
    local text = vim.tbl_map(function(chunks)
      return table.concat(vim.tbl_map(function(c)
        return c[1]
      end, chunks))
    end, lines)
    contains(text[2], 'Prose.')
    eq(text[3], '│                                │') -- the separator row
    contains(text[4], 'main')
    contains(text[5], '└─ helper')
    for i = 2, #text - 1 do
      eq(vim.fn.strdisplaywidth(text[i]), 34, 'row ' .. i .. ' keeps the card width')
    end
  end)

  t.it('says when it had to be drawn simpler', function()
    local rows = inline.diagram_rows(
      { rows = { { { 'x', 'TourFloat' } } }, width = 1, hits = {}, degraded = 'labels shortened to fit' },
      20
    )
    eq(rows[#rows][1][2], 'TourDiagramHint')
    contains(rows[#rows][1][1], 'labels shortened')
  end)

  t.it('converts to buffer text with byte-accurate highlights', function()
    local r = diagram.render(d, { max_width = 40 })
    local lines, marks = inline.diagram_text(r, 20)
    eq(lines[1], '') -- separator
    for _, m in ipairs(marks) do
      local line = lines[m.row + 1]
      truthy(m.to <= #line + 1, 'mark inside its line')
    end
    local found
    for _, m in ipairs(marks) do
      if lines[m.row + 1]:sub(m.from + 1, m.to) == 'helper' then
        found = m.hl
      end
    end
    eq(found, 'TourDiagramText')
  end)
end)

t.describe('diagram: check', function()
  local repo = vim.fn.tempname()
  vim.fn.mkdir(repo .. '/src', 'p')
  vim.fn.writefile({ 'local M = {}', 'function M.go() end', 'return M' }, repo .. '/src/a.lua')

  t.it('reports nodes whose code is gone, and steps out of range', function()
    local step = {
      file = 'src/a.lua',
      description = 'x',
      diagram = valid {
        kind = 'flow',
        nodes = {
          n('ok', 'fine', { file = 'src/a.lua', symbol = 'M.go' }),
          n('gone', 'gone', { file = 'src/a.lua', symbol = 'M.nowhere' }),
          n('far', 'far', { step = 9 }),
          n('plain', 'just a label'),
        },
      },
    }
    local problems = check.check_diagram(step, repo, 3)
    eq(#problems, 2)
    contains(problems[1], 'diagram node "gone"')
    contains(problems[2], 'step 9 of 3')
  end)

  t.it('finds a step in the file even when diagram nodes carry `file` keys too', function()
    local path = repo .. '/nested.tour'
    vim.fn.writefile({
      '{',
      '  "title": "T",',
      '  "steps": [',
      '    {',
      '      "file": "one.lua",',
      '      "description": "a",',
      '      "diagram": { "kind": "flow", "nodes": [',
      '        { "id": "x", "label": "x", "file": "two.lua" },',
      '        { "id": "y", "label": "y", "file": "three.lua" }',
      '      ] }',
      '    },',
      '    {',
      '      "description": "b \\" { [ tricky",',
      '      "file": "two.lua"',
      '    }',
      '  ]',
      '}',
    }, path)
    eq(check.step_line(path, 1), 5)
    eq(check.step_line(path, 2), 14)
  end)
end)

t.describe('diagram: preview and warnings', function()
  local preview = require 'tour.preview'
  local repo = vim.fn.tempname()
  vim.fn.mkdir(repo .. '/src', 'p')
  vim.fn.writefile({ 'local M = {}', 'function M.go() end', 'return M' }, repo .. '/src/a.lua')

  t.it('prints each card as it renders, diagram inside the borders', function()
    local tour = parse.validate {
      title = 'T',
      steps = {
        {
          file = 'src/a.lua',
          symbol = 'M.go',
          title = 'Go',
          description = 'Prose.',
          diagram = { kind = 'calls', root = { label = 'main', children = { { label = 'go', file = 'src/a.lua', symbol = 'M.go' } } } },
        },
      },
    }
    local lines = preview.cards(tour, repo, 100)
    eq(lines[1], 'src/a.lua:2')
    contains(lines[2], 'Step 1/1 — Go')
    local joined = table.concat(lines, '\n')
    contains(joined, '└─ go')
    contains(joined, 'Prose.')
  end)

  t.it('warns, without failing, when a diagram is drawn simpler than written', function()
    local nodes, edges = {}, {}
    for i = 1, 9 do
      nodes[i] = n('n' .. i, 'a rather long node label number ' .. i)
      if i > 1 then
        edges[#edges + 1] = { from = 'n1', to = 'n' .. i }
      end
    end
    local wide = { diagram = valid { kind = 'flow', nodes = nodes, edges = edges } }
    local warnings = check.diagram_warnings(wide)
    eq(#warnings, 1)
    contains(warnings[1], 'at 116 columns')
    eq(check.diagram_warnings { diagram = valid { kind = 'calls', root = { label = 'x' } } }, {})
  end)
end)
