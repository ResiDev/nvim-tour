-- End-to-end check for diagrams: play a tour whose steps carry them, in a
-- throwaway repo, and prove the card draws them, the nodes can be followed --
-- from the picker and from inside the prose window -- and that nothing is left
-- behind. Run with `make smoke`.

local function fail(msg)
  vim.api.nvim_err_writeln('diagram smoke: ' .. msg)
  vim.cmd 'cquit 1'
end

local function assert_eq(actual, expected, what)
  if not vim.deep_equal(actual, expected) then
    fail(string.format('%s: expected %s, got %s', what, vim.inspect(expected), vim.inspect(actual)))
  end
end

vim.o.columns, vim.o.lines = 120, 60

local repo = vim.fn.tempname()
vim.fn.mkdir(repo .. '/.tours', 'p')
vim.fn.mkdir(repo .. '/src', 'p')
vim.fn.writefile({
  'local M = {}',
  '',
  'function M.load(path)',
  '  return M.parse(path)',
  'end',
  '',
  'function M.parse(path)',
  '  return {}',
  'end',
  '',
  'return M',
}, repo .. '/src/app.lua')

vim.fn.writefile({
  vim.json.encode {
    title = 'Diagram smoke',
    steps = {
      {
        file = 'src/app.lua',
        symbol = 'M.load',
        title = 'Loading',
        description = 'Load calls parse.',
        diagram = {
          kind = 'flow',
          nodes = {
            { id = 'load', label = 'load', file = 'src/app.lua', symbol = 'M.load' },
            { id = 'parse', label = 'parse', file = 'src/app.lua', symbol = 'M.parse' },
            { id = 'gone', label = 'vanished', file = 'src/app.lua', symbol = 'M.vanished' },
            { id = 'two', label = 'step two', step = 2 },
          },
          edges = {
            { from = 'load', to = 'parse', label = 'path' },
            { from = 'parse', to = 'gone' },
            { from = 'parse', to = 'two' },
          },
        },
      },
      {
        file = 'src/app.lua',
        symbol = 'M.parse',
        description = 'Parse, as a sequence.',
        diagram = {
          kind = 'sequence',
          participants = {
            { id = 'a', label = 'caller' },
            { id = 'b', label = 'parse', file = 'src/app.lua', symbol = 'M.parse' },
          },
          messages = {
            { from = 'a', to = 'b', label = 'path' },
            { from = 'b', to = 'a', label = '{}', reply = true },
          },
        },
      },
    },
  },
}, repo .. '/.tours/smoke.tour')

vim.cmd('cd ' .. vim.fn.fnameescape(repo))

local tour = require 'tour'
-- These walk the cards; the map that opens first has its own smoke test.
tour.config.ui.map_on_start = false
local session = require 'tour.session'
local render = require 'tour.render'

local notifications = {}
vim.notify = function(msg)
  notifications[#notifications + 1] = msg
end

--- The inline block's rows, as text and as chunks.
local function block()
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, render.ns, 0, -1, { details = true })) do
    if m[4].virt_lines then
      local text = vim.tbl_map(function(chunks)
        return table.concat(vim.tbl_map(function(c)
          return c[1]
        end, chunks))
      end, m[4].virt_lines)
      return text, m[4].virt_lines
    end
  end
end

--- The highlight a piece of text was drawn in, anywhere in the block.
local function hl_of(chunks_rows, needle)
  for _, chunks in ipairs(chunks_rows) do
    for _, c in ipairs(chunks) do
      if vim.trim(c[1]) == needle then
        return c[2]
      end
    end
  end
end

tour.start 'smoke'
if not session.active() then
  fail 'the tour did not start'
end

-- The card carries the diagram, under the prose.
local text, chunks = block()
if not text then
  fail 'no inline block for a step with a diagram'
end
local joined = table.concat(text, '\n')
for _, needle in ipairs { 'Load calls parse.', '│ load │', '│ parse │', 'vanished', 'path', '▼' } do
  if not joined:find(needle, 1, true) then
    fail('the card is missing ' .. vim.inspect(needle) .. ':\n' .. joined)
  end
end

-- Resolution shows: the node this step is on is bold, the dead one is red,
-- a live one is a link.
assert_eq(hl_of(chunks, 'load'), 'TourDiagramHere', 'the current node')
assert_eq(hl_of(chunks, 'vanished'), 'TourBroken', 'a node whose code is gone')
assert_eq(hl_of(chunks, 'parse'), 'TourDiagramNode', 'a linked node')

-- Every row of the card is the same width: the picture did not break the box.
local widths = {}
for _, line in ipairs(text) do
  widths[vim.fn.strdisplaywidth(line)] = true
end
assert_eq(vim.tbl_count(widths), 1, 'all card rows one width')

-- The picker lists the nodes after the prose's links; following one by index
-- lands on its code.
local parse_index
do
  local i = 0
  for _, node in ipairs(require('tour.diagram').nodes(session.current().tour.steps[1].diagram)) do
    i = i + 1
    if node.label == 'parse' then
      parse_index = i
    end
  end
end
tour.follow(parse_index)
assert_eq(vim.api.nvim_win_get_cursor(0)[1], 7, 'following the parse node lands on M.parse')

-- A dead node says so and does not move the cursor.
tour.goto_step(1)
local before = vim.api.nvim_win_get_cursor(0)
tour.follow(3)
assert_eq(vim.api.nvim_win_get_cursor(0), before, 'a dead node does not move the cursor')
local warned = false
for _, msg in ipairs(notifications) do
  if msg:find('vanished', 1, true) and msg:find('no definition', 1, true) then
    warned = true
  end
end
if not warned then
  fail 'following a dead node did not say why'
end

-- A step node moves the tour.
tour.goto_step(1)
tour.follow(4)
assert_eq(session.current().index, 2, 'a step node moves to that step')

-- Inside the prose window: Tab lands on nodes, Enter follows the one under the
-- cursor.
tour.goto_step(1)
session.open_prose()
local pwin = vim.api.nvim_get_current_win()
if not vim.api.nvim_win_get_config(pwin).relative or vim.api.nvim_win_get_config(pwin).relative == '' then
  fail 'gO did not open a floating prose window'
end
local plines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
if not table.concat(plines, '\n'):find('│ parse │', 1, true) then
  fail 'the prose window does not carry the diagram'
end
local labels = {}
for _ = 1, 4 do
  vim.api.nvim_feedkeys(vim.keycode '<Tab>', 'x', false)
  local row, col = unpack(vim.api.nvim_win_get_cursor(pwin))
  labels[#labels + 1] = vim.trim(plines[row]:sub(col + 1):match '^[^│]*')
end
assert_eq(labels, { 'load', 'parse', 'vanished', 'step two' }, 'Tab walks the nodes in reading order')
vim.api.nvim_feedkeys(vim.keycode '<Tab>', 'x', false) -- wraps round to `load`
vim.api.nvim_feedkeys(vim.keycode '<Tab>', 'x', false) -- `parse`
vim.api.nvim_feedkeys(vim.keycode '<CR>', 'x', false)
if vim.api.nvim_win_is_valid(pwin) then
  fail 'Enter on a node did not close the prose window'
end
assert_eq(vim.api.nvim_win_get_cursor(0)[1], 7, 'Enter on the parse node lands on M.parse')

-- The float mode carries the diagram too.
require('tour').config.ui.position = 'far'
tour.goto_step(2)
local fwin = render.float_win()
if not (fwin and vim.api.nvim_win_is_valid(fwin)) then
  fail 'no float in far mode'
end
local flines = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(fwin), 0, -1, false), '\n')
for _, needle in ipairs { '│ caller │', '│ parse │', '◀╌' } do
  if not flines:find(needle, 1, true) then
    fail('the float is missing ' .. vim.inspect(needle) .. ':\n' .. flines)
  end
end
require('tour').config.ui.position = 'inline'

-- `:TourCheck` reports the dead node.
local report = require('tour.check').run 'smoke'
if report.ok then
  fail ':TourCheck passed a tour with a dead diagram node'
end
assert_eq(report.problems, 1, 'exactly the one dead node is reported')

tour.stop()
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_is_valid(buf) and #vim.api.nvim_buf_get_extmarks(buf, render.ns, 0, -1, {}) > 0 then
    fail 'extmarks survived :TourStop'
  end
end

print 'diagram smoke: ok'
vim.cmd 'qall!'
