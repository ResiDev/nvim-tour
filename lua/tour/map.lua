--- The map: the whole tour, zoomed out.
---
--- Tell them what you are going to tell them; tell them; tell them what you
--- told them. A tour is the middle part, and on its own it is a corridor -- you
--- see one card at a time and never the building. The map is the other two:
--- shown when the tour starts, it says what is coming and in what order; shown
--- at the end, it is the recap; any time in between (`gm`) it is where you are
--- and the way to skip ahead.
---
--- What the author writes is the `overview` -- a few sentences, and optionally
--- a diagram whose boxes are the stages. Everything else is read off the tour:
--- one row per stage with its parts and files, how far you have got, and for a
--- review tour how much of the diff each stage walks and what it leaves out.
---
--- `build` is pure and returns chunk rows, so `:TourPreview` prints exactly
--- what the float shows; `open` is the float.

local diagram = require 'tour.diagram'
local inline = require 'tour.inline'

local M = {}

local function width_of(s)
  return vim.fn.strdisplaywidth(s)
end

--- One stage's title: its own, else the first part's title, else the first
--- line of its prose -- a legacy tour has no stage titles at all.
local function stage_title(tour, stage)
  if stage.title and stage.title ~= '' then
    return stage.title
  end
  local step = tour.steps[stage.from]
  if step.title and step.title ~= '' then
    return step.title
  end
  local first = vim.split(step.description, '\n', { plain = true })[1] or ''
  return vim.trim(inline.strip_links(first):gsub('[`*_#]', ''))
end

---@class tour.MapStage
---@field index integer
---@field title string
---@field from integer   first step
---@field parts integer
---@field files string[] basenames, in the order the stage visits them
---@field state 'current'|'done'|'started'|nil
---@field added integer|nil   review tours: lines the stage's hunks add
---@field removed integer|nil and remove

--- The stages as the map lists them.
---@param tour tour.Tour
---@param progress { current: integer|nil, visited: table<integer, boolean>|nil }|nil
---@return tour.MapStage[]
function M.stages(tour, progress)
  progress = progress or {}
  local visited = progress.visited or {}
  local out = {}
  for i, stage in ipairs(tour.stages) do
    local files, seen = {}, {}
    local seen_parts = 0
    for s = stage.from, stage.to do
      local name = vim.fs.basename(tour.steps[s].file)
      if not seen[name] then
        seen[name] = true
        files[#files + 1] = name
      end
      if visited[s] then
        seen_parts = seen_parts + 1
      end
    end
    local state
    if progress.current and progress.current >= stage.from and progress.current <= stage.to then
      state = 'current'
    elseif seen_parts == stage.to - stage.from + 1 then
      state = 'done'
    elseif seen_parts > 0 then
      state = 'started'
    end
    out[i] = {
      index = i,
      title = stage_title(tour, stage),
      from = stage.from,
      parts = stage.to - stage.from + 1,
      files = files,
      state = state,
    }
  end
  return out
end

--- A review tour's diff, split by stage: what each stage walks, the whole,
--- and what the tour leaves to the diff.
---@param tour tour.Tour
---@param root string
---@return { stages: table<integer, { added: integer, removed: integer }>, total: table, left: table }|nil
function M.diff_stats(tour, root)
  if not tour.diff then
    return nil
  end
  local coverage = require('tour.review').coverage(tour, root)
  if not coverage then
    return nil
  end
  local out = {
    stages = {},
    total = { added = 0, removed = 0, files = {} },
    left = { added = 0, removed = 0, hunks = 0, files = {}, seen = {} },
  }
  for _, c in ipairs(coverage) do
    local path = c.file.change.path
    local add, del = c.hunk.new_count, c.hunk.old_count
    out.total.added, out.total.removed = out.total.added + add, out.total.removed + del
    out.total.files[path] = true
    if #c.steps == 0 then
      out.left.hunks = out.left.hunks + 1
      out.left.added, out.left.removed = out.left.added + add, out.left.removed + del
      if not out.left.seen[path] then
        out.left.seen[path] = true
        out.left.files[#out.left.files + 1] = vim.fs.basename(path)
      end
    else
      -- A hunk two stages both walk counts once for each: each stage is
      -- telling you about it.
      local counted = {}
      for _, s in ipairs(c.steps) do
        local si = tour.steps[s].stage_index
        if si and not counted[si] then
          counted[si] = true
          local st = out.stages[si] or { added = 0, removed = 0 }
          st.added, st.removed = st.added + add, st.removed + del
          out.stages[si] = st
        end
      end
    end
  end
  return out
end

local function stat_chunks(added, removed)
  return {
    { '+' .. added, 'TourDiffAddSign' },
    { ' ', 'TourFloat' },
    { '−' .. removed, 'TourDiffDeleteSign' },
  }
end

local function chunks_width(chunks)
  local w = 0
  for _, c in ipairs(chunks) do
    w = w + width_of(c[1])
  end
  return w
end

local function pad(chunks, width)
  local w = chunks_width(chunks)
  if w < width then
    chunks[#chunks + 1] = { string.rep(' ', width - w), 'TourFloat' }
  end
  return chunks
end

local MARKER = {
  current = { '▸ ', 'TourMapCurrent' },
  done = { '✓ ', 'TourMap' },
  started = { '· ', 'TourMap' },
}

--- The stage rows, as a table: marker, number, title, then parts, files and
--- (for a review tour) lines changed, each in its own column. The title gives
--- way first, then the files column; parts and changes never do.
---@param list tour.MapStage[]
---@param stats table|nil
---@param width integer
---@return table[][]
local function stage_rows(list, stats, width)
  local function parts_of(st)
    return st.parts == 1 and '1 part' or (st.parts .. ' parts')
  end
  local function stat_of(st)
    local x = stats and stats.stages[st.index]
    return x and string.format('+%d −%d', x.added, x.removed) or (stats and '·' or '')
  end
  local parts_w, files_w, stat_w = 0, 0, 0
  for _, st in ipairs(list) do
    parts_w = math.max(parts_w, width_of(parts_of(st)))
    files_w = math.max(files_w, width_of(table.concat(st.files, ', ')))
    stat_w = math.max(stat_w, width_of(stat_of(st)))
  end
  files_w = math.min(files_w, 30)
  local fixed = 2 + 4 + 2 + parts_w + (stat_w > 0 and 2 + stat_w or 0)
  -- Files only when they leave the title room to say something.
  if width - fixed - 2 - files_w < 24 then
    files_w = 0
  end
  local title_w = width - fixed - (files_w > 0 and 2 + files_w or 0)

  local out = {}
  for _, st in ipairs(list) do
    local current = st.state == 'current'
    local row = {
      MARKER[st.state] or { '  ', 'TourFloat' },
      { string.format('%2d  ', st.index), current and 'TourMapCurrent' or 'TourFooter' },
    }
    local title = diagram.truncate(st.title, title_w)
    row[#row + 1] = { title, current and 'TourMapCurrent' or (st.state == 'done' and 'TourMap' or 'TourDiagramText') }
    pad(row, 6 + title_w + 2)
    row[#row + 1] = { parts_of(st), 'TourFooter' }
    pad(row, 6 + title_w + 2 + parts_w)
    if files_w > 0 then
      row[#row + 1] = { '  ' .. diagram.truncate(table.concat(st.files, ', '), files_w), 'TourFooter' }
      pad(row, 6 + title_w + 2 + parts_w + 2 + files_w)
    end
    if stat_w > 0 then
      local stat = stat_of(st)
      row[#row + 1] = { string.rep(' ', 2 + stat_w - width_of(stat)), 'TourFloat' }
      local plus, minus = stat:match '^(%+%d+) (−%d+)$'
      if plus then
        vim.list_extend(row, { { plus, 'TourDiffAddSign' }, { ' ', 'TourFloat' }, { minus, 'TourDiffDeleteSign' } })
      else
        row[#row + 1] = { stat, 'TourFooter' }
      end
    end
    out[#out + 1] = row
  end
  return out
end

---@class tour.MapBuild
---@field rows table[][]                 chunk rows, each padded to `width`
---@field width integer
---@field targets table<integer, integer> 0-based row -> the step it opens
---@field current_row integer|nil        the row of the stage you are on
---@field diagram { render: tour.DiagramRender, row: integer, col: integer }|nil

--- Lay the map out.
---@param tour tour.Tour
---@param root string
---@param opts { width: integer, current: integer|nil, visited: table|nil, stats: table|nil }
---@return tour.MapBuild
function M.build(tour, root, opts)
  local width = math.max(30, opts.width)
  local rows, targets = {}, {}
  local current_row, drawn
  local function add(chunks)
    rows[#rows + 1] = pad(chunks, width)
  end

  local stats = opts.stats
  if stats == nil and tour.diff then
    stats = M.diff_stats(tour, root)
  end

  -- A review tour says what it is explaining before anything else.
  if tour.diff then
    local git = require 'tour.git'
    local head = { { git.short(tour.diff.base) .. '..' .. git.short(tour.diff.head), 'TourTitle' } }
    if stats then
      local n = vim.tbl_count(stats.total.files)
      head[#head + 1] = { string.format('  ·  %d file%s  ·  ', n, n == 1 and '' or 's'), 'TourFooter' }
      vim.list_extend(head, stat_chunks(stats.total.added, stats.total.removed))
    end
    add(head)
    add {}
  end

  -- What the tour is about to tell: the author's overview, or failing that
  -- the tour's own description.
  local prose = tour.overview and tour.overview.description or tour.description
  if prose and prose ~= '' then
    for _, chunks in ipairs(inline.body_lines(prose, width)) do
      add(chunks)
    end
  end

  -- How the stages fit together, when the author drew it.
  if tour.overview and tour.overview.diagram then
    local status = {}
    local current_stage = opts.current and tour.steps[opts.current] and tour.steps[opts.current].stage_index
    for _, node in ipairs(diagram.nodes(tour.overview.diagram)) do
      if node.stage and node.stage == current_stage then
        status[node] = 'here'
      end
    end
    local r = diagram.render(tour.overview.diagram, { max_width = width, status = status })
    local drows, offset = inline.diagram_rows(r, width)
    local first = #rows + 1 -- diagram_rows leads with a blank row
    for _, row in ipairs(drows) do
      add(row)
    end
    drawn = { render = r, row = first, col = offset }
  end

  if #rows > 0 then
    add {}
  end
  local list = M.stages(tour, opts)
  for i, row in ipairs(stage_rows(list, stats, width)) do
    add(row)
    targets[#rows - 1] = list[i].from
    if list[i].state == 'current' then
      current_row = #rows - 1
    end
  end

  -- And what it does not: the rest of the change, left to the diff.
  if stats and stats.left.hunks > 0 then
    add {}
    local left = {
      {
        string.format(
          'Not in the tour: %d hunk%s in %s  ',
          stats.left.hunks,
          stats.left.hunks == 1 and '' or 's',
          diagram.truncate(table.concat(stats.left.files, ', '), math.max(10, width - 40))
        ),
        'TourFooter',
      },
    }
    vim.list_extend(left, stat_chunks(stats.left.added, stats.left.removed))
    add(left)
  end

  return { rows = rows, width = width, targets = targets, current_row = current_row, diagram = drawn }
end

--- Plain text of a build, for previews and tests.
---@param built tour.MapBuild
---@return string[]
function M.text(built)
  return vim.tbl_map(function(chunks)
    return (table.concat(vim.tbl_map(function(c)
      return c[1]
    end, chunks)):gsub('%s+$', ''))
  end, built.rows)
end

----------------------------------------------------------------------
-- The float
----------------------------------------------------------------------

local ns = vim.api.nvim_create_namespace 'tour.map'
local float = {}

function M.is_open()
  return float.win ~= nil and vim.api.nvim_win_is_valid(float.win)
end

function M.close()
  if M.is_open() then
    pcall(vim.api.nvim_win_close, float.win, true)
  end
  if float.return_win and vim.api.nvim_win_is_valid(float.return_win) then
    pcall(vim.api.nvim_set_current_win, float.return_win)
  end
  float = {}
end

--- Open the map, focused, the cursor on the stage you are on.
---@param opts { tour: tour.Tour, root: string, current: integer|nil, visited: table|nil, title: string|nil,
---  on_step: fun(step: integer), on_node: fun(node: table), keys: string[]|nil }
function M.open(opts)
  M.close()
  local width = math.min(vim.o.columns - 8, 96)
  local built = M.build(opts.tour, opts.root, { width = width, current = opts.current, visited = opts.visited })

  -- Real lines in a real buffer, so the cursor can move through them; the
  -- chunks' highlights become extmarks. One column of margin either side.
  local lines, marks = {}, {}
  for i, chunks in ipairs(built.rows) do
    local parts, byte = { ' ' }, 1
    for _, c in ipairs(chunks) do
      parts[#parts + 1] = c[1]
      if c[2] ~= 'TourFloat' then
        marks[#marks + 1] = { i - 1, byte, byte + #c[1], c[2] }
      end
      byte = byte + #c[1]
    end
    lines[i] = (table.concat(parts):gsub('%s+$', ''))
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for _, m in ipairs(marks) do
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, m[1], m[2], { end_col = math.min(m[3], #lines[m[1] + 1]), hl_group = m[4] })
  end
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'wipe'

  local height = math.min(#lines, vim.o.lines - 6)
  local return_win = vim.api.nvim_get_current_win()
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 2),
    col = math.floor((vim.o.columns - width - 2) / 2),
    width = width + 2,
    height = height,
    style = 'minimal',
    border = 'rounded',
    title = { { ' ' .. (opts.title or opts.tour.title) .. ' ', 'TourTitle' } },
    title_pos = 'left',
    footer = { { string.format(' Enter go   1-9 stage   %s or q close ', opts.keys and opts.keys[1] or 'gm'), 'TourFooter' } },
    footer_pos = 'right',
  })
  vim.wo[win].winhighlight = 'Normal:TourFloat,FloatBorder:TourFloatBorder,CursorLine:TourAnchorLine'
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  float = { win = win, buf = buf, built = built, return_win = return_win }

  local stage_rows = vim.tbl_keys(built.targets)
  table.sort(stage_rows)
  local start = built.current_row or stage_rows[1] or 0
  pcall(vim.api.nvim_win_set_cursor, win, { start + 1, 1 })

  local function go(step)
    M.close()
    opts.on_step(step)
  end

  local function enter()
    local cursor = vim.api.nvim_win_get_cursor(win)
    local row = cursor[1] - 1
    if built.targets[row] then
      return go(built.targets[row])
    end
    -- On the diagram: the box under the cursor.
    local d = built.diagram
    if d then
      local line = lines[row + 1] or ''
      local col = width_of(line:sub(1, cursor[2])) - 1 - d.col
      local node = diagram.hit(d.render, row - d.row, col)
      if node and node.step then
        return go(node.step)
      elseif node then
        M.close()
        return opts.on_node(node)
      end
    end
  end

  local function map(lhs, fn)
    vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  map('<CR>', enter)
  for _, key in ipairs(vim.list_extend({ 'q', '<Esc>' }, opts.keys or {})) do
    map(key, M.close)
  end
  for i = 1, math.min(9, #stage_rows) do
    map(tostring(i), function()
      go(built.targets[stage_rows[i]])
    end)
  end
  -- j/k step between stages once inside the list, so the cursor never rests
  -- on a blank line between the prose and the rows.
  local function hop(dir)
    local row = vim.api.nvim_win_get_cursor(win)[1] - 1
    local idx
    for i, r in ipairs(stage_rows) do
      if r == row then
        idx = i
      end
    end
    if idx then
      local nxt = stage_rows[math.max(1, math.min(#stage_rows, idx + dir))]
      vim.api.nvim_win_set_cursor(win, { nxt + 1, 1 })
    else
      vim.cmd('normal! ' .. (dir > 0 and 'j' or 'k'))
    end
  end
  map('j', function()
    hop(1)
  end)
  map('k', function()
    hop(-1)
  end)
  vim.api.nvim_create_autocmd('WinLeave', {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        if float.win == win then
          pcall(vim.api.nvim_win_close, win, true)
          float = {}
        end
      end)
    end,
  })
end

return M
