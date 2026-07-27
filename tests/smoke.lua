-- End-to-end check: build a throwaway repo, play a tour in it, and prove that
-- stopping leaves nothing behind. Run with `make smoke`.

local function fail(msg)
  vim.api.nvim_err_writeln('smoke: ' .. msg)
  vim.cmd 'cquit 1'
end

local function assert_eq(actual, expected, what)
  if not vim.deep_equal(actual, expected) then
    fail(string.format('%s: expected %s, got %s', what, vim.inspect(expected), vim.inspect(actual)))
  end
end

local repo = vim.fn.tempname()
vim.fn.mkdir(repo .. '/.tours', 'p')
vim.fn.mkdir(repo .. '/src', 'p')
vim.fn.writefile({
  'local M = {}',
  '',
  'function M.compute(decks)',
  '  local totals = reduce(decks)',
  '  return totals',
  'end',
  '',
  'return M',
}, repo .. '/src/stats.lua')
vim.fn.writefile({
  vim.json.encode {
    title = 'Smoke tour',
    steps = {
      { file = 'src/stats.lua', pattern = 'local totals = reduce', title = 'The reduce', description = 'Raw accumulators.' },
      { file = 'src/stats.lua', line = 8, description = 'The export.' },
      { file = 'src/gone.lua', line = 1, description = 'This file is missing on purpose.' },
      { file = 'src/stats.lua', pattern = 'this pattern is stale', description = 'Broken anchor on purpose.' },
    },
  },
}, repo .. '/.tours/smoke.tour')

vim.cmd('cd ' .. vim.fn.fnameescape(repo))

local tour = require 'tour'
local session = require 'tour.session'
local render = require 'tour.render'

-- Silence the expected warnings for the deliberately broken steps.
local notifications = {}
vim.notify = function(msg)
  notifications[#notifications + 1] = msg
end

-- Neovim 0.11+ ships default `]t` / `[t` mappings. Snapshot whatever is there
-- so we can prove the tour hands the keys back exactly as it found them.
local MAPPED_KEYS = { ']t', '[t', 'q' }
local maps_before = {}
for _, lhs in ipairs(MAPPED_KEYS) do
  maps_before[lhs] = vim.fn.maparg(lhs, 'n', false, true)
end

assert_eq(#session.discover(), 1, 'discovered tours')
assert_eq(tour.names(), { 'smoke' }, 'tour names')

tour.start 'smoke'
if not session.active() then
  fail 'tour did not start'
end

-- Step 1: pattern anchor.
assert_eq(vim.api.nvim_win_get_cursor(0)[1], 4, 'step 1 line')
if not vim.endswith(vim.api.nvim_buf_get_name(0), 'src/stats.lua') then
  fail 'step 1 opened the wrong file'
end
local marks = vim.api.nvim_buf_get_extmarks(0, render.ns, 0, -1, {})
if #marks < 2 then
  fail 'step 1 left no highlight/virt_text extmarks'
end
if not render.float_is_open() then
  fail 'step 1 opened no float'
end
if vim.api.nvim_get_current_win() == render.float_win() then
  fail 'the float stole focus'
end

-- The float must not sit on top of the code it is describing.
local code_win = vim.api.nvim_get_current_win()
local wcfg = vim.api.nvim_win_get_config(render.float_win())
local anchor_row = vim.fn.screenpos(code_win, vim.api.nvim_win_get_cursor(code_win)[1], 1).row
local float_top, float_bottom = wcfg.row, wcfg.row + wcfg.height + 1 -- 1-based, borders included
if anchor_row >= float_top and anchor_row <= float_bottom then
  fail(string.format('float (rows %d-%d) covers the anchored line (row %d)', float_top, float_bottom, anchor_row))
end

-- The controls have to be discoverable without reading the docs.
local footer = wcfg.footer
if type(footer) == 'table' then
  footer = table.concat(vim.tbl_map(function(chunk)
    return type(chunk) == 'table' and chunk[1] or chunk
  end, footer))
end
for _, key in ipairs { ']t', '[t', 'q' } do
  if not (footer or ''):find(key, 1, true) then
    fail(string.format('float footer does not mention %s (got %s)', key, vim.inspect(wcfg.footer)))
  end
end

-- The pattern anchor must survive edits above it.
vim.api.nvim_buf_set_lines(0, 0, 0, false, { '-- a new header', '-- and another' })
tour.next()
tour.prev()
assert_eq(vim.api.nvim_win_get_cursor(0)[1], 6, 'pattern re-anchored after inserting 2 lines above')

-- `q` closes the float without ending the tour.
vim.api.nvim_feedkeys('q', 'x', false)
if render.float_is_open() then
  fail '`q` did not close the float'
end
if not session.active() then
  fail '`q` ended the tour; it should only close the float'
end

-- `]t` advances.
vim.api.nvim_feedkeys(']t', 'x', false)
assert_eq(session.current().index, 2, ']t advanced the step')

-- Step 3: missing file must be reported, not crash.
tour.goto_step(3)
assert_eq(session.current().index, 3, 'missing-file step is still the current step')

-- Step 4: stale pattern must not fall back to a line.
tour.goto_step(4)
local broken = false
for _, msg in ipairs(notifications) do
  if msg:find('did not match', 1, true) then
    broken = true
  end
end
if not broken then
  fail 'a stale pattern did not report itself as broken'
end

-- Teardown must be total.
local buffers = vim.api.nvim_list_bufs()
tour.stop()
if session.active() then
  fail 'tour still active after :TourStop'
end
if render.float_is_open() then
  fail 'float survived :TourStop'
end
for _, buf in ipairs(buffers) do
  if vim.api.nvim_buf_is_valid(buf) then
    local left = vim.api.nvim_buf_get_extmarks(buf, render.ns, 0, -1, {})
    if #left > 0 then
      fail(string.format('buffer %d still has %d tour extmarks', buf, #left))
    end
  end
end
for _, lhs in ipairs(MAPPED_KEYS) do
  local now = vim.fn.maparg(lhs, 'n', false, true)
  if vim.tbl_isempty(maps_before[lhs]) then
    if not vim.tbl_isempty(now) then
      fail(string.format('mapping %s survived :TourStop', lhs))
    end
  else
    if vim.tbl_isempty(now) then
      fail(string.format('%s was not restored to its pre-tour mapping', lhs))
    end
    if now.rhs ~= maps_before[lhs].rhs or now.callback ~= maps_before[lhs].callback then
      fail(string.format('%s was restored to the wrong mapping', lhs))
    end
  end
end
-- A deleted augroup makes nvim_get_autocmds throw, which is the outcome we want.
local group_ok, autocmds = pcall(vim.api.nvim_get_autocmds, { group = 'TourSession' })
if group_ok and not vim.tbl_isempty(autocmds) then
  fail 'TourSession autocmds survived :TourStop'
end

print 'smoke: ok'
vim.cmd 'qall!'
