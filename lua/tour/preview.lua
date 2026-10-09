--- Printing a tour's cards as text, without playing it.
---
--- `:TourCheck` proves every anchor resolves; it cannot say whether a diagram
--- came out readable. An agent that wrote the tour cannot see the editor, so
--- this draws every card exactly the way the inline renderer would -- prose,
--- diagram, degradation notes -- and prints it, for the author to read back:
---
---     nvim --headless -c 'TourPreview my-tour' -c 'qall'
---
--- Interactively it opens the same text in a scratch buffer.

local M = {}

--- The tour's map, as plain lines, in a frame like the float's.
---@param tour tour.Tour
---@param root string
---@param columns integer
---@return string[]
function M.map(tour, root, columns)
  local map = require 'tour.map'
  local width = math.min(columns - 8, 96)
  local built = map.build(tour, root, { width = width })
  local out = { '╭─ map: ' .. tour.title .. ' ' .. string.rep('─', math.max(0, width - 8 - vim.fn.strdisplaywidth(tour.title))) .. '╮' }
  for _, line in ipairs(map.text(built)) do
    out[#out + 1] = '│ ' .. line .. string.rep(' ', width - vim.fn.strdisplaywidth(line)) .. ' │'
  end
  out[#out + 1] = '╰' .. string.rep('─', width + 2) .. '╯'
  if tour.overview and tour.overview.diagram and built.diagram and built.diagram.render.degraded then
    out[#out + 1] = string.format('(overview diagram %s)', built.diagram.render.degraded)
  end
  out[#out + 1] = ''
  return out
end

--- The cards of one tour, as plain lines.
---@param tour tour.Tour
---@param root string
---@param columns integer  the width of the window the tour would play in
---@return string[]
function M.cards(tour, root, columns)
  local inline = require 'tour.inline'
  local diagram = require 'tour.diagram'
  local resolve = require 'tour.resolve'
  local session = require 'tour.session'
  local cfg = require('tour').config.ui

  -- A review tour prints, under each card, the hunks the step explains: the
  -- author's check that the prose sits on the change it is about.
  local by_step = {}
  if tour.diff then
    local review = require 'tour.review'
    for _, c in ipairs(review.coverage(tour, root) or {}) do
      for _, i in ipairs(c.steps) do
        by_step[i] = by_step[i] or {}
        table.insert(by_step[i], c)
      end
    end
  end

  local out = {}
  for i, step in ipairs(tour.steps) do
    local loc, broken = resolve.locate(step, root)

    -- The same sizing as the inline card: the configured width, widened to fit
    -- a diagram up to the room the window leaves.
    local room = math.max(20, columns - 4)
    local width = cfg.width <= 1 and math.floor(columns * cfg.width) or cfg.width
    width = math.max(20, math.min(width, room))
    local drawn
    if step.diagram then
      local status = session.diagram_status(step, i, loc, broken)
      drawn = diagram.render(step.diagram, { max_width = room, status = status })
      width = math.max(width, math.min(room, drawn.width))
    end

    local body = broken and ('> ' .. broken .. '\n\n---\n\n' .. step.description) or step.description
    local title = step.title and string.format(' Step %d/%d — %s ', i, #tour.steps, step.title)
      or string.format(' Step %d/%d ', i, #tour.steps)
    if step.stage then
      title = string.format(' Step %d/%d — stage: %s ', i, #tour.steps, step.stage)
    end
    if tour.diff and step.side == 'old' then
      title = title:gsub(' $', '') .. ' · before ' .. require('tour.git').short(step.rev) .. ' '
    end
    local lines = inline.build {
      title = title,
      body = body,
      width = width,
      indent = '',
      border = 'rounded',
      highlight_code = false,
      diagram = drawn,
    }
    local where = string.format('%s:%s', step.file, loc and loc.line or '?')
    if tour.diff then
      local git = require 'tour.git'
      where = string.format('%s  (%s side, %s)', where, step.side or 'new', git.short(step.rev))
    end
    out[#out + 1] = where
    for _, chunks in ipairs(lines) do
      out[#out + 1] = table.concat(vim.tbl_map(function(c)
        return c[1]
      end, chunks))
    end
    if tour.diff then
      local review = require 'tour.review'
      local hunks = by_step[i] or {}
      if #hunks == 0 then
        out[#out + 1] = '  (explains no hunk of the diff)'
      end
      for _, c in ipairs(hunks) do
        out[#out + 1] = '  ' .. c.file.change.path
        for _, line in ipairs(review.unified(c.file, c.hunk, 12)) do
          out[#out + 1] = '  ' .. line
        end
      end
    end
    out[#out + 1] = ''
  end
  return out
end

--- `:TourPreview [name] [columns]`
---@param args string
function M.command(args)
  local session = require 'tour.session'
  local name, columns
  for _, word in ipairs(vim.split(vim.trim(args or ''), '%s+', { trimempty = true })) do
    if word:match '^%d+$' then
      columns = tonumber(word)
    else
      name = word
    end
  end
  local headless = #vim.api.nvim_list_uis() == 0
  -- Headless there is no window to measure; assume a common full-width one.
  columns = columns or (headless and 120 or vim.api.nvim_win_get_width(0))

  local out = {}
  for _, entry in ipairs(session.discover()) do
    if not name or entry.name == name then
      local tour, err = session.load(entry.path)
      out[#out + 1] = string.format('==== %s (%d columns)', entry.name, columns)
      if tour then
        vim.list_extend(out, M.map(tour, session.root(), columns))
        vim.list_extend(out, M.cards(tour, session.root(), columns))
      else
        out[#out + 1] = 'does not parse: ' .. err
      end
    end
  end
  if #out == 0 then
    out[1] = name and string.format('no tour named %s', name) or 'no tours found'
  end

  if headless then
    for _, line in ipairs(out) do
      io.stdout:write(line .. '\n')
    end
    return
  end
  vim.cmd 'new'
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, out)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false
  vim.wo.wrap = false
end

return M
