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
vim.fn.writefile({ 'local H = {}', 'function H.reduce(t) end', 'return H' }, repo .. '/src/helper.lua')
vim.fn.writefile({
  vim.json.encode {
    title = 'Smoke tour',
    steps = {
      {
        file = 'src/stats.lua',
        pattern = 'local totals = reduce',
        title = 'The reduce',
        description = 'Raw accumulators. See [the helper](src/helper.lua) and [step 2](#2).',
        notes = { { text = '  return totals', note = 'still raw here' } },
      },
      { file = 'src/stats.lua', line = 8, description = 'The export.' },
      { file = 'src/gone.lua', line = 1, description = 'This file is missing on purpose.' },
      { file = 'src/stats.lua', pattern = 'this pattern is stale', description = 'Broken anchor on purpose.' },
    },
  },
}, repo .. '/.tours/smoke.tour')

vim.cmd('cd ' .. vim.fn.fnameescape(repo))

local tour = require 'tour'
-- These walk the cards; the map that opens first has its own smoke test.
tour.config.ui.map_on_start = false
local session = require 'tour.session'
local render = require 'tour.render'

-- Silence the expected warnings for the deliberately broken steps.
local notifications = {}
vim.notify = function(msg)
  notifications[#notifications + 1] = msg
end

-- Neovim 0.11+ ships default `]t` / `[t` mappings. Snapshot whatever is there
-- so we can prove the tour hands the keys back exactly as it found them.
local MAPPED_KEYS = { ']t', '[t', 'q', 'L', 'H', 'J', 'K' }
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
-- Default mode is 'inline': the prose is virtual lines beside the anchor, so the
-- code is pushed out of the way rather than covered, and no window is involved
-- at all.
local function inline_block(bufnr)
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr or 0, render.ns, 0, -1, { details = true })) do
    if mark[4] and mark[4].virt_lines then
      return mark
    end
  end
end

local function block_text(mark)
  local parts = {}
  for _, line in ipairs(mark[4].virt_lines) do
    for _, chunk in ipairs(line) do
      parts[#parts + 1] = chunk[1]
    end
    parts[#parts + 1] = '\n'
  end
  return table.concat(parts)
end

local mark = inline_block()
if not mark then
  fail 'step 1 rendered no inline prose block'
end
if render.float_is_open() then
  fail 'inline mode should not open a float'
end
if mark[2] ~= vim.api.nvim_win_get_cursor(0)[1] - 1 then
  fail(string.format('inline block sits on row %d, anchor is on row %d', mark[2], vim.api.nvim_win_get_cursor(0)[1] - 1))
end
-- It has to hang above that row, not below it. An anchor is usually the head of
-- something, and prose below the head splits it from its body: here that would
-- put the box between `local totals = reduce(decks)` and the `return` under it.
if not mark[4].virt_lines_above then
  fail 'inline block was drawn below the anchor, splitting the code it describes'
end

local text = block_text(mark)
for _, want in ipairs { 'Step 1/4', 'The reduce', 'Raw accumulators', 'L next', 'H prev', 'q close' } do
  if not text:find(want, 1, true) then
    fail(string.format('inline block does not contain %q', want))
  end
end
-- Markdown markers must be consumed, not printed.
if text:find('**', 1, true) then
  fail 'inline block leaked markdown bold markers'
end

-- The step's margin note sits at the end of the line it quotes (line 5),
-- independently of the step's own anchor (line 4).
local note_found = false
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, render.ns, 0, -1, { details = true })) do
  for _, chunk in ipairs(m[4].virt_text or {}) do
    if chunk[1]:find('still raw here', 1, true) then
      note_found = m[2] == 4 or fail(string.format('margin note landed on row %d, expected 4', m[2]))
    end
  end
end
if not note_found then
  fail 'the margin note was not rendered'
end

-- The pattern anchor must survive edits above it.
vim.api.nvim_buf_set_lines(0, 0, 0, false, { '-- a new header', '-- and another' })
tour.next()
tour.prev()
assert_eq(vim.api.nvim_win_get_cursor(0)[1], 6, 'pattern re-anchored after inserting 2 lines above')

-- `q` dismisses the prose without ending the tour.
vim.api.nvim_feedkeys('q', 'x', false)
if render.is_open() then
  fail '`q` did not dismiss the prose'
end
if not session.active() then
  fail '`q` ended the tour; it should only dismiss the prose'
end
if not inline_block() then
  -- The highlight and one-line summary must survive a dismiss.
  local left = vim.api.nvim_buf_get_extmarks(0, render.ns, 0, -1, {})
  if #left == 0 then
    fail '`q` removed the step highlight as well as the prose'
  end
end

-- `]t` advances, and so does `L`; `H` goes back.
vim.api.nvim_feedkeys(']t', 'x', false)
assert_eq(session.current().index, 2, ']t advanced the step')
vim.api.nvim_feedkeys('H', 'x', false)
assert_eq(session.current().index, 1, 'H went back a step')
vim.api.nvim_feedkeys('L', 'x', false)
assert_eq(session.current().index, 2, 'L advanced the step')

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

-- Links: follow by index, then come back.
tour.goto_step(1)
if session.status():find('Tour 1/4', 1, true) ~= 1 then
  fail('status() reads ' .. session.status())
end
tour.follow(1)
if not vim.endswith(vim.api.nvim_buf_get_name(0), 'src/helper.lua') then
  fail 'following link 1 did not open src/helper.lua'
end
tour.goto_step(1)
tour.follow(2) -- `#2` is a step reference
if session.current().index ~= 2 then
  fail 'following a #2 link did not move to step 2'
end

-- A symbol anchor resolves through the whole stack, not just in unit tests.
tour.stop()
vim.fn.writefile({
  vim.json.encode {
    title = 'Symbol tour',
    steps = { { file = 'src/helper.lua', symbol = 'H.reduce', title = 'By symbol', description = 'x' } },
  },
}, repo .. '/.tours/symbols.tour')
tour.start 'symbols'
if vim.api.nvim_win_get_cursor(0)[1] ~= 2 then
  fail('symbol anchor landed on line ' .. vim.api.nvim_win_get_cursor(0)[1] .. ', expected 2')
end
tour.stop()
vim.fn.delete(repo .. '/.tours/symbols.tour')

-- Quickfix: every step, with the broken ones marked.
tour.start 'smoke'
local n = session.to_quickfix()
if n ~= 4 then
  fail('quickfix got ' .. n .. ' entries, expected 4')
end
local qf = vim.fn.getqflist()
if qf[1].lnum ~= 4 then
  fail('quickfix entry 1 points at line ' .. qf[1].lnum .. ', expected 4')
end
if qf[4].type ~= 'E' then
  fail 'the broken step was not marked as an error in the quickfix list'
end

-- The checker must agree with what playback found.
local report = require('tour.check').run 'smoke'
if report.ok then
  fail 'check reported a tour with two broken anchors as ok'
end
if report.problems ~= 2 then
  fail('check found ' .. report.problems .. ' problems, expected 2')
end

-- The prose window: virtual text cannot hold a cursor, so this is the way in.
tour.goto_step(1)
local code_win = vim.api.nvim_get_current_win()
require('tour').open_prose()
local prose_win = vim.api.nvim_get_current_win()
if prose_win == code_win then
  fail 'the prose window did not take focus'
end
local prose_buf = vim.api.nvim_get_current_buf()

-- It must land exactly on the block, not near it. `nvim_open_win` positions a
-- bordered window by its OUTER box, so adding one for the border draws the
-- title twice, one row down and one column right.
local geo = render.block_geometry()
local pcfg = vim.api.nvim_win_get_config(prose_win)
if not geo then
  fail 'block_geometry() returned nothing while the block was on screen'
end
for _, field in ipairs { 'row', 'col', 'width', 'height' } do
  if pcfg[field] ~= geo[field] then
    fail(string.format('prose window %s is %s, block is %s', field, pcfg[field], geo[field]))
  end
end

-- Comparing the window against `block_geometry()` only proves they agree with
-- each other. Check the geometry against the screen independently: the block
-- hangs above the anchor, so its outer box -- `height` rows plus two borders --
-- ends on the screen row immediately before the anchored line.
local anchor_screen_row = vim.fn.screenpos(code_win, vim.api.nvim_win_get_cursor(code_win)[1], 1).row
if anchor_screen_row > 0 then
  local want = geo.row + geo.height + 3 -- 0-based top of the box -> 1-based row after it
  if anchor_screen_row ~= want then
    fail(string.format('block box ends on screen row %d, but the anchor is on row %d', want - 1, anchor_screen_row))
  end
end

-- ...and the block underneath must be blanked, or it draws through the window.
if not render.block_suspended() then
  fail 'the block was not blanked while the prose window was open'
end
local suspended = inline_block(vim.api.nvim_win_get_buf(code_win))
for i, line in ipairs(suspended[4].virt_lines) do
  if #line > 0 then
    fail(string.format('blanked block still draws content on row %d', i))
  end
end
-- The rows have to stay reserved, though, or the code below jumps up and the
-- window is left hovering over a hole that closed.
if #suspended[4].virt_lines < 3 then
  fail 'blanking the block collapsed the space it was holding'
end
if vim.bo[prose_buf].filetype ~= 'markdown' then
  fail 'the prose window is not markdown'
end
-- It has to be real text, or `gf` and search have nothing to work with.
local prose = table.concat(vim.api.nvim_buf_get_lines(prose_buf, 0, -1, false), '\n')
if not prose:find('[the helper](src/helper.lua)', 1, true) then
  fail 'the prose window does not contain the raw markdown'
end
if not (vim.bo[prose_buf].path or ''):find(repo, 1, true) then
  fail "'path' was not set to the repo root, so gf will not resolve"
end
-- `<CR>` on a link follows it and closes the window.
vim.api.nvim_win_set_cursor(prose_win, { 1, (prose:find('[the helper]', 1, true) or 1) })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<CR>', true, false, true), 'x', false)
if vim.api.nvim_win_is_valid(prose_win) then
  fail 'the prose window stayed open after following a link'
end
if not vim.endswith(vim.api.nvim_buf_get_name(0), 'src/helper.lua') then
  fail '<CR> in the prose window did not follow the link'
end

-- Closing must put the block's content back, whatever the exit route.
tour.goto_step(1)
require('tour').open_prose()
vim.api.nvim_feedkeys('q', 'x', false)
vim.wait(50)
if render.block_suspended() then
  fail 'the block stayed blanked after the prose window closed'
end
local restored = inline_block(vim.api.nvim_get_current_buf())
if not restored then
  fail 'the block did not come back after the prose window closed'
end
local drew = false
for _, line in ipairs(restored[4].virt_lines) do
  if #line > 0 then
    drew = true
  end
end
if not drew then
  fail 'the block came back empty'
end

-- The footer teaches the essentials and points at the overlay for the rest.
local hints = require('tour.render').footer_text()
for _, key in ipairs { 'L next', 'H prev', 'g? keys', 'q' } do
  if not hints:find(key, 1, true) then
    fail(string.format('footer does not mention %s (got %q)', key, hints))
  end
end

-- `g?` opens the keys overlay -- the one surface that takes focus -- listing
-- everything the footer no longer carries; pressing it again closes it.
local idx_before_keys = session.current().index
vim.api.nvim_feedkeys('g?', 'x', false)
local keys_win = render.keys_win_open()
if not keys_win then
  fail 'g? opened no keys overlay'
end
if vim.api.nvim_get_current_win() ~= keys_win then
  fail 'the keys overlay did not take focus'
end
local keys_text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(keys_win), 0, -1, false), '\n')
for _, want in ipairs { 'Enter', 'follow a link', 'gO', 'g.', 'gz' } do
  if not keys_text:find(want, 1, true) then
    fail(string.format('keys overlay does not mention %s', want))
  end
end
vim.api.nvim_feedkeys('g?', 'x', false)
if render.keys_win_open() then
  fail 'g? did not close the keys overlay it opened'
end
if session.current().index ~= idx_before_keys then
  fail 'closing the keys overlay disturbed the tour'
end

-- The focus toggle shows its state in the footer: `ui.dim` defaults to on, so
-- the hint starts checked, loses the mark when toggled off, and the block
-- already on screen is refreshed rather than waiting for the next step.
tour.goto_step(1)
if not session.focus_active() then
  fail 'focus is off at the start of a session despite ui.dim = true'
end
if not hints:find('focus ✓', 1, true) then
  fail(string.format('footer does not show the focus toggle as on (got %q)', hints))
end
session.toggle_dim()
if session.focus_active() then
  fail 'toggle_dim did not turn focus off'
end
if require('tour.render').footer_text():find('focus ✓', 1, true) then
  fail 'the focus hint kept its check mark after toggling off'
end
local toggled = inline_block(vim.api.nvim_get_current_buf())
if toggled and block_text(toggled):find('focus ✓', 1, true) then
  fail 'the on-screen block footer was not refreshed when focus toggled'
end
session.toggle_dim()
if not require('tour.render').footer_text():find('focus ✓', 1, true) then
  fail 'the focus hint did not regain its check mark after toggling back on'
end

-- The float modes have to keep clear of the anchored line as well.
for _, position in ipairs { 'far', 'beside', 'cursor' } do
  require('tour').config.ui.position = position
  tour.goto_step(1)
  if not render.float_is_open() then
    fail(string.format('position=%s opened no float', position))
  end
  if vim.api.nvim_get_current_win() == render.float_win() then
    fail(string.format('position=%s stole focus', position))
  end
  local w = vim.api.nvim_get_current_win()
  local wcfg = vim.api.nvim_win_get_config(render.float_win())
  local arow = vim.fn.screenpos(w, vim.api.nvim_win_get_cursor(w)[1], 1).row
  local ftop, fbot = wcfg.row, wcfg.row + wcfg.height + 1
  if position ~= 'cursor' and arow > 0 and arow >= ftop and arow <= fbot then
    fail(string.format('position=%s: float (rows %d-%d) covers the anchor (row %d)', position, ftop, fbot, arow))
  end
  local footer = wcfg.footer
  if type(footer) == 'table' then
    footer = table.concat(vim.tbl_map(function(c)
      return type(c) == 'table' and c[1] or c
    end, footer))
  end
  for _, key in ipairs { 'L next', 'H prev', 'q close' } do
    if not (footer or ''):find(key, 1, true) then
      fail(string.format('position=%s: footer does not mention %s', position, key))
    end
  end
end
require('tour').config.ui.position = 'inline'

-- A step anchored to line 1 stays above the anchor like any other. Virtual
-- lines above the first buffer line render since Neovim 0.11 -- they start
-- hidden, so the view must be scrolled into them via `topfill`.
vim.fn.writefile({
  vim.json.encode {
    title = 'Top of file',
    steps = { { file = 'src/stats.lua', line = 1, description = 'The very first line.' } },
  },
}, repo .. '/.tours/top.tour')
tour.start 'top'
local top_mark = inline_block()
if not top_mark then
  fail 'a step anchored to line 1 rendered no prose block'
end
if not top_mark[4].virt_lines_above then
  fail 'a step on line 1 flipped its block below the anchor instead of staying above'
end
if vim.fn.winsaveview().topfill == 0 then
  fail 'a step on line 1 left its block scrolled out of view (topfill is 0)'
end
tour.stop()

-- A staged tour: one concept told across parts, `stage` fields grouping the
-- flat CodeTour steps into chapters.
vim.fn.writefile({
  vim.json.encode {
    title = 'Staged tour',
    steps = {
      {
        stage = 'The reduce',
        file = 'src/stats.lua',
        text = 'function M.compute(decks)',
        description = 'Where the totals are made.',
      },
      { file = 'src/stats.lua', text = '  return totals', description = 'Still raw on the way out.' },
      { file = 'src/helper.lua', text = 'function H.reduce(t) end', description = 'The worker itself.' },
      { stage = 'The export', file = 'src/stats.lua', line = 8, description = 'One module, one table.' },
    },
  },
}, repo .. '/.tours/staged.tour')
tour.start 'staged'

-- `inline_block` grabs the first virt_lines mark, which in a staged tour may
-- be a one-line trail mark; the card is the one with several rows.
local function staged_block()
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, render.ns, 0, -1, { details = true })) do
    if m[4] and m[4].virt_lines and #m[4].virt_lines > 1 then
      return m
    end
  end
end

local staged_mark = staged_block()
if not staged_mark then
  fail 'staged tour rendered no prose block'
end
local staged_text = block_text(staged_mark)
if not staged_text:find('Stage 1/2', 1, true) or not staged_text:find('1/3', 1, true) then
  fail('staged card is not titled by chapter: ' .. vim.split(staged_text, '\n')[1])
end
-- The stage map: dots for the parts, the current one distinct, filenames along.
if not staged_text:find('◉', 1, true) or not staged_text:find('helper.lua', 1, true) then
  fail 'staged card carries no stage map'
end
-- The trail: the same-file sibling part collapses to one quiet line at its anchor.
local trail_row
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, render.ns, 0, -1, { details = true })) do
  if m[4] and m[4].virt_lines and #m[4].virt_lines == 1 then
    local chunk = m[4].virt_lines[1][1]
    if chunk and chunk[2] == 'TourTrail' and chunk[1]:find('Still raw', 1, true) then
      trail_row = m[2]
    end
  end
end
if not trail_row then
  fail "the stage's same-file sibling left no collapsed trail line"
end
-- Dimming lights the whole stage: neither same-file part's anchor line -- the
-- current one's, nor the trail sibling's -- may sit inside a dim wash.
local lit_lines = { session.current().loc.line, trail_row + 1 }
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, render.ns, 0, -1, { details = true })) do
  if m[4] and m[4].hl_group == 'TourDim' then
    for _, lnum in ipairs(lit_lines) do
      -- The wash covers lines m[2]+1 .. end_row, both 1-based.
      if lnum > m[2] and lnum <= m[4].end_row then
        fail(string.format('dim covered part anchor line %d (wash %d-%d)', lnum, m[2] + 1, m[4].end_row))
      end
    end
  end
end

-- `L` walks the parts; the counter moves, the stage holds.
vim.api.nvim_feedkeys('L', 'x', false)
assert_eq(session.current().index, 2, 'L moved to part 2')
staged_text = block_text(staged_block())
if not staged_text:find('2/3', 1, true) then
  fail 'part counter did not advance with L'
end

-- `J` turns the chapter; `K` from a stage opening goes to the previous stage.
vim.api.nvim_feedkeys('J', 'x', false)
assert_eq(session.current().index, 4, 'J jumped to the next stage')
staged_text = block_text(staged_block())
if not staged_text:find('Stage 2/2', 1, true) then
  fail 'J did not land on the next stage'
end
vim.api.nvim_feedkeys('K', 'x', false)
assert_eq(session.current().index, 1, 'K went back to the previous stage')
-- From inside a stage, `K` first returns to its opening part.
vim.api.nvim_feedkeys('LL', 'x', false)
assert_eq(session.current().index, 3, 'LL reached part 3')
vim.api.nvim_feedkeys('K', 'x', false)
assert_eq(session.current().index, 1, "K from mid-stage returned to the stage's opening part")

tour.stop()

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
