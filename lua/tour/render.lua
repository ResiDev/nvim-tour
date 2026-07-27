--- Everything the user actually sees: extmarks, virtual text, and the float.
---
--- The float is deliberately non-modal. It is never focused automatically, it
--- follows the anchored line as you scroll, and it hides itself rather than
--- covering the code it is describing.

local M = {}

M.ns = vim.api.nvim_create_namespace 'tour'

-- The float's window handle and the state needed to re-place it after a scroll.
---@type { win: integer?, buf: integer?, code_win: integer?, loc: tour.Location?, height: integer?, width: integer? }
local float = {}

local function config()
  return require('tour').config
end

function M.setup_highlights()
  local links = {
    TourHighlight = 'Search',
    TourVirtText = 'Comment',
    TourBroken = 'DiagnosticVirtualTextError',
    TourFloat = 'NormalFloat',
    TourFloatBorder = 'FloatBorder',
    TourTitle = 'FloatTitle',
  }
  for name, target in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = target, default = true })
  end
end

----------------------------------------------------------------------
-- Buffer decorations
----------------------------------------------------------------------

--- Remove every tour decoration from a buffer.
function M.clear(bufnr)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, M.ns, 0, -1)
  end
end

--- Remove tour decorations from every loaded buffer.
function M.clear_all()
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    M.clear(bufnr)
  end
end

--- Highlight the step's range and put a one-line summary at the end of it.
---@param bufnr integer
---@param loc tour.Location
---@param summary string|nil
---@param broken boolean|nil
function M.decorate(bufnr, loc, summary, broken)
  M.clear(bufnr)
  local hl = broken and 'TourBroken' or 'TourHighlight'
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local start_row = math.min(loc.line, line_count) - 1
  local end_row = math.min(loc.end_line, line_count) - 1

  pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, start_row, loc.col, {
    end_row = end_row,
    end_col = loc.end_col,
    hl_group = hl,
    hl_mode = 'combine',
    priority = 120,
  })

  if summary and summary ~= '' then
    pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, start_row, 0, {
      virt_text = { { '  ' .. summary, broken and 'TourBroken' or 'TourVirtText' } },
      virt_text_pos = 'eol',
      hl_mode = 'combine',
      priority = 120,
    })
  end
end

----------------------------------------------------------------------
-- Prose layout
----------------------------------------------------------------------

--- Greedy word wrap that leaves fenced code blocks alone and keeps list indents.
---@param text string
---@param width integer
---@return string[]
function M.wrap(text, width)
  local out = {}
  local in_fence = false
  for _, raw in ipairs(vim.split(text, '\n', { plain = true })) do
    if raw:match '^%s*```' then
      in_fence = not in_fence
      out[#out + 1] = raw
    elseif in_fence or raw == '' then
      out[#out + 1] = raw
    elseif vim.fn.strdisplaywidth(raw) <= width then
      out[#out + 1] = raw
    else
      local indent = raw:match '^%s*'
      -- Continuation lines of a list item line up under the text, not the bullet.
      local marker = raw:match '^%s*([%-%*%+]%s+)' or raw:match '^%s*(%d+%.%s+)'
      local hang = indent .. string.rep(' ', marker and #marker or 0)
      local current = nil
      for word in raw:gmatch '%S+' do
        if not current then
          current = indent .. word
        elseif vim.fn.strdisplaywidth(current .. ' ' .. word) <= width then
          current = current .. ' ' .. word
        else
          out[#out + 1] = current
          current = hang .. word
        end
      end
      out[#out + 1] = current
    end
  end
  return out
end

--- The single line that stays behind as virtual text once the float is closed.
---@param step tour.Step
---@param index integer
---@param broken string|nil
---@return string
function M.summary(step, index, broken)
  if broken then
    return string.format('%d. broken: %s', index, broken)
  end
  local text = step.title
  if not text or text == '' then
    -- First sentence of the description, stripped of the loudest markdown.
    local first = vim.split(step.description, '\n', { plain = true })[1] or ''
    first = first:gsub('[`*_#]', '')
    text = first:match '^(.-[%.%?!])%s' or first
  end
  text = vim.trim(text:gsub('%s+', ' '))
  if vim.fn.strdisplaywidth(text) > 60 then
    text = text:sub(1, 57) .. '...'
  end
  return string.format('%d. %s', index, text)
end

----------------------------------------------------------------------
-- The float
----------------------------------------------------------------------

--- Where to put a `height` x `width` float so it does not cover `loc`.
---@return table|nil win_config
local function geometry(code_win, loc, width, height)
  if not (code_win and vim.api.nvim_win_is_valid(code_win)) then
    return nil
  end
  local anchor = vim.fn.screenpos(code_win, loc.line, 1)
  if anchor.row == 0 then
    return nil -- anchored line is scrolled out of view; nothing to attach to
  end
  local tail = vim.fn.screenpos(code_win, loc.end_line, 1)
  local end_row = tail.row > 0 and tail.row or anchor.row

  local bottom_limit = vim.o.lines - vim.o.cmdheight
  local needed = height + 2 -- borders
  local space_below = bottom_limit - end_row
  local space_above = anchor.row - 1

  local place_below
  if space_below >= needed then
    place_below = true
  elseif space_above >= needed then
    place_below = false
  else
    place_below = space_below >= space_above
    height = math.max(1, (place_below and space_below or space_above) - 2)
  end

  local row = place_below and (end_row + 1) or (anchor.row - 2 - height)
  row = math.max(0, row)

  local win_col = vim.fn.win_screenpos(code_win)[2]
  local col = math.max(0, win_col - 1)
  if col + width + 2 > vim.o.columns then
    col = math.max(0, vim.o.columns - width - 2)
  end

  return { relative = 'editor', row = row, col = col, width = width, height = height }
end

--- Close the float, leaving the rest of the tour alone.
function M.close_float()
  if float.win and vim.api.nvim_win_is_valid(float.win) then
    vim.api.nvim_win_close(float.win, true)
  end
  if float.buf and vim.api.nvim_buf_is_valid(float.buf) then
    vim.api.nvim_buf_delete(float.buf, { force = true })
  end
  float = {}
end

function M.float_is_open()
  return float.win ~= nil and vim.api.nvim_win_is_valid(float.win)
end

--- Re-place the float after a scroll, resize, or cursor move. Cheap enough to
--- call from an autocmd.
function M.reposition()
  if not M.float_is_open() then
    return
  end
  local geo = geometry(float.code_win, float.loc, float.width, float.height)
  if not geo then
    M.close_float()
    return
  end
  geo.title = float.title
  geo.title_pos = 'left'
  geo.border = config().float.border
  pcall(vim.api.nvim_win_set_config, float.win, geo)
end

---@class tour.FloatOpts
---@field title string
---@field body string
---@field code_win integer
---@field loc tour.Location
---@field broken string|nil

--- Show the step's prose next to (never on top of) the code.
---@param opts tour.FloatOpts
function M.open_float(opts)
  M.close_float()
  local cfg = config().float

  local width = cfg.width
  if width <= 1 then
    width = math.floor(vim.o.columns * width)
  end
  width = math.max(20, math.min(width, vim.o.columns - 4))

  local body = opts.body
  if opts.broken then
    body = table.concat({
      '**This step could not be resolved.**',
      '',
      '> ' .. opts.broken,
      '',
      '---',
      '',
      body,
    }, '\n')
  end

  local lines = M.wrap(body, width)
  local max_height = math.floor((vim.o.lines - vim.o.cmdheight) * cfg.max_height)
  local height = math.max(1, math.min(#lines, max_height))

  local geo = geometry(opts.code_win, opts.loc, width, height)
  if not geo then
    return
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].filetype = 'markdown'

  geo.style = 'minimal'
  geo.border = cfg.border
  geo.title = opts.title
  geo.title_pos = 'left'
  geo.noautocmd = true
  -- Focusable so `<C-w>w` can reach it to scroll long prose, but we never move
  -- the cursor there ourselves -- the point is to keep editing uninterrupted.
  geo.focusable = true

  local win = vim.api.nvim_open_win(buf, false, geo)
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].conceallevel = 2
  vim.wo[win].concealcursor = 'nvic'
  vim.wo[win].winhighlight = 'Normal:TourFloat,FloatBorder:TourFloatBorder,FloatTitle:TourTitle'

  float = {
    win = win,
    buf = buf,
    code_win = opts.code_win,
    loc = opts.loc,
    width = width,
    height = geo.height,
    title = opts.title,
  }
end

--- Move the keyboard focus into the float (for scrolling long prose).
---@return boolean moved
function M.focus_float()
  if M.float_is_open() then
    vim.api.nvim_set_current_win(float.win)
    return true
  end
  return false
end

--- The window the float is anchored to, if any.
function M.code_win()
  return float.code_win
end

--- The float's own window handle, if it is open.
function M.float_win()
  return float.win
end

return M
