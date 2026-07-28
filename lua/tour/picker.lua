--- Choosing which tour to play, and throwing away the ones you are done with.
---
--- `vim.ui.select` cannot do this job. It is a one-shot API -- a list in, one
--- item out -- with no way to bind a key, mark several rows, or draw one as
--- unselectable. Deleting from the list needs all three. So this is a window
--- rather than a prompt, drawn from the same `theme.lua` groups as the prose so
--- it belongs to the plugin instead of to whichever picker you happen to have
--- installed.
---
--- The interface is `open()`. Rows, marks, keymaps and confirmation are not
--- anyone else's business.

local session = require 'tour.session'
local render = require 'tour.render'

local M = {}

local ns = vim.api.nvim_create_namespace 'tour.picker'

--- Open windows, so `open()` can focus an existing one instead of stacking.
---@type { win: integer, buf: integer }|nil
local current

----------------------------------------------------------------------
-- Rows
----------------------------------------------------------------------

--- `20m ago`, `3h ago`, `6d ago`.
---
--- Deliberately coarse. The question a reader is answering is "is this the one I
--- just asked for, or one from last week", and a timestamp makes them do the
--- subtraction themselves.
---@param mtime integer  seconds since the epoch
---@param now integer|nil
---@return string
function M.relative_time(mtime, now)
  local seconds = math.max(0, (now or os.time()) - mtime)
  if seconds < 60 then
    return 'just now'
  end
  for _, unit in ipairs { { 60, 'm', 60 }, { 3600, 'h', 24 }, { 86400, 'd', 7 } } do
    local size, suffix, limit = unit[1], unit[2], unit[3]
    local n = math.floor(seconds / size)
    if n < limit then
      return string.format('%d%s ago', n, suffix)
    end
  end
  return string.format('%dw ago', math.floor(seconds / 604800))
end

---@class tour.PickerEntry
---@field name string
---@field path string
---@field mtime integer
---@field tour tour.Tour|nil  nil when the file would not parse
---@field err string|nil

--- Every tour, newest first, each one loaded or marked as unreadable.
---
--- Loading parses small JSON; it does not resolve anchors. Showing staleness in
--- the list would mean running the whole of `:TourCheck` -- every file of every
--- step -- on every invocation, to answer a question you get three seconds later
--- by walking the tour, where a broken step announces itself anyway.
---@return tour.PickerEntry[]
function M.entries()
  local out = {}
  for _, entry in ipairs(session.discover()) do
    local tour, err = session.load(entry.path)
    out[#out + 1] = {
      name = entry.name,
      path = entry.path,
      mtime = entry.mtime,
      tour = tour,
      err = err,
    }
  end
  -- Newest first, but anything unreadable sinks below everything playable. It
  -- stays in the list -- this is where you would come looking for it -- yet a
  -- freshly written broken file must not take the cursor from the tour you
  -- actually asked for, which is the whole of the one-keystroke case.
  table.sort(out, function(a, b)
    if (a.tour ~= nil) ~= (b.tour ~= nil) then
      return a.tour ~= nil
    end
    if a.mtime ~= b.mtime then
      return a.mtime > b.mtime
    end
    return a.name < b.name
  end)
  return out
end

--- One row's text.
---
--- The name leads because it is the only part you can type at `:Tour`, and
--- because a left-aligned column of names scans faster than titles of varying
--- length. The title is the retrieval key -- authored as "short answer to the
--- question I asked" -- so it earns the width.
---@param entry tour.PickerEntry
---@param now integer|nil
---@return string
function M.row(entry, now)
  local age = M.relative_time(entry.mtime, now)
  if not entry.tour then
    return string.format('%s  —  will not parse  ·  %s', entry.name, age)
  end
  return string.format(
    '%s  —  %s  ·  %s  ·  %d step%s',
    entry.name,
    entry.tour.title,
    age,
    #entry.tour.steps,
    #entry.tour.steps == 1 and '' or 's'
  )
end

----------------------------------------------------------------------
-- Selection
----------------------------------------------------------------------

--- Which rows a delete would take.
---
--- `x` toggles a scattered mark; `v` anchors a contiguous range that `j`/`k`
--- extend. With neither in play the row under the cursor is the target, so `d`
--- on a single tour needs no ceremony.
---@param marks table<integer, boolean>
---@param visual integer|nil  the anchor row of an active `v` range
---@param cursor integer
---@return integer[] rows, boolean explicit  explicit = the user chose these
local function selected(marks, visual, cursor)
  local rows, explicit = {}, false
  local in_range = {}
  if visual then
    for row = math.min(visual, cursor), math.max(visual, cursor) do
      in_range[row] = true
    end
  end
  for row in pairs(marks) do
    in_range[row] = true
  end
  for row in pairs(in_range) do
    rows[#rows + 1] = row
    explicit = true
  end
  if not explicit then
    return { cursor }, false
  end
  table.sort(rows)
  return rows, true
end

M._internal = { selected = selected }

----------------------------------------------------------------------
-- The window
----------------------------------------------------------------------

local function close()
  if current and vim.api.nvim_win_is_valid(current.win) then
    vim.api.nvim_win_close(current.win, true)
  end
  current = nil
end

--- Draw the rows, the marks and the cursor-range highlight.
local function paint(state)
  local buf = state.buf
  local lines = {}
  for i, entry in ipairs(state.entries) do
    lines[i] = '  ' .. M.row(entry)
  end
  if #lines == 0 then
    lines = { '  no tours in ' .. session.tour_dir() }
  end

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local cursor = vim.api.nvim_win_get_cursor(state.win)[1]
  local marked = select(1, selected(state.marks, state.visual, cursor))
  local is_marked = {}
  if state.visual or next(state.marks) then
    for _, row in ipairs(marked) do
      is_marked[row] = true
    end
  end

  for i, entry in ipairs(state.entries) do
    local row = i - 1
    if is_marked[i] then
      vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
        virt_text = { { '›', 'TourRail' } },
        virt_text_pos = 'overlay',
        virt_text_win_col = 0,
        line_hl_group = 'TourHighlight',
        priority = 130,
      })
    end
    -- A tour that will not parse is shown rather than hidden -- the picker is
    -- where you come looking for it -- but it cannot be played.
    if not entry.tour then
      vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
        end_row = row,
        end_col = #lines[i],
        hl_group = 'TourBroken',
        priority = 125,
      })
    end
  end
end

local function confirm(prompt)
  local ok, answer = pcall(vim.fn.confirm, prompt, '&Yes\n&No', 2, 'Question')
  return ok and answer == 1
end

local function do_delete(state)
  if #state.entries == 0 then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(state.win)[1]
  local rows = selected(state.marks, state.visual, cursor)

  local paths, names = {}, {}
  for _, row in ipairs(rows) do
    local entry = state.entries[row]
    if entry then
      paths[#paths + 1] = entry.path
      names[#names + 1] = entry.name
    end
  end
  if #paths == 0 then
    return
  end

  -- One prompt for the batch, naming what it covers. These are regenerable by
  -- definition, so there is no undo and no per-file nagging.
  local prompt = #paths == 1 and string.format('Delete %s?', names[1])
    or string.format('Delete %d tours?\n  %s', #paths, table.concat(names, '\n  '))
  if not confirm(prompt) then
    return
  end

  local deleted, errors = session.delete(paths)
  for _, err in ipairs(errors) do
    vim.notify('[tour] ' .. err, vim.log.levels.ERROR)
  end
  if deleted > 0 then
    vim.notify(string.format('[tour] deleted %d tour%s', deleted, deleted == 1 and '' or 's'))
  end

  state.marks, state.visual = {}, nil
  state.entries = M.entries()
  if #state.entries == 0 then
    return close()
  end
  paint(state)
  local row = math.min(cursor, #state.entries)
  vim.api.nvim_win_set_cursor(state.win, { math.max(1, row), 0 })
  paint(state)
end

local function play(state)
  if #state.entries == 0 then
    return
  end
  local entry = state.entries[vim.api.nvim_win_get_cursor(state.win)[1]]
  if not entry then
    return
  end
  if not entry.tour then
    return vim.notify('[tour] ' .. (entry.err or 'this tour will not parse'), vim.log.levels.ERROR)
  end
  close()
  session.start(entry.tour)
end

--- Pick a tour to play, or clear out the ones you are done with.
---
--- Always shown, even for a single tour. Auto-starting the only one saves a
--- keystroke and costs you the two facts the list is for: which tour this is,
--- and how old it is. A stale tour that plays without announcing itself is
--- exactly the case worth catching.
function M.open()
  if current and vim.api.nvim_win_is_valid(current.win) then
    return vim.api.nvim_set_current_win(current.win)
  end

  local entries = M.entries()
  if #entries == 0 then
    return vim.notify(
      string.format('[tour] no .tour files found in %s', session.tour_dir()),
      vim.log.levels.WARN
    )
  end

  local ui = require('tour').config.ui
  local width = 0
  for _, entry in ipairs(entries) do
    width = math.max(width, vim.fn.strdisplaywidth(M.row(entry)) + 4)
  end
  width = math.max(40, math.min(width, vim.o.columns - 8))
  local height = math.max(1, math.min(#entries, math.floor(vim.o.lines * 0.5)))

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].buftype = 'nofile'

  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    width = width,
    height = height,
    style = 'minimal',
    border = type(ui.border) == 'string' and ui.border or 'rounded',
    title = ' Tours ',
    title_pos = 'left',
    footer = ' ⏎ play  x mark  v range  d delete  q close ',
    footer_pos = 'right',
    noautocmd = true,
  })
  vim.wo[win].winhighlight =
    'Normal:TourFloat,FloatBorder:TourFloatBorder,FloatTitle:TourTitle,FloatFooter:TourFooter,CursorLine:TourAnchorLine'
  vim.wo[win].cursorline = true

  current = { win = win, buf = buf }
  local state = { win = win, buf = buf, entries = entries, marks = {}, visual = nil }

  local function map(lhs, fn)
    vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true, silent = true })
  end

  map('<CR>', function()
    play(state)
  end)
  map('q', close)
  map('<Esc>', close)
  map('d', function()
    do_delete(state)
  end)
  map('x', function()
    local row = vim.api.nvim_win_get_cursor(win)[1]
    state.marks[row] = not state.marks[row] or nil
    paint(state)
    if row < #state.entries then
      vim.api.nvim_win_set_cursor(win, { row + 1, 0 })
      paint(state)
    end
  end)
  map('v', function()
    -- Anchor here, or drop the range if one is already open.
    state.visual = state.visual and nil or vim.api.nvim_win_get_cursor(win)[1]
    paint(state)
  end)
  for _, key in ipairs { 'j', 'k', '<Down>', '<Up>' } do
    map(key, function()
      local row = vim.api.nvim_win_get_cursor(win)[1]
      local step = (key == 'j' or key == '<Down>') and 1 or -1
      local target = math.max(1, math.min(#state.entries, row + step))
      vim.api.nvim_win_set_cursor(win, { target, 0 })
      paint(state)
    end)
  end

  vim.api.nvim_create_autocmd({ 'WinClosed', 'WinLeave' }, {
    buffer = buf,
    once = true,
    callback = function()
      current = nil
    end,
  })

  -- Newest first, and the cursor already on it: the common case is one keystroke.
  vim.api.nvim_win_set_cursor(win, { 1, 0 })
  paint(state)
end

return M
