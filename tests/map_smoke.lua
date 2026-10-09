-- End-to-end check for the map: it opens when a staged tour starts, focused
-- and on the first stage; keys move and jump; `gm` brings it back with your
-- progress; past the last step it is the recap. Run with `make smoke`.

local function fail(msg)
  vim.api.nvim_err_writeln('map smoke: ' .. msg)
  vim.cmd 'cquit 1'
end

local function assert_eq(actual, expected, what)
  if not vim.deep_equal(actual, expected) then
    fail(string.format('%s: expected %s, got %s', what, vim.inspect(expected), vim.inspect(actual)))
  end
end

vim.o.columns, vim.o.lines = 120, 50

local repo = vim.fn.tempname()
vim.fn.mkdir(repo .. '/.tours', 'p')
for _, name in ipairs { 'a', 'b', 'c' } do
  vim.fn.writefile({ 'local ' .. name .. ' = 1', 'return ' .. name }, repo .. '/' .. name .. '.lua')
end
vim.fn.writefile({
  vim.json.encode {
    title = 'Map smoke',
    overview = 'Three stops, one file each.',
    steps = {
      { file = 'a.lua', line = 1, stage = 'First', description = 'a' },
      { file = 'b.lua', line = 1, stage = 'Second', description = 'b' },
      { file = 'c.lua', line = 2, stage = 'Third', description = 'c' },
    },
  },
}, repo .. '/.tours/map.tour')
vim.cmd('cd ' .. vim.fn.fnameescape(repo))

local tour = require 'tour'
local session = require 'tour.session'
local map = require 'tour.map'
vim.notify = function() end

local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'mx', false)
end

local function lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

tour.start 'map'
if not map.is_open() then
  fail 'the map should open when a staged tour starts'
end
assert_eq(vim.api.nvim_get_current_buf() ~= vim.fn.bufnr(repo .. '/a.lua'), true, 'the map is focused')
if not table.concat(lines(), '\n'):find('Three stops, one file each.', 1, true) then
  fail 'the overview is on the map'
end
if not vim.api.nvim_get_current_line():find '▸  1  First' then
  fail('the cursor starts on the current stage, got: ' .. vim.api.nvim_get_current_line())
end

-- j moves a stage; Enter goes there and closes the map.
press 'j'
if not vim.api.nvim_get_current_line():find '2  Second' then
  fail('j should move to the next stage, got: ' .. vim.api.nvim_get_current_line())
end
press '<CR>'
assert_eq(map.is_open(), false, 'Enter closes the map')
assert_eq(session.current().index, 2, 'Enter jumps to the stage')
assert_eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), 'b.lua', 'and shows its file')

-- gm brings it back with progress; a number jumps straight to a stage.
press 'gm'
if not map.is_open() then
  fail 'gm opens the map'
end
local text = table.concat(lines(), '\n')
if not text:find '·  1  First' and not text:find '✓  1  First' then
  fail('stage 1 should show as visited:\n' .. text)
end
press '3'
assert_eq(session.current().index, 3, 'a number jumps to its stage')

-- Next past the last step: the recap.
tour.next()
if not map.is_open() then
  fail 'next past the last step should open the recap'
end
press 'q'
assert_eq(map.is_open(), false, 'q closes the map')
assert_eq(session.current().index, 3, 'closing the recap leaves you where you were')

tour.stop()
print 'map smoke: ok'
vim.cmd 'qall!'
