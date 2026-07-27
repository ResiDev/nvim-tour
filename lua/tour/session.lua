--- The active tour: discovery, navigation, mappings, teardown.
---
--- Exactly one tour can be active. Everything it touches -- extmarks, the float,
--- mappings, autocmds -- is torn down by `stop()`, which must leave no trace.

local parse = require 'tour.parse'
local resolve = require 'tour.resolve'
local render = require 'tour.render'

local M = {}

---@class tour.State
---@field tour tour.Tour
---@field index integer
---@field root string
---@field win integer      the window the tour plays in
---@field bufnr integer|nil last decorated buffer
---@field saved_maps table[]
---@field augroup integer
local state = nil

local AUGROUP = 'TourSession'

local function cfg()
  return require('tour').config
end

local function notify(msg, level)
  vim.notify('[tour] ' .. msg, level or vim.log.levels.INFO)
end

----------------------------------------------------------------------
-- Discovery
----------------------------------------------------------------------

--- Repo root, or the cwd if we are not in a repo.
---@return string
function M.root()
  local start = vim.fn.getcwd()
  local found = vim.fs.find({ '.git', '.tours' }, { path = start, upward = true, limit = 1 })[1]
  if found then
    return vim.fs.dirname(found)
  end
  return start
end

--- Directory holding `.tour` files.
---@return string
function M.tour_dir()
  return M.root() .. '/' .. cfg().tour_dir
end

--- Every `.tour` file below the tour directory.
---@return { name: string, path: string }[]
function M.discover()
  local dir = M.tour_dir()
  if not vim.uv.fs_stat(dir) then
    return {}
  end
  local found = vim.fs.find(function(name)
    return name:match '%.tour$' ~= nil
  end, { path = dir, type = 'file', limit = math.huge })
  local out = {}
  for _, path in ipairs(found) do
    out[#out + 1] = { name = vim.fn.fnamemodify(path, ':t:r'), path = path }
  end
  table.sort(out, function(a, b)
    return a.name < b.name
  end)
  return out
end

--- Read and validate one `.tour` file.
---@param path string
---@return tour.Tour|nil, string|nil
function M.load(path)
  local lines, rerr = resolve.read_lines(path)
  if not lines then
    return nil, string.format('%s: %s', vim.fn.fnamemodify(path, ':t'), rerr)
  end
  local tour, perr = parse.tour(table.concat(lines, '\n'))
  if not tour then
    return nil, string.format('%s: %s', vim.fn.fnamemodify(path, ':t'), perr)
  end
  tour.path = path
  tour.name = vim.fn.fnamemodify(path, ':t:r')
  return tour
end

----------------------------------------------------------------------
-- Mappings and autocmds
----------------------------------------------------------------------

local function apply_mappings()
  state.saved_maps = {}
  local maps = cfg().mappings
  local actions = {
    next = M.next,
    prev = M.prev,
    close_float = render.close_float,
    focus_float = render.focus_float,
  }
  for action, lhs in pairs(maps) do
    if lhs and lhs ~= '' and actions[action] then
      local existing = vim.fn.maparg(lhs, 'n', false, true)
      if existing and not vim.tbl_isempty(existing) then
        state.saved_maps[#state.saved_maps + 1] = existing
      end
      vim.keymap.set('n', lhs, actions[action], { desc = 'tour: ' .. action, silent = true })
    end
  end
end

local function restore_mappings()
  for _, lhs in pairs(cfg().mappings) do
    if lhs and lhs ~= '' then
      pcall(vim.keymap.del, 'n', lhs)
    end
  end
  for _, saved in ipairs(state.saved_maps or {}) do
    pcall(vim.fn.mapset, saved)
  end
end

local function setup_autocmds()
  state.augroup = vim.api.nvim_create_augroup(AUGROUP, { clear = true })

  vim.api.nvim_create_autocmd({ 'WinScrolled', 'CursorMoved', 'VimResized', 'WinResized' }, {
    group = state.augroup,
    callback = function()
      if render.float_is_open() then
        vim.schedule(render.reposition)
      end
    end,
  })

  -- The float belongs to one window's code. Wander somewhere else and it gets
  -- out of the way rather than hovering over an unrelated buffer.
  vim.api.nvim_create_autocmd('WinEnter', {
    group = state.augroup,
    callback = function()
      vim.schedule(function()
        if not render.float_is_open() then
          return
        end
        local cur = vim.api.nvim_get_current_win()
        if cur ~= render.code_win() and cur ~= render.float_win() then
          render.close_float()
        end
      end)
    end,
  })
end

----------------------------------------------------------------------
-- Playback
----------------------------------------------------------------------

function M.active()
  return state ~= nil
end

function M.current()
  return state
end

--- Pick the window the tour plays in: the one we started from, if it still
--- exists and is a normal window.
local function playback_win()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    local ok, wcfg = pcall(vim.api.nvim_win_get_config, state.win)
    if ok and wcfg.relative == '' then
      return state.win
    end
  end
  local cur = vim.api.nvim_get_current_win()
  local ok, wcfg = pcall(vim.api.nvim_win_get_config, cur)
  if ok and wcfg.relative ~= '' then
    -- We are inside a float; fall back to the first normal window.
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local o, c = pcall(vim.api.nvim_win_get_config, win)
      if o and c.relative == '' then
        state.win = win
        return win
      end
    end
  end
  state.win = cur
  return cur
end

--- Jump to step `index` of the active tour.
---@param index integer
function M.goto_step(index)
  if not state then
    notify('no tour is active', vim.log.levels.WARN)
    return
  end
  local steps = state.tour.steps
  if index < 1 or index > #steps then
    notify(string.format('step %d is out of range (1-%d)', index, #steps), vim.log.levels.WARN)
    return
  end
  state.index = index
  local step = steps[index]

  local win = playback_win()
  vim.api.nvim_set_current_win(win)

  local path = state.root .. '/' .. (step.file:gsub('^%./', ''))
  local broken, loc

  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type == 'directory' then
    broken = string.format('`%s` does not exist under %s', step.file, state.root)
  else
    -- bufadd/bufload rather than `:edit`, so a buffer you have already opened
    -- and edited is reused as-is instead of being reloaded out from under you.
    local target = vim.fn.bufadd(path)
    if not vim.api.nvim_buf_is_loaded(target) then
      -- Another plugin's FileType/BufReadPost autocmd throwing is not our
      -- problem to fix, but it must not derail the tour: the buffer still ends
      -- up loaded and readable, so check that rather than trusting the call.
      pcall(vim.fn.bufload, target)
    end

    if not vim.api.nvim_buf_is_loaded(target) then
      broken = string.format('`%s` could not be loaded', step.file)
    else
      pcall(function()
        vim.bo[target].buflisted = true
      end)
      if vim.api.nvim_win_get_buf(win) ~= target then
        local ok, werr = pcall(vim.api.nvim_win_set_buf, win, target)
        if not ok then
          broken = string.format('could not show `%s`: %s', step.file, werr)
        end
      end
    end

    if not broken then
      local bufnr = vim.api.nvim_get_current_buf()
      -- Resolve against the buffer, not the file on disk, so unsaved edits count.
      local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
      local resolved, rerr = resolve.step(step, lines)
      if resolved then
        loc = resolved
      else
        broken = rerr
      end
    end
  end

  local bufnr = vim.api.nvim_get_current_buf()
  if state.bufnr and state.bufnr ~= bufnr then
    render.clear(state.bufnr)
  end
  state.bufnr = bufnr

  if loc then
    local line_count = vim.api.nvim_buf_line_count(bufnr)
    local target = math.min(loc.line, line_count)
    vim.api.nvim_win_set_cursor(win, { target, loc.col })
    vim.cmd 'normal! zz'
  else
    -- Anchor the message to wherever the cursor already is; do not guess a line.
    local cursor = vim.api.nvim_win_get_cursor(win)
    loc = { line = cursor[1], col = 0, end_line = cursor[1], end_col = 0, via = 'default' }
  end

  render.decorate(bufnr, loc, render.summary(step, index, broken), broken ~= nil)

  local title = step.title and step.title ~= '' and string.format(' Step %d/%d — %s ', index, #steps, step.title)
    or string.format(' Step %d/%d ', index, #steps)

  render.open_float {
    title = title,
    body = step.description,
    code_win = win,
    loc = loc,
    broken = broken,
  }

  if broken then
    notify(string.format('step %d: %s', index, broken), vim.log.levels.WARN)
  end
end

function M.next()
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  if state.index >= #state.tour.steps then
    return notify 'this is the last step (:TourStop to finish)'
  end
  M.goto_step(state.index + 1)
end

function M.prev()
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  if state.index <= 1 then
    return notify 'this is the first step'
  end
  M.goto_step(state.index - 1)
end

--- Start a loaded tour.
---@param tour tour.Tour
function M.start(tour)
  if state then
    M.stop(true)
  end
  render.setup_highlights()
  state = {
    tour = tour,
    index = 0,
    root = M.root(),
    win = vim.api.nvim_get_current_win(),
    saved_maps = {},
  }
  apply_mappings()
  setup_autocmds()

  if tour.description and tour.description ~= '' then
    notify(string.format('%s — %s', tour.title, tour.description:gsub('%s+', ' ')))
  else
    notify(tour.title)
  end
  M.goto_step(1)
end

--- Start a tour by file name (or title).
---@param name string
function M.start_by_name(name)
  for _, entry in ipairs(M.discover()) do
    if entry.name == name then
      local tour, err = M.load(entry.path)
      if not tour then
        return notify(err, vim.log.levels.ERROR)
      end
      return M.start(tour)
    end
  end
  -- Fall back to matching the human-readable title.
  for _, entry in ipairs(M.discover()) do
    local tour = M.load(entry.path)
    if tour and tour.title == name then
      return M.start(tour)
    end
  end
  notify(string.format('no tour named %q in %s', name, M.tour_dir()), vim.log.levels.ERROR)
end

--- End the tour and put everything back.
---@param quiet boolean|nil
function M.stop(quiet)
  if not state then
    if not quiet then
      notify 'no tour is active'
    end
    return
  end
  render.close_float()
  render.clear_all()
  restore_mappings()
  pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
  local title = state.tour.title
  state = nil
  if not quiet then
    notify(string.format('stopped: %s', title))
  end
end

return M
