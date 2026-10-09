--- The active tour: discovery, navigation, mappings, teardown.
---
--- Exactly one tour can be active. Everything it touches -- extmarks, the float,
--- mappings, autocmds -- is torn down by `stop()`, which must leave no trace.

local parse = require 'tour.parse'
local resolve = require 'tour.resolve'
local render = require 'tour.render'
local diagram = require 'tour.diagram'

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
---
--- Sorted by name, which is what `:Tour` tab-completion wants. `mtime` rides
--- along for the picker, which sorts by recency instead: tours are written to
--- answer a question you asked minutes ago, so the newest is almost always the
--- one you mean.
---@return { name: string, path: string, mtime: integer }[]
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
    local stat = vim.uv.fs_stat(path)
    out[#out + 1] = {
      name = vim.fn.fnamemodify(path, ':t:r'),
      path = path,
      mtime = stat and stat.mtime and stat.mtime.sec or 0,
    }
  end
  table.sort(out, function(a, b)
    return a.name < b.name
  end)
  return out
end

--- Delete tour files from disk.
---
--- Tours are written to be read once and regenerated, so they pile up; this is
--- how the picker clears them out. Nothing expires on its own -- auto-deleting
--- files inside a directory you may be tracking in git is the kind of help that
--- eats the one tour you meant to keep.
---
--- Refuses anything that is not a `.tour` file inside the tour directory, so a
--- caller cannot turn this into a general-purpose unlink.
---@param paths string[]
---@return integer deleted, string[] errors
function M.delete(paths)
  local dir = M.tour_dir()
  local deleted, errors = 0, {}
  for _, path in ipairs(paths) do
    local full = vim.fs.normalize(path)
    if not full:match '%.tour$' or not vim.startswith(full, vim.fs.normalize(dir) .. '/') then
      errors[#errors + 1] = string.format('%s is not a tour file in %s', path, dir)
    else
      local ok, err = vim.uv.fs_unlink(full)
      if ok then
        deleted = deleted + 1
      else
        errors[#errors + 1] = string.format('%s: %s', vim.fn.fnamemodify(path, ':t'), tostring(err))
      end
    end
  end
  return deleted, errors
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

--- An action's keys as a list: the config accepts one key, a list, or `false`.
---@param lhs string|string[]|false|nil
---@return string[]
local function keys_of(lhs)
  if not lhs or lhs == '' then
    return {}
  end
  return type(lhs) == 'table' and lhs or { lhs }
end

local function apply_mappings()
  state.saved_maps = {}
  local maps = cfg().mappings
  local actions = {
    next = M.next,
    prev = M.prev,
    stage_next = M.next_stage,
    stage_prev = M.prev_stage,
    dismiss = render.dismiss,
    follow = M.follow,
    open = M.open_prose,
    here = M.here,
    dim = M.toggle_dim,
    help = render.show_keys,
    map = M.open_map,
  }
  for action, lhs in pairs(maps) do
    if actions[action] then
      for _, key in ipairs(keys_of(lhs)) do
        local existing = vim.fn.maparg(key, 'n', false, true)
        if existing and not vim.tbl_isempty(existing) then
          state.saved_maps[#state.saved_maps + 1] = existing
        end
        vim.keymap.set('n', key, actions[action], { desc = 'tour: ' .. action, silent = true })
      end
    end
  end
end

local function restore_mappings()
  for _, lhs in pairs(cfg().mappings) do
    for _, key in ipairs(keys_of(lhs)) do
      pcall(vim.keymap.del, 'n', key)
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
        if cur ~= render.code_win() and cur ~= render.float_win() and cur ~= render.keys_win_open() then
          render.close_float()
        end
      end)
    end,
  })
end

----------------------------------------------------------------------
-- Playback
----------------------------------------------------------------------

--- Show `path` in `win`, reusing an existing buffer rather than reloading it.
---
--- `:edit` is not good enough here: it refuses on a modified buffer, and it
--- propagates any exception thrown by another plugin's FileType or BufReadPost
--- autocmd. Neither is our bug, but both would take the tour down. bufadd and
--- bufload leave the buffer loaded and readable either way, so we check that
--- rather than trusting the call.
---@param win integer
---@param path string
---@return integer|nil bufnr, string|nil err
local function show_file(win, path)
  local bufnr = vim.fn.bufadd(path)
  if not vim.api.nvim_buf_is_loaded(bufnr) then
    pcall(vim.fn.bufload, bufnr)
  end
  if not vim.api.nvim_buf_is_loaded(bufnr) then
    return nil, 'could not be loaded'
  end
  pcall(function()
    vim.bo[bufnr].buflisted = true
  end)
  if vim.api.nvim_win_get_buf(win) ~= bufnr then
    local ok, err = pcall(vim.api.nvim_win_set_buf, win, bufnr)
    if not ok then
      return nil, tostring(err)
    end
  end
  return bufnr
end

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

--- The current stage's other parts that anchor in the same file as `step`,
--- each resolved against `bufnr`. A sibling that fails to resolve is simply
--- absent rather than guessed at, the same bargain a broken step gets.
---@param bufnr integer
---@param step tour.Step
---@param index integer
---@return { step: tour.Step, loc: tour.Location, index: integer }[]
local function stage_siblings(bufnr, step, index)
  local out = {}
  if not state.tour.staged then
    return out
  end
  local stage = state.tour.stages[step.stage_index]
  if stage.to == stage.from then
    return out
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local ft = vim.bo[bufnr].filetype
  for i = stage.from, stage.to do
    local sib = state.tour.steps[i]
    -- Same file and same version of it: in a review tour the old and new
    -- sides of one path are different texts.
    if i ~= index and sib.file == step.file and sib.rev == step.rev then
      local sloc = resolve.step(sib, lines, ft)
      if sloc then
        out[#out + 1] = { step = sib, loc = sloc, index = i }
      end
    end
  end
  return out
end

--- Open the map. As a recap (past the last step) it says so in its title.
---@param opts { recap: boolean|nil }|nil
function M.open_map(opts)
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  opts = opts or {}
  local map = require 'tour.map'
  map.open {
    tour = state.tour,
    root = state.root,
    current = not opts.recap and state.index or nil,
    visited = state.visited,
    title = opts.recap and (state.tour.title .. ' — that was the tour (:TourStop to finish)') or state.tour.title,
    keys = vim.tbl_filter(function(k)
      return type(k) == 'string'
    end, (function()
      local lhs = cfg().mappings.map
      return type(lhs) == 'table' and lhs or { lhs }
    end)()),
    on_step = function(step)
      M.goto_step(step)
    end,
    on_node = function(node)
      M.open_node(node)
    end,
  }
end

--- Draw the tour's diff of `step.file` into `bufnr`, which holds the step's
--- side of it. The new side of a working-tree diff is the live buffer, so the
--- drawing follows edits made since the tour was written.
---@param bufnr integer
---@param step tour.Step
function M.apply_diff(bufnr, step)
  local review = require 'tour.review'
  local side = step.side or 'new'
  local change = review.change_for(state.root, state.tour.diff, step.file, side)
  if not change then
    render.clear_diff()
    return
  end
  local live = side == 'new' and not state.tour.diff.head and vim.api.nvim_buf_get_lines(bufnr, 0, -1, false) or nil
  local fd = review.file_diff(state.root, state.tour.diff, change, live)
  local win = vim.fn.bufwinid(bufnr)
  local width = win ~= -1 and (vim.api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff) or 120
  render.apply_diff(bufnr, fd, side, width)
end

----------------------------------------------------------------------
-- Review tours
----------------------------------------------------------------------

--- A file at one side of the tour's diff, as a buffer: a revision buffer, or
--- the file itself for the working tree.
---@return integer|nil bufnr, string|nil err
local function side_buffer(path, rev)
  if rev then
    return require('tour.review').buffer(state.root, rev, path)
  end
  local full = state.root .. '/' .. path
  if not vim.uv.fs_stat(full) then
    return nil, string.format('`%s` does not exist in the working tree', path)
  end
  local buf = vim.fn.bufadd(full)
  pcall(vim.fn.bufload, buf)
  vim.bo[buf].buflisted = true
  return buf
end

local function close_split()
  if state.split and vim.api.nvim_win_is_valid(state.split) then
    pcall(vim.api.nvim_win_close, state.split, true)
  end
  state.split = nil
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    vim.api.nvim_win_call(state.win, function()
      vim.cmd 'diffoff'
    end)
  end
end

--- Put the other side of the step's file beside it, in Vim's own diff mode.
--- The inline drawing steps aside while it is open: one diff on screen.
---@return boolean opened
local function open_split(step)
  local review = require 'tour.review'
  local side = step.side or 'new'
  local other = side == 'new' and 'old' or 'new'
  local change = review.change_for(state.root, state.tour.diff, step.file, side)
  if not change then
    notify(string.format('`%s` is not part of this diff', step.file))
    return false
  end
  if change.status == (other == 'old' and 'A' or 'D') then
    notify(string.format('`%s` does not exist %s the change', step.file, other == 'old' and 'before' or 'after'))
    return false
  end
  local buf, err = side_buffer(other == 'old' and change.old_path or change.path, review.rev_for(state.tour.diff, other))
  if not buf then
    notify(err, vim.log.levels.WARN)
    return false
  end
  render.clear_diff()
  local win = playback_win()
  -- Old on the left, the way every diff tool lays it out.
  local split = vim.api.nvim_open_win(buf, false, { split = other == 'old' and 'left' or 'right', win = win })
  for _, w in ipairs { win, split } do
    vim.api.nvim_win_call(w, function()
      vim.cmd 'diffthis'
    end)
  end
  state.split = split
  return true
end

--- `:TourDiff` -- side by side on, or off. It stays on as you step.
function M.toggle_split()
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  if not state.tour.diff then
    return notify('this tour is not about a diff (it has no `diff` field)')
  end
  state.split_mode = not state.split_mode
  M.goto_step(state.index)
end

--- `:TourChanges` -- every hunk of the diff in the quickfix list, each with
--- the steps that explain it, so the change can be read in its own order and
--- the explanation found from any line of it.
---@return integer count
function M.changes_quickfix()
  if not state then
    notify('no tour is active', vim.log.levels.WARN)
    return 0
  end
  if not state.tour.diff then
    notify 'this tour is not about a diff (it has no `diff` field)'
    return 0
  end
  local review = require 'tour.review'
  local coverage, err = review.coverage(state.tour, state.root)
  if not coverage then
    notify(err, vim.log.levels.WARN)
    return 0
  end
  local items = {}
  for _, c in ipairs(coverage) do
    local change, h = c.file.change, c.hunk
    local deleted = change.status == 'D'
    local buf = deleted and side_buffer(change.old_path, state.tour.diff.base)
      or side_buffer(change.path, state.tour.diff.head)
    local by = #c.steps > 0 and ('step ' .. table.concat(c.steps, ', ')) or 'not in the tour'
    items[#items + 1] = {
      bufnr = buf,
      lnum = deleted and h.old_start or math.max(1, h.new_start),
      text = string.format('[%s] %s %s', by, require('tour.git').header(h), review.gist(c.file, h)),
    }
  end
  vim.fn.setqflist({}, ' ', { title = 'tour changes: ' .. state.tour.title, items = items })
  return #items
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
  state.visited = state.visited or {}
  state.visited[index] = true
  local step = steps[index]
  if state.split then
    close_split()
  end

  local win = playback_win()
  vim.api.nvim_set_current_win(win)

  local path = state.root .. '/' .. (step.file:gsub('^%./', ''))
  local broken, loc

  local stat = not step.rev and vim.uv.fs_stat(path)
  if step.rev then
    -- A review tour's step reads its file at a revision: a read-only buffer
    -- holding that version, not the file on disk.
    local buf, berr = require('tour.review').buffer(state.root, step.rev, step.file)
    if not buf then
      broken = berr
    else
      pcall(vim.api.nvim_win_set_buf, win, buf)
    end
    if not broken then
      local bufnr = vim.api.nvim_get_current_buf()
      local resolved, rerr = resolve.step(step, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), vim.bo[bufnr].filetype)
      if resolved then
        loc = resolved
      else
        broken = rerr
      end
    end
  elseif not stat or stat.type == 'directory' then
    broken = string.format('`%s` does not exist under %s', step.file, state.root)
  else
    local _, oerr = show_file(win, path)
    if oerr then
      broken = string.format('`%s` %s', step.file, oerr)
    end

    if not broken then
      local bufnr = vim.api.nvim_get_current_buf()
      -- Resolve against the buffer, not the file on disk, so unsaved edits count.
      local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
      local resolved, rerr = resolve.step(step, lines, vim.bo[bufnr].filetype)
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

  state.loc = loc
  render.decorate(bufnr, loc, render.summary(step, index, broken), broken ~= nil)

  if cfg().ui.winbar then
    if state.saved_winbar == nil then
      state.saved_winbar = vim.wo[win].winbar or ''
    end
    pcall(function()
      vim.wo[win].winbar = '%#TourTitle#' .. M.status():gsub('%%', '%%%%')
    end)
  end

  -- A review tour draws its change into whichever side of the file the step
  -- reads. Before the card, so the card's own virtual lines are placed after
  -- the diff's at the same line and read first.
  if state.tour.diff and not state.split_mode then
    M.apply_diff(bufnr, step)
  end

  -- A staged tour titles the card by chapter -- `Stage 2/5 — The wire · 3/4`
  -- -- so H/L reads as walking one explanation, not hopping between eleven.
  -- A tour without `stage` fields keeps the old step numbering.
  local title
  -- `stages` is derived by the parser; a tour table handed straight to
  -- `start()` may not carry it, and then plays exactly as before.
  local stages = state.tour.stages or {}
  local stage = stages[step.stage_index or 0]
  if state.tour.staged and stage then
    local head = stage.title or step.title
    local parts = stage.to - stage.from + 1
    local counter = parts > 1 and string.format(' · %d/%d', step.part, parts) or ''
    title = head and head ~= '' and string.format(' Stage %d/%d — %s%s ', step.stage_index, #stages, head, counter)
      or string.format(' Stage %d/%d%s ', step.stage_index, #stages, counter)
  else
    title = step.title and step.title ~= '' and string.format(' Step %d/%d — %s ', index, #steps, step.title)
      or string.format(' Step %d/%d ', index, #steps)
  end

  -- Old code and new look alike; the card says when it is the old.
  if state.tour.diff and step.side == 'old' then
    title = title:gsub(' $', '') .. ' · before ' .. require('tour.git').short(step.rev) .. ' '
  end

  -- The stage map: one dot per part, so a stage that spans files never springs
  -- the journey on you. Only when there is a journey to map.
  local map
  if state.tour.staged and stage and stage.to > stage.from then
    map = {}
    for i = stage.from, stage.to do
      map[#map + 1] = { file = vim.fs.basename(steps[i].file), current = i == index }
    end
  end

  state.diagram = step.diagram and M.diagram_renderer(step, index, loc, broken) or nil

  render.show {
    title = title,
    body = step.description,
    code_win = win,
    loc = loc,
    broken = broken,
    map = map,
    diagram = state.diagram,
    float = state.split_mode,
  }

  -- Experimental. Two attention aids, both driven by the step's scope and
  -- neither applied to a broken or unanchored step -- decorating the code
  -- around a guess would lend it confidence it has not earned.
  --
  -- Dim: the code outside the scope drops to one quiet colour, so the code the
  -- prose is about is the only code at full colour.
  --
  -- Terms: every identifier the prose names in backticks is underlined where
  -- it occurs inside the scope, wiring the explanation's words to the code's.
  local scope_from, scope_to
  if not broken and loc.via ~= 'default' and (state.dim or cfg().ui.link_terms) then
    scope_from, scope_to = resolve.scope(bufnr, loc)
  end

  -- The trail: the stage's other parts in this file collapse to one quiet line
  -- each at their anchors, so the stage's shape is visible in the code and H/L
  -- visibly walks it. Their scopes join the lit region when dimming -- the
  -- stage, not the part, is the thing being read.
  local siblings = (not broken and loc.via ~= 'default') and stage_siblings(bufnr, step, index) or {}
  local trail = {}
  for _, sib in ipairs(siblings) do
    if sib.loc.line ~= loc.line then
      trail[#trail + 1] = { line = sib.loc.line, text = sib.step.description }
    end
  end
  render.apply_trail(bufnr, trail)

  if state.dim and scope_from then
    local lit = { { scope_from, scope_to } }
    for _, sib in ipairs(siblings) do
      lit[#lit + 1] = { resolve.scope(bufnr, sib.loc) }
    end
    render.apply_dim(bufnr, lit)
  else
    render.clear_dim()
  end

  if cfg().ui.link_terms and scope_from then
    local named = require('tour.inline').code_terms(step.description)
    local buf_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    render.apply_terms(bufnr, resolve.term_ranges(buf_lines, scope_from, scope_to, named))
  else
    render.clear_terms()
  end

  -- Margin notes: each remark is anchored on its own by quoting its line, so
  -- they hold even when the step's own anchor has drifted -- but not when the
  -- step is broken, where any decoration would lend the guess confidence.
  if step.notes and not broken then
    local buf_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local placed = {}
    for _, note in ipairs(step.notes) do
      local nloc = resolve.note(note, buf_lines)
      if nloc then
        placed[#placed + 1] = { line = nloc.line, note = note.note }
      end
    end
    render.apply_notes(bufnr, placed)
  else
    render.clear_notes()
  end

  if state.split_mode and not broken and not open_split(step) then
    -- Nothing to put beside this step (its file is not in the diff, say);
    -- stay side by side for the steps that have one.
    render.clear_diff()
  end

  if broken then
    notify(string.format('step %d: %s', index, broken), vim.log.levels.WARN)
  end
end

----------------------------------------------------------------------
-- References
----------------------------------------------------------------------

--- Follow a link target from the current step's prose.
---
--- The prose is virtual text, so there is no cursor to put on a link -- the
--- targets are collected from the description instead and offered as a list.
---
--- Targets:
---   `#4` / `step:4`        another step of this tour
---   `path/to/file.lua`     a file, repo-relative
---   `path/to/file.lua:42`  ...at a line
---   `path/to/file.lua#pat` ...at the first match of a pattern
---   `https://...`          handed to `vim.ui.open`
---@param target string
function M.open_target(target)
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  target = vim.trim(target)

  local step_ref = target:match '^#(%d+)$' or target:match '^step:(%d+)$'
  if step_ref then
    return M.goto_step(tonumber(step_ref))
  end

  if target:match '^https?://' then
    return vim.ui.open(target)
  end

  local path, anchor = target:match '^([^#]+)#(.+)$'
  local lnum
  if not path then
    path, lnum = target:match '^(.-):(%d+)$'
  end
  path = path or target

  local full = state.root .. '/' .. (path:gsub('^%./', ''))
  if not vim.uv.fs_stat(full) then
    return notify(string.format('link target does not exist: %s', path), vim.log.levels.WARN)
  end

  local win = playback_win()
  vim.api.nvim_set_current_win(win)
  local _, oerr = show_file(win, full)
  if oerr then
    return notify(string.format('could not open %s: %s', path, oerr), vim.log.levels.WARN)
  end

  if anchor then
    local found = resolve.find_pattern(anchor, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    if found then
      vim.api.nvim_win_set_cursor(0, { found.line, found.col })
      vim.cmd 'normal! zz'
    else
      notify(string.format('link pattern did not match in %s: /%s/', path, anchor), vim.log.levels.WARN)
    end
  elseif lnum then
    local target_line = math.min(tonumber(lnum), vim.api.nvim_buf_line_count(0))
    vim.api.nvim_win_set_cursor(0, { target_line, 0 })
    vim.cmd 'normal! zz'
  end
end

----------------------------------------------------------------------
-- Diagrams
----------------------------------------------------------------------

local function same_file(a, b)
  return (a:gsub('^%./', '')) == (b:gsub('^%./', ''))
end

--- How each node of a step's diagram resolves right now: `broken` when its
--- code (or step) is gone, `here` when it is the very thing this step is
--- anchored on. Resolved on every visit, like the step itself, so fixing the
--- code shows up the next time you land here.
---@return table<table, 'broken'|'here'>
function M.diagram_status(step, index, loc, broken)
  local status = {}
  local count = state and #state.tour.steps or math.huge
  local root = state and state.root or M.root()
  for _, node in ipairs(diagram.nodes(step.diagram)) do
    if node.step then
      if node.step > count then
        status[node] = 'broken'
      elseif node.step == index then
        status[node] = 'here'
      end
    elseif node.file then
      local nloc = resolve.locate(node, root)
      if not nloc then
        status[node] = 'broken'
      elseif not broken and loc and same_file(node.file, step.file) and node.rev == step.rev and nloc.line == loc.line then
        status[node] = 'here'
      end
    end
  end
  return status
end

--- A function drawing the step's diagram at a given width. The card asks for
--- the width it has room for, the float and the prose window may ask again;
--- each width is laid out once per visit.
---@return fun(max_width: integer): tour.DiagramRender
function M.diagram_renderer(step, index, loc, broken)
  local status = M.diagram_status(step, index, loc, broken)
  local cache = {}
  return function(max_width)
    cache[max_width] = cache[max_width] or diagram.render(step.diagram, { max_width = max_width, status = status })
    return cache[max_width]
  end
end

--- Go where a diagram node points: another step, or the code it is anchored
--- to, resolved now -- and if it no longer resolves, say so and stay put.
---@param node table
function M.open_node(node)
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  if node.step then
    return M.goto_step(node.step)
  end
  if not node.file then
    return notify(string.format('diagram node "%s" does not link anywhere', node.label))
  end
  local loc, err = resolve.locate(node, state.root)
  if not loc then
    return notify(string.format('diagram node "%s": %s', node.label, err), vim.log.levels.WARN)
  end
  if node.rev then
    -- Code at a revision lives in a revision buffer, not the file on disk.
    local buf, berr = require('tour.review').buffer(state.root, node.rev, node.file)
    if not buf then
      return notify(string.format('diagram node "%s": %s', node.label, berr), vim.log.levels.WARN)
    end
    local win = playback_win()
    vim.api.nvim_set_current_win(win)
    vim.cmd "normal! m'"
    vim.api.nvim_win_set_buf(win, buf)
    vim.api.nvim_win_set_cursor(win, { loc.line, loc.col })
    return
  end
  M.open_target(node.file .. ':' .. loc.line)
end

--- Links in the current step. With one, follow it; with several, ask.
---@param index integer|nil pick the nth link directly
function M.follow(index)
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  local step = state.tour.steps[state.index]
  local links = require('tour.inline').links(step.description)
  -- A diagram's linked nodes are links too, listed after the prose's own.
  if step.diagram then
    for _, node in ipairs(diagram.nodes(step.diagram)) do
      if diagram.is_linked(node) then
        local where = node.step and string.format('step %d', node.step) or node.file
        links[#links + 1] = { label = '◇ ' .. node.label:gsub('\n', ' '), target = where, node = node }
      end
    end
  end
  local function open(link)
    if link.node then
      return M.open_node(link.node)
    end
    return M.open_target(link.target)
  end
  if #links == 0 then
    return notify 'this step has no links'
  end
  if index then
    local link = links[index]
    if not link then
      return notify(string.format('this step has %d link(s)', #links), vim.log.levels.WARN)
    end
    return open(link)
  end
  if #links == 1 then
    return open(links[1])
  end
  vim.ui.select(links, {
    prompt = 'Follow:',
    format_item = function(link)
      return string.format('%s  (%s)', link.label, link.target)
    end,
  }, function(choice)
    if choice then
      open(choice)
    end
  end)
end

--- Open the current step's prose in a window you can actually put a cursor in.
function M.open_prose()
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  local step = state.tour.steps[state.index]
  if not step then
    return
  end

  -- Where the badge on the border only says "this moved", here there is room to
  -- show what it moved from and to.
  local found
  if state.loc and state.bufnr and vim.api.nvim_buf_is_valid(state.bufnr) then
    found = (vim.api.nvim_buf_get_lines(state.bufnr, state.loc.line - 1, state.loc.line, false))[1]
  end
  local note = render.drift_note(render.drift(state.loc), step.text, found)

  render.open_prose_window {
    title = string.format('Step %d/%d%s', state.index, #state.tour.steps, step.title and (' — ' .. step.title) or ''),
    body = (note or '') .. step.description,
    root = state.root,
    on_follow = M.open_target,
    diagram = state.diagram and render.current_diagram() or nil,
    on_node = M.open_node,
  }
end

----------------------------------------------------------------------
-- Navigation surface
----------------------------------------------------------------------

--- `Tour 3/11 — The wire`, for a statusline. Empty when no tour is playing.
---@return string
function M.status()
  if not state then
    return ''
  end
  local step = state.tour.steps[state.index]
  local title = step and step.title or state.tour.title
  local side = ''
  if state.tour.diff and step then
    -- Which version of the file you are looking at is not obvious from the
    -- code, and reading the old side for the new one is the mistake to avoid.
    side = string.format('  [%s · %s]', step.side == 'old' and 'before' or 'after', require('tour.git').short(step.rev))
  end
  return string.format('Tour %d/%d%s%s', state.index, #state.tour.steps, title and (' — ' .. title) or '', side)
end

--- Every step of the active tour as quickfix entries, so `:cnext` walks it.
---@return integer count
function M.to_quickfix()
  if not state then
    notify('no tour is active', vim.log.levels.WARN)
    return 0
  end
  local items = {}
  for i, step in ipairs(state.tour.steps) do
    local loc = resolve.locate(step, state.root)
    local label = step.title or (vim.split(step.description, '\n', { plain = true })[1] or '')
    items[#items + 1] = {
      filename = not step.rev and state.root .. '/' .. (step.file:gsub('^%./', '')) or nil,
      bufnr = step.rev and require('tour.review').buffer(state.root, step.rev, step.file) or nil,
      lnum = loc and loc.line or 1,
      col = (loc and loc.col or 0) + 1,
      text = string.format('%d. %s', i, vim.trim((label:gsub('[`*_#]', '')))),
      type = loc and '' or 'E',
    }
  end
  vim.fn.setqflist({}, ' ', { title = 'tour: ' .. state.tour.title, items = items })
  return #items
end

--- Go back to the step you are on.
---
--- A tour does not hold you in place -- you can edit, follow a link, wander into
--- another file, and nothing interrupts you. That is the point, and it is also
--- why there has to be a way back: once you have moved, the step's prose is off
--- screen or dismissed and nothing says where you were.
---
--- Replaying the current step rather than restoring a saved cursor position, so
--- this also re-resolves the anchor. If you fixed the code the step described,
--- you land on where that line is *now*.
function M.here()
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  M.goto_step(state.index)
end

--- Toggle dimming for the rest of the tour.
---
--- A session-wide switch rather than a per-step one: turning it off is a
--- statement about how you want to read, not about this step.
function M.toggle_dim()
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  state.dim = not state.dim
  render.refresh_footer()
  if not state.dim then
    render.clear_dim()
    return notify 'focus off'
  end
  local loc = state.loc
  if loc and loc.via ~= 'default' and state.bufnr and vim.api.nvim_buf_is_valid(state.bufnr) then
    local step = state.tour.steps[state.index]
    local lit = { { resolve.scope(state.bufnr, loc) } }
    for _, sib in ipairs(stage_siblings(state.bufnr, step, state.index)) do
      lit[#lit + 1] = { resolve.scope(state.bufnr, sib.loc) }
    end
    render.apply_dim(state.bufnr, lit)
  end
  notify 'focus on'
end

--- Is focus (dimming) on for this session? Session intent, not whether any dim
--- extmarks are currently drawn -- a broken step dims nothing, but the footer's
--- `focus` hint should still show the switch as set.
---@return boolean
function M.focus_active()
  return state ~= nil and state.dim == true
end

function M.next()
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  if state.index >= #state.tour.steps then
    -- Tell them what you told them: past the last step, the map again.
    return M.open_map { recap = true }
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

--- Jump to the next stage's first part. In a tour without `stage` fields every
--- step is its own stage, so this degrades to `next`.
function M.next_stage()
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  local stages = state.tour.stages
  local cur = state.tour.steps[state.index].stage_index
  if cur >= #stages then
    return notify 'this is the last stage (:TourStop to finish)'
  end
  M.goto_step(stages[cur + 1].from)
end

--- Jump a stage back, the way `(` and `{` move: from inside a stage, first to
--- its opening part; from the opening part, to the previous stage's.
function M.prev_stage()
  if not state then
    return notify('no tour is active', vim.log.levels.WARN)
  end
  local stages = state.tour.stages
  local step = state.tour.steps[state.index]
  if step.part > 1 then
    return M.goto_step(stages[step.stage_index].from)
  end
  if step.stage_index <= 1 then
    return notify 'this is the first stage'
  end
  M.goto_step(stages[step.stage_index - 1].from)
end

--- Start a loaded tour.
---@param tour tour.Tour
function M.start(tour)
  if state then
    M.stop(true)
  end
  render.setup_highlights()
  -- A review tour naming `HEAD` or a branch reads it as it is now.
  require('tour.git').reset()
  state = {
    tour = tour,
    index = 0,
    root = M.root(),
    win = vim.api.nvim_get_current_win(),
    saved_maps = {},
    dim = cfg().ui.dim,
  }
  apply_mappings()
  setup_autocmds()

  if tour.diff then
    local git = require 'tour.git'
    notify(string.format('%s — explaining %s..%s', tour.title, git.short(tour.diff.base), git.short(tour.diff.head)))
  elseif tour.description and tour.description ~= '' then
    notify(string.format('%s — %s', tour.title, tour.description:gsub('%s+', ' ')))
  else
    notify(tour.title)
  end
  M.goto_step(1)
  -- Tell them what you are going to tell them.
  if cfg().ui.map_on_start and (#(tour.stages or {}) > 1 or tour.overview) then
    M.open_map()
  end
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
  if state.split then
    close_split()
  end
  render.dismiss()
  render.clear_all()
  if state.saved_winbar ~= nil and state.win and vim.api.nvim_win_is_valid(state.win) then
    pcall(function()
      vim.wo[state.win].winbar = state.saved_winbar
    end)
  end
  restore_mappings()
  pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
  local title = state.tour.title
  state = nil
  if not quiet then
    notify(string.format('stopped: %s', title))
  end
end

return M
