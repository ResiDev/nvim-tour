-- End-to-end check for review tours: play a tour pinned to a diff, in a
-- throwaway repo, and prove each step lands in the right version of its file,
-- the change is drawn into the code, side by side opens and follows the tour,
-- the changes list names the explaining steps, and nothing is left behind.
-- Run with `make smoke`.

local function fail(msg)
  vim.api.nvim_err_writeln('review smoke: ' .. msg)
  vim.cmd 'cquit 1'
end

local function assert_eq(actual, expected, what)
  if not vim.deep_equal(actual, expected) then
    fail(string.format('%s: expected %s, got %s', what, vim.inspect(expected), vim.inspect(actual)))
  end
end

if vim.fn.executable 'git' == 0 then
  print 'review smoke: skipped (no git on PATH)'
  vim.cmd 'qall!'
end

vim.o.columns, vim.o.lines = 120, 60

local repo = vim.fn.tempname()
vim.fn.mkdir(repo .. '/.tours', 'p')
local function sh(args)
  local obj = vim.system(vim.list_extend({ 'git', '-C', repo }, args), { text = true }):wait()
  if obj.code ~= 0 then
    fail(table.concat(args, ' ') .. ': ' .. obj.stderr)
  end
end
sh { 'init', '-q' }
sh { 'config', 'user.email', 't@t' }
sh { 'config', 'user.name', 't' }
sh { 'config', 'commit.gpgsign', 'false' }
vim.fn.writefile({
  'local M = {}',
  '',
  'function M.get(key)',
  '  return store[key]',
  'end',
  '',
  'function M.clear()',
  '  store = {}',
  'end',
  '',
  'return M',
}, repo .. '/cache.lua')
sh { 'add', 'cache.lua' }
sh { 'commit', '-qm', 'base' }
local base = vim.trim(vim.system({ 'git', '-C', repo, 'rev-parse', 'HEAD' }, { text = true }):wait().stdout)

-- The head is the working tree: an uncommitted change.
vim.fn.writefile({
  'local M = {}',
  '',
  'function M.get(key)',
  '  local entry = store[key]',
  '  return entry and entry.value',
  'end',
  '',
  'return M',
}, repo .. '/cache.lua')

vim.fn.writefile({
  vim.json.encode {
    title = 'Review smoke',
    diff = { base = base },
    steps = {
      { file = 'cache.lua', symbol = 'M.get', description = 'Entries are wrapped.' },
      { file = 'cache.lua', side = 'old', symbol = 'M.clear', description = 'Clear goes.' },
    },
  },
}, repo .. '/.tours/review.tour')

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

--- Every tour extmark in the current buffer, with details.
local function marks()
  return vim.api.nvim_buf_get_extmarks(0, render.ns, 0, -1, { details = true })
end

local function lines_with(hl)
  local out = {}
  for _, m in ipairs(marks()) do
    if m[4].line_hl_group == hl then
      out[#out + 1] = m[2] + 1
    end
  end
  table.sort(out)
  return out
end

--- The text of every virtual line drawn in `hl`.
local function ghosts(hl)
  local out = {}
  for _, m in ipairs(marks()) do
    for _, chunks in ipairs(m[4].virt_lines or {}) do
      if chunks[1] and chunks[1][2] == hl then
        out[#out + 1] = vim.trim(table.concat(vim.tbl_map(function(c)
          return c[1]
        end, chunks)))
      end
    end
  end
  return out
end

tour.start 'review'
if not session.active() then
  fail 'the tour did not start'
end

-- Step 1: the new side, which for a working-tree diff is the file itself.
assert_eq(vim.api.nvim_buf_get_name(0), vim.uv.fs_realpath(repo) .. '/cache.lua', 'step 1 buffer')
assert_eq(vim.api.nvim_win_get_cursor(0)[1], 3, 'step 1 cursor')
assert_eq(lines_with 'TourDiffAdd', { 4, 5 }, 'added lines')
local removed = ghosts 'TourDiffDelete'
table.sort(removed)
assert_eq(removed, { '', 'end', 'function M.clear()', 'return store[key]', 'store = {}' }, 'removed lines')
if not session.status():find('[after · working tree]', 1, true) then
  fail('status does not say which side: ' .. session.status())
end

-- Step 2: the old side, in a read-only revision buffer, with the change
-- drawn the other way round.
tour.next()
local name = vim.api.nvim_buf_get_name(0)
if not name:find('tour://' .. base:sub(1, 7) .. '/cache.lua', 1, true) then
  fail('step 2 should read a revision buffer, got ' .. name)
end
assert_eq(vim.bo.modifiable, false, 'revision buffer is read-only')
assert_eq(vim.api.nvim_win_get_cursor(0)[1], 7, 'step 2 cursor')
assert_eq(lines_with 'TourDiffDelete', { 4, 5, 6, 7, 8 }, 'removed lines on the old side')
local added = ghosts 'TourDiffAdd'
table.sort(added)
assert_eq(added, { 'local entry = store[key]', 'return entry and entry.value' }, 'added lines on the old side')

-- Side by side: a second window in diff mode, the card moved to a float,
-- the inline drawing gone; it follows the tour, and toggles back off.
vim.cmd 'TourDiff'
local wins = vim.tbl_filter(function(w)
  return vim.api.nvim_win_get_config(w).relative == ''
end, vim.api.nvim_tabpage_list_wins(0))
assert_eq(#wins, 2, 'side by side opens a second window')
for _, w in ipairs(wins) do
  assert_eq(vim.wo[w].diff, true, 'both windows in diff mode')
end
if not render.float_is_open() then
  fail 'side by side should move the card to a float'
end
assert_eq(lines_with 'TourDiffDelete', {}, 'no inline drawing while side by side')
tour.prev()
wins = vim.tbl_filter(function(w)
  return vim.api.nvim_win_get_config(w).relative == ''
end, vim.api.nvim_tabpage_list_wins(0))
assert_eq(#wins, 2, 'side by side follows the tour')
vim.cmd 'TourDiff'
wins = vim.tbl_filter(function(w)
  return vim.api.nvim_win_get_config(w).relative == ''
end, vim.api.nvim_tabpage_list_wins(0))
assert_eq(#wins, 1, 'side by side toggles off')
assert_eq(vim.wo[wins[1]].diff, false, 'diff mode off again')
assert_eq(lines_with 'TourDiffAdd', { 4, 5 }, 'inline drawing back')

-- The changes list: every hunk, with the step explaining it.
vim.cmd 'TourChanges'
local qf = vim.fn.getqflist()
local texts = vim.tbl_map(function(item)
  return item.text
end, qf)
-- One hunk here (lines 4-8 become 4-5), and both steps explain part of it.
if #texts ~= 1 or not texts[1]:find('[step 1, 2]', 1, true) then
  fail('changes list: ' .. vim.inspect(texts))
end
vim.cmd 'cclose'

-- Editing the working tree redraws the diff on the next visit.
vim.api.nvim_buf_set_lines(0, 0, 1, false, { 'local M = { version = 2 }' })
tour.goto_step(1)
assert_eq(lines_with 'TourDiffAdd', { 1, 4, 5 }, 'the live buffer is the new side')

tour.stop()
if #marks() ~= 0 then
  fail 'stopping left decorations behind'
end

print 'review smoke: ok'
vim.cmd 'qall!'
