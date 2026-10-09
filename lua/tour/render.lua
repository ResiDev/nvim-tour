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

--- Derive the `Tour*` highlights from the active colorscheme.
function M.setup_highlights()
  require('tour.theme').apply(config().ui.style)
end

----------------------------------------------------------------------
-- Buffer decorations
----------------------------------------------------------------------

--- Remove every tour decoration from a buffer.
function M.clear(bufnr)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, M.ns, 0, -1)
    if M.block_buf() == bufnr then
      M.forget_block()
    end
    M.forget_dim(bufnr)
    M.forget_terms(bufnr)
    M.forget_notes(bufnr)
    M.forget_trail(bufnr)
    M.forget_diff(bufnr)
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

  -- A quiet wash across the whole line, a firmer tint on the exact range, and a
  -- marker in the sign column. Together they read as "you are here" without the
  -- shouting of a search hit -- this stays on screen for minutes at a time.
  pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, start_row, loc.col, {
    end_row = end_row,
    end_col = loc.end_col,
    hl_group = hl,
    line_hl_group = broken and 'TourBrokenBg' or 'TourAnchorLine',
    sign_text = '▎',
    sign_hl_group = broken and 'TourBroken' or 'TourSign',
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

--- How far the anchor drifted, as something to draw -- or nothing at all.
---
--- Silence is the signal. An exact match, or one differing only in whitespace,
--- reports 1 and gets no marker: a badge on every step is noise you stop reading
--- within one tour, and then it cannot warn you when it matters. Only a step
--- that actually fell through to fuzzy matching says anything.
---
--- The scale starts at the floor, since nothing below it ever resolves.
---@param loc tour.Location|nil
---@return { label: string, hl: string }|nil
function M.drift(loc)
  local confidence = loc and loc.confidence
  if not confidence or confidence >= 1 then
    return nil
  end
  local band = (confidence >= 0.9 and 4) or (confidence >= 0.8 and 3) or (confidence >= 0.7 and 2) or 1
  return {
    label = string.format('drifted %d%%', math.floor(confidence * 100 + 0.5)),
    hl = 'TourDrift' .. band,
  }
end

--- The evidence behind a drift badge, as markdown.
---
--- The badge on the border is a glance: something moved, roughly this much. It
--- deliberately does not say *what*, because the border is on screen for the
--- whole step and there is no room to argue. This is the detail, one keystroke
--- away in the prose window -- the line the tour was written against, and the
--- line that is there now, so you can judge the relocation yourself.
---@param drift { label: string, hl: string }|nil
---@param expected string|nil  the text the step quoted
---@param found string|nil     the line it resolved to
---@return string|nil
function M.drift_note(drift, expected, found)
  if not drift or not expected or not found then
    return nil
  end
  return table.concat({
    string.format('**This line has changed since the tour was written** (%s).', drift.label),
    '',
    'Written against:',
    '',
    '    ' .. expected,
    '',
    'Found here now:',
    '',
    '    ' .. found,
    '',
    '---',
    '',
  }, '\n')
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

local function code_win_buf(win)
  return vim.api.nvim_win_get_buf(win)
end

--- Screen row of a buffer line in `win`, 1-based, or 0 if it is off screen.
---
--- `screenpos()` needs an up-to-date screen and returns 0 when called in the
--- same tick as the jump that put the line there, which is exactly when we ask.
--- Fall back to counting from the window's first visible line.
local function screen_row(win, lnum)
  local pos = vim.fn.screenpos(win, lnum, 1)
  if pos.row > 0 then
    return pos.row
  end
  local ok, top = pcall(vim.api.nvim_win_call, win, function()
    return vim.fn.line 'w0'
  end)
  if not ok or lnum < top then
    return 0
  end
  local offset = lnum - top
  if offset >= vim.api.nvim_win_get_height(win) then
    return 0
  end
  return vim.fn.win_screenpos(win)[1] + offset
end

--- Where to put a `height` x `width` float so that it does not cover `loc`.
--- @param side 'top'|'bottom'|nil  keep a previously chosen edge, rather than
---   letting the float hop across the screen while you scroll
---@return table|nil win_config, string|nil side
local function geometry(code_win, loc, width, height, side)
  if not (code_win and vim.api.nvim_win_is_valid(code_win)) then
    return nil
  end

  local bottom_limit = vim.o.lines - vim.o.cmdheight -- last usable screen row, 1-based
  height = math.max(1, math.min(height, bottom_limit - 2))

  -- Which screen row is the step anchored to? Falls back to the cursor when the
  -- anchor has been scrolled out of view.
  local anchor_row = screen_row(code_win, loc.line)
  if anchor_row == 0 then
    anchor_row = screen_row(code_win, vim.api.nvim_win_get_cursor(code_win)[1])
  end

  local row
  if config().ui.position == 'cursor' then
    -- Hug the anchored range, flipping above/below to whichever side fits.
    if anchor_row == 0 then
      return nil
    end
    local end_row = screen_row(code_win, loc.end_line)
    if end_row == 0 then
      end_row = anchor_row
    end
    local needed = height + 2
    local space_below, space_above = bottom_limit - end_row, anchor_row - 1
    local below
    if space_below >= needed then
      below = true
    elseif space_above >= needed then
      below = false
    else
      below = space_below >= space_above
      height = math.max(1, (below and space_below or space_above) - 2)
    end
    row = below and (end_row + 1) or (anchor_row - 2 - height)
  elseif config().ui.position == 'beside' then
    -- Sit to the right of the code, level with the anchored line, if the widest
    -- line currently on screen leaves room. Adjacent *and* covering nothing.
    local info = vim.fn.getwininfo(code_win)[1]
    local win_left = vim.fn.win_screenpos(code_win)[2]
    local text_width = 0
    local lines = vim.api.nvim_buf_get_lines(code_win_buf(code_win), info.topline - 1, info.botline, false)
    for _, l in ipairs(lines) do
      text_width = math.max(text_width, vim.fn.strdisplaywidth(l))
    end
    local col = win_left - 1 + info.textoff + text_width + 2
    if col + width + 2 <= vim.o.columns and anchor_row > 0 then
      row = math.max(0, math.min(anchor_row - 1, bottom_limit - height - 1))
      return { relative = 'editor', row = row, col = col, width = width, height = height }, 'beside'
    end
    -- Not enough room; fall through to the far edge rather than overlapping.
    if not side then
      side = (anchor_row > 0 and anchor_row <= bottom_limit / 2) and 'bottom' or 'top'
    end
    row = side == 'bottom' and (bottom_limit - height - 1) or 1
  else
    -- Pin the float to whichever edge of the screen
    -- is furthest from the anchored line, so the code around the step -- which
    -- is the code you actually need to read -- stays uncovered. The side is
    -- chosen once per step and then held, so scrolling never makes it hop.
    if not side then
      side = (anchor_row > 0 and anchor_row <= bottom_limit / 2) and 'bottom' or 'top'
    end
    row = side == 'bottom' and (bottom_limit - height - 1) or 1
  end

  row = math.max(0, math.min(row, bottom_limit - height - 1))

  local win_col = vim.fn.win_screenpos(code_win)[2]
  local col = math.max(0, win_col - 1)
  if col + width + 2 > vim.o.columns then
    col = math.max(0, vim.o.columns - width - 2)
  end

  return { relative = 'editor', row = row, col = col, width = width, height = height }, side
end

--- The `L next  H prev  q close` hint along the bottom border, built from the
--- mappings that are actually live.
---@return string|nil
--- `<CR>` is Vim notation, not something a reader should have to decode.
local KEY_LABELS = {
  ['<cr>'] = 'Enter',
  ['<esc>'] = 'Esc',
  ['<tab>'] = 'Tab',
  ['<space>'] = 'Space',
  ['<bs>'] = 'Backspace',
}

---@param lhs string
---@return string
function M.key_label(lhs)
  return KEY_LABELS[lhs:lower()] or lhs
end

-- Display order, each with how readily it may be dropped when the box is too
-- narrow to hold the whole hint. Moving a step and closing the prose are what
-- you cannot guess; `focus` outlives the `link`/`open` conveniences because it
-- is the only place the state of the dimming toggle is shown.
-- Only the essentials: moving, the stateful focus toggle, the way out, and
-- `keys`, which teaches everything else. The rest of the mappings live in the
-- `g?` overlay rather than crowding every card's border.
local FOOTER_HINTS = {
  { 'next', 'next', 1 },
  { 'prev', 'prev', 1 },
  { 'dim', 'focus', 3 },
  { 'help', 'keys', 2 },
  { 'dismiss', 'close', 2 },
}

--- The `L next  H prev  q close` hint for the bottom border, as
--- `{text, highlight}` chunks: keys in `TourFooterKey`, labels in `TourFooter`.
--- Two tones rather than one, because a footer dim enough to stay out of the
--- prose's way is too dim to read as a single wash -- the keys carry the
--- brightness, the labels stay quiet.
---
--- Trimmed to fit rather than allowed to overflow: the hint is drawn *into* the
--- border, so one hint too many does not wrap, it pushes the corner off the end
--- and the box stops being a box.
---@param max_width integer|nil  columns available, borders excluded
---@return [string, string][]|nil
function M.footer(max_width)
  local maps = config().mappings
  local shown = {}
  for _, entry in ipairs(FOOTER_HINTS) do
    local lhs = maps[entry[1]]
    -- An action may hold several keys; the hint teaches the first one.
    if type(lhs) == 'table' then
      lhs = lhs[1]
    end
    if lhs and lhs ~= '' then
      local label = entry[2]
      -- `focus` is a toggle, so its hint carries its state.
      if entry[1] == 'dim' and require('tour.session').focus_active() then
        label = label .. ' ✓'
      end
      shown[#shown + 1] = { key = M.key_label(lhs), label = label, drop = entry[3] }
    end
  end

  -- Three columns between hints, so the pairs read as pairs and not as one
  -- run of words; one column of padding against each border corner.
  local function width_used()
    local w = 2 + 3 * (#shown - 1)
    for _, hint in ipairs(shown) do
      w = w + vim.fn.strdisplaywidth(hint.key .. ' ' .. hint.label)
    end
    return w
  end

  while #shown > 0 do
    if not max_width or width_used() <= max_width then
      local chunks = {}
      for i, hint in ipairs(shown) do
        chunks[#chunks + 1] = { (i == 1 and ' ' or '   ') .. hint.key, 'TourFooterKey' }
        chunks[#chunks + 1] = { ' ' .. hint.label .. (i == #shown and ' ' or ''), 'TourFooter' }
      end
      return chunks
    end
    -- Drop the most expendable, latest-listed hint and measure again.
    local worst, at = 0, nil
    for i, hint in ipairs(shown) do
      if hint.drop >= worst then
        worst, at = hint.drop, i
      end
    end
    table.remove(shown, at)
  end
  return nil
end

-- Every action in display order, with the words the `g?` overlay teaches it
-- by. The footer's one-word labels are separate (FOOTER_HINTS): a border has
-- no room for sentences, an overlay has no need to abbreviate.
local KEY_HELP = {
  { 'next', 'next part' },
  { 'prev', 'previous part' },
  { 'stage_next', 'next stage' },
  { 'stage_prev', 'start of stage, then previous stage' },
  { 'follow', 'follow a link in the prose' },
  { 'open', 'open the prose in a window you can enter' },
  { 'here', 'go back to the step you are on' },
  { 'dim', 'toggle focus (dimming)' },
  { 'map', 'the map: every stage, and where you are' },
  { 'help', 'these keys' },
  { 'dismiss', 'dismiss the prose' },
}

--- The `g?` overlay's lines: every live mapping, all of an action's keys, the
--- key column padded flush. Pure, for the tests; `show_keys` draws it.
---@return string[] lines, integer key_width
function M.keys_lines()
  local maps = config().mappings
  local rows, key_width = {}, 0
  for _, entry in ipairs(KEY_HELP) do
    local lhs = maps[entry[1]]
    if lhs and lhs ~= '' then
      local keys = {}
      for _, key in ipairs(type(lhs) == 'table' and lhs or { lhs }) do
        keys[#keys + 1] = M.key_label(key)
      end
      local label = entry[2]
      if entry[1] == 'dim' and require('tour.session').focus_active() then
        label = label .. ' ✓'
      end
      rows[#rows + 1] = { keys = table.concat(keys, '  '), label = label }
      key_width = math.max(key_width, vim.fn.strdisplaywidth(rows[#rows].keys))
    end
  end
  local lines = {}
  for _, row in ipairs(rows) do
    local pad = string.rep(' ', key_width - vim.fn.strdisplaywidth(row.keys))
    lines[#lines + 1] = ' ' .. row.keys .. pad .. '  ' .. row.label .. ' '
  end
  return lines, key_width
end

-- The keys overlay's window, so closing and the WinEnter autocmd can both
-- recognise it.
local keys_win

--- The overlay's window handle, if it is open.
function M.keys_win_open()
  return keys_win ~= nil and vim.api.nvim_win_is_valid(keys_win) and keys_win or nil
end

--- Show every live tour key in a small float by the cursor. The one surface
--- that takes focus on purpose: it exists only while being read, and any of
--- `q`, `<Esc>` or the help key itself puts you back where you were.
function M.show_keys()
  local open = M.keys_win_open()
  if open then
    pcall(vim.api.nvim_win_close, open, true)
    return
  end
  local lines, key_width = M.keys_lines()
  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'wipe'
  for i = 1, #lines do
    pcall(vim.api.nvim_buf_set_extmark, buf, M.ns, i - 1, 0, {
      end_row = i - 1,
      end_col = 1 + key_width,
      hl_group = 'TourFooterKey',
    })
  end

  local cfg = config().ui
  keys_win = vim.api.nvim_open_win(buf, true, {
    relative = 'cursor',
    row = 1,
    col = 0,
    width = width,
    height = #lines,
    style = 'minimal',
    border = type(cfg.border) == 'string' and cfg.border or 'rounded',
    title = ' Keys ',
    title_pos = 'left',
    zindex = 60,
  })
  vim.wo[keys_win].winhighlight = 'NormalFloat:TourFloat,FloatBorder:TourFloatBorder,FloatTitle:TourTitle'

  local function close()
    local win = M.keys_win_open()
    if win then
      pcall(vim.api.nvim_win_close, win, true)
    end
    keys_win = nil
  end
  local help_keys = config().mappings.help
  local closers = { 'q', '<Esc>' }
  for _, key in ipairs(type(help_keys) == 'table' and help_keys or { help_keys }) do
    closers[#closers + 1] = key
  end
  for _, lhs in ipairs(closers) do
    if lhs and lhs ~= '' then
      vim.keymap.set('n', lhs, close, { buffer = buf, nowait = true, desc = 'tour: close the keys overlay' })
    end
  end
  vim.api.nvim_create_autocmd('BufLeave', { buffer = buf, once = true, callback = close })
end

--- The stage map as `{text, highlight}` chunks: one dot per part of the
--- current stage, filenames under the dots' feet -- `● query.ts  ◉ types.ts`
--- -- so a stage that spans files never springs the journey on you. Falls back
--- to bare dots when the filenames do not fit, and to nothing when even those
--- do not.
---@param map { file: string, current: boolean }[]
---@param max_width integer
---@return [string, string][]|nil
function M.stage_map(map, max_width)
  local function chunks_of(with_names)
    local out = {}
    for i, part in ipairs(map) do
      local text = (i > 1 and '  ' or '') .. (part.current and '◉' or '●')
      if with_names then
        text = text .. ' ' .. part.file
      end
      out[#out + 1] = { text, part.current and 'TourMapCurrent' or 'TourMap' }
    end
    return out
  end
  local function fits(chunks)
    local w = 0
    for _, chunk in ipairs(chunks) do
      w = w + vim.fn.strdisplaywidth(chunk[1])
    end
    return w <= max_width
  end
  local full = chunks_of(true)
  if fits(full) then
    return full
  end
  local dots = chunks_of(false)
  return fits(dots) and dots or nil
end

--- The stage map flattened to plain text, for the float's markdown body.
---@param map { file: string, current: boolean }[]
---@return string
function M.stage_map_text(map)
  local chunks = M.stage_map(map, math.huge) or {}
  local parts = {}
  for _, chunk in ipairs(chunks) do
    parts[#parts + 1] = chunk[1]
  end
  return table.concat(parts)
end

--- The footer flattened to plain text, for anything that cannot take chunks.
---@param max_width integer|nil
---@return string|nil
function M.footer_text(max_width)
  local chunks = M.footer(max_width)
  if not chunks then
    return nil
  end
  local parts = {}
  for _, chunk in ipairs(chunks) do
    parts[#parts + 1] = chunk[1]
  end
  return table.concat(parts)
end

--- `zz` centres the anchor in the whole window, which puts it off-centre in the
--- part of the window you can still see. Scroll so it sits in the middle of the
--- code the float is *not* covering, giving you as much context on both sides of
--- the step as the space allows.
local function centre_beside_float(code_win, loc, geo)
  local win_top = vim.fn.win_screenpos(code_win)[1]
  local win_bottom = win_top + vim.api.nvim_win_get_height(code_win) - 1
  local float_top, float_bottom = geo.row, geo.row + geo.height + 1

  local first, last
  if float_top <= win_top then
    first, last = math.max(win_top, float_bottom + 1), win_bottom
  else
    first, last = win_top, math.min(win_bottom, float_top - 1)
  end

  local visible = last - first + 1
  if visible < 3 then
    return
  end
  local offset = (first - win_top) + math.floor(visible / 2)
  local topline = math.max(1, loc.line - offset)
  pcall(vim.api.nvim_win_call, code_win, function()
    vim.fn.winrestview { topline = topline }
  end)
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
  local geo = geometry(float.code_win, float.loc, float.width, float.height, float.side)
  if not geo then
    M.close_float()
    return
  end
  geo.title = float.title
  geo.title_pos = 'left'
  geo.border = config().ui.border
  geo.footer = M.footer(geo.width or float.width)
  geo.footer_pos = geo.footer and 'right' or nil
  pcall(vim.api.nvim_win_set_config, float.win, geo)
end

---@class tour.FloatOpts
---@field title string
---@field body string
---@field code_win integer
---@field loc tour.Location
---@field broken string|nil
---@field map { file: string, current: boolean }[]|nil  the stage's parts, one entry each
---@field diagram (fun(max_width: integer): tour.DiagramRender)|nil  draws the step's diagram at a width

--- Show the step's prose next to (never on top of) the code.
---@param opts tour.FloatOpts
function M.open_float(opts)
  M.close_float()
  local cfg = config().ui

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

  if opts.map then
    body = body .. '\n\n' .. M.stage_map_text(opts.map)
  end

  local drawn, dlines, dmarks
  if opts.diagram then
    drawn = opts.diagram(math.max(20, vim.o.columns - 8))
    width = math.max(width, math.min(drawn.width, vim.o.columns - 4))
  end

  local lines = M.wrap(body, width)
  local diagram_from = #lines
  if drawn then
    dlines, dmarks = require('tour.inline').diagram_text(drawn, width)
    vim.list_extend(lines, dlines)
  end
  local max_height = math.floor((vim.o.lines - vim.o.cmdheight) * cfg.max_height)
  local height = math.max(1, math.min(#lines, max_height))

  local geo, side = geometry(opts.code_win, opts.loc, width, height)
  if not geo then
    return
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].filetype = 'markdown'
  for _, m in ipairs(dmarks or {}) do
    pcall(vim.api.nvim_buf_set_extmark, buf, M.ns, diagram_from + m.row, m.from, { end_col = m.to, hl_group = m.hl })
  end

  geo.style = 'minimal'
  geo.border = cfg.border
  -- A plain string takes `FloatTitle` wholesale; chunks are the only way to give
  -- the drift badge its own colour without recolouring the title with it.
  local drift = M.drift(opts.loc)
  geo.title = drift and { { opts.title, 'TourTitle' }, { drift.label .. ' ', drift.hl } } or opts.title
  geo.title_pos = 'left'
  geo.footer = M.footer(width)
  geo.footer_pos = geo.footer and 'right' or nil
  geo.noautocmd = true
  -- Focusable so `<C-w>w` can reach it to scroll long prose, but we never move
  -- the cursor there ourselves -- the point is to keep editing uninterrupted.
  geo.focusable = true

  local win = vim.api.nvim_open_win(buf, false, geo)
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].conceallevel = 2
  vim.wo[win].concealcursor = 'nvic'
  vim.wo[win].winhighlight =
    'Normal:TourFloat,FloatBorder:TourFloatBorder,FloatTitle:TourTitle,FloatFooter:TourFooter'

  float = {
    win = win,
    buf = buf,
    code_win = opts.code_win,
    loc = opts.loc,
    width = width,
    height = geo.height,
    title = opts.title,
    side = side,
    diagram = drawn,
  }

  if cfg.position ~= 'cursor' then
    centre_beside_float(opts.code_win, opts.loc, geo)
  end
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

----------------------------------------------------------------------
-- The prose window
----------------------------------------------------------------------

--- Open the step's description as a real, focusable buffer.
---
--- Inline prose is `virt_lines`: there is no buffer position inside it, so no
--- cursor can enter it and `gf` has nothing to sit on. This is the escape
--- hatch -- the same markdown as actual text, in a window you can search, yank
--- from, and `gf` out of. 'path' is set to the repo root so that repo-relative
--- paths in the prose resolve.
---
---@param opts { title: string, body: string, root: string, on_follow: fun(target: string), diagram: tour.DiagramRender|nil, on_node: fun(node: table)|nil }
---@return integer|nil win
function M.open_prose_window(opts)
  local cfg = config().ui
  local lines = vim.split(opts.body, '\n', { plain = true })

  -- The diagram as real text, so the cursor can land on a node. `spots` are
  -- where each node sits in the buffer, for following and for Tab.
  local drawn = opts.diagram
  local spots = {}
  local dmarks, dfrom = {}, #lines
  if drawn and #drawn.rows > 0 then
    local width = (M.block_geometry() or {}).width or math.max(drawn.width, cfg.width)
    local dlines, marks, offset = require('tour.inline').diagram_text(drawn, math.max(width, drawn.width))
    vim.list_extend(lines, dlines)
    dmarks = marks
    for _, h in ipairs(drawn.hits) do
      spots[#spots + 1] = {
        node = h.node,
        top = dfrom + 1 + h.row, -- 0-indexed buffer row; +1 for the blank separator
        height = h.height,
        col = offset + h.col, -- display column
        width = h.width,
        -- Where Tab puts the cursor: on the label, not the border.
        land_row = dfrom + 1 + h.row + math.floor(h.height / 2),
        land_col = offset + h.col + (h.height > 1 and 2 or 0),
      }
    end
    table.sort(spots, function(a, b)
      if a.land_row ~= b.land_row then
        return a.land_row < b.land_row
      end
      return a.land_col < b.land_col
    end)
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = 'markdown'
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].buftype = 'nofile'
  pcall(function()
    vim.bo[buf].path = opts.root .. ',' .. opts.root .. '/**'
  end)
  for _, m in ipairs(dmarks) do
    pcall(vim.api.nvim_buf_set_extmark, buf, M.ns, dfrom + m.row, m.from, { end_col = m.to, hl_group = m.hl })
  end

  -- Land exactly on the inline block when there is one, so this reads as
  -- stepping *into* the prose rather than opening something else somewhere else.
  local geo = M.block_geometry()
  if not geo then
    local width = math.max(40, math.min(cfg.width + 10, vim.o.columns - 8))
    local height = math.max(5, math.min(#lines + 2, math.floor(vim.o.lines * 0.6)))
    geo = {
      relative = 'editor',
      row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
      col = math.max(0, math.floor((vim.o.columns - width) / 2)),
      width = width,
      height = height,
    }
  end

  local win = vim.api.nvim_open_win(buf, true, {
    relative = geo.relative,
    row = geo.row,
    col = geo.col,
    width = geo.width,
    height = geo.height,
    style = 'minimal',
    border = type(cfg.border) == 'string' and cfg.border or 'rounded',
    title = ' ' .. vim.trim(opts.title) .. ' ',
    title_pos = 'left',
    footer = #spots > 0 and ' Tab node   Enter / gf follow   q close ' or ' Enter / gf follow   q close ',
    footer_pos = 'right',
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].conceallevel = 2
  vim.wo[win].winhighlight = 'Normal:TourFloat,FloatBorder:TourFloatBorder,FloatTitle:TourTitle,FloatFooter:TourFooter'

  M.suspend_block()

  local function close()
    M.resume_block()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  -- However you leave the window -- `q`, `<C-w>w`, `:q` -- the block has to
  -- come back, or you are left staring at the hole it was sitting in.
  vim.api.nvim_create_autocmd('WinClosed', {
    once = true,
    pattern = tostring(win),
    callback = function()
      vim.schedule(M.resume_block)
    end,
  })
  vim.api.nvim_create_autocmd('WinLeave', {
    once = true,
    buffer = buf,
    callback = function()
      vim.schedule(close)
    end,
  })

  for _, lhs in ipairs { 'q', '<Esc>' } do
    vim.keymap.set('n', lhs, close, { buffer = buf, nowait = true, desc = 'tour: close prose window' })
  end

  -- Both `<CR>` and `gf` follow whatever is under the cursor. Plain `gf` is not
  -- enough on its own: on `[the parser](path.lua)` it grabs `<cfile>`, which is
  -- the word `the`, not the target.
  --- The diagram node under the cursor, if it is on one.
  local function spot_under_cursor()
    local cursor = vim.api.nvim_win_get_cursor(win)
    local row = cursor[1] - 1
    local vcol = vim.api.nvim_win_call(win, function()
      return vim.fn.virtcol '.' - 1
    end)
    for _, sp in ipairs(spots) do
      if row >= sp.top and row < sp.top + sp.height and vcol >= sp.col and vcol < sp.col + sp.width then
        return sp
      end
    end
  end

  local function follow_under_cursor()
    local spot = spot_under_cursor()
    if spot then
      if not require('tour.diagram').is_linked(spot.node) then
        return vim.notify('[tour] this node is a label; it does not link anywhere', vim.log.levels.INFO)
      end
      close()
      return opts.on_node(spot.node)
    end
    local cursor = vim.api.nvim_win_get_cursor(win)
    local line = vim.api.nvim_buf_get_lines(buf, cursor[1] - 1, cursor[1], false)[1] or ''
    local target = require('tour.inline').link_at(line, cursor[2])

    if not target then
      -- Not inside a link: fall back to the bare path under the cursor.
      local cfile = vim.fn.expand '<cfile>'
      if cfile ~= '' and vim.uv.fs_stat(opts.root .. '/' .. cfile) then
        target = cfile
      end
    end

    if not target then
      return vim.notify('[tour] nothing to follow under the cursor', vim.log.levels.INFO)
    end
    close()
    opts.on_follow(target)
  end

  for _, lhs in ipairs { '<CR>', 'gf', 'gx' } do
    vim.keymap.set('n', lhs, follow_under_cursor, {
      buffer = buf,
      nowait = true,
      desc = 'tour: follow the link or path under the cursor',
    })
  end

  -- Tab / S-Tab walk the diagram's nodes in reading order, wrapping round.
  if #spots > 0 then
    local function jump(step)
      local cur = spot_under_cursor()
      local index = 0
      for i, sp in ipairs(spots) do
        if sp == cur then
          index = i
        end
      end
      if index == 0 and step < 0 then
        index = 1
      end
      local sp = spots[((index - 1 + step) % #spots) + 1]
      local byte = vim.fn.virtcol2col(win, sp.land_row + 1, sp.land_col + 1)
      pcall(vim.api.nvim_win_set_cursor, win, { sp.land_row + 1, math.max(0, byte - 1) })
    end
    vim.keymap.set('n', '<Tab>', function()
      jump(1)
    end, { buffer = buf, nowait = true, desc = 'tour: next diagram node' })
    vim.keymap.set('n', '<S-Tab>', function()
      jump(-1)
    end, { buffer = buf, nowait = true, desc = 'tour: previous diagram node' })
  end

  return win
end

----------------------------------------------------------------------
-- Inline prose (virt_lines)
----------------------------------------------------------------------

--- Buffer and extmark id of the inline block, so it can be dismissed on its own.
---@type { buf: integer?, id: integer? }
local block = {}

function M.inline_is_open()
  return block.id ~= nil and block.buf ~= nil and vim.api.nvim_buf_is_valid(block.buf)
end

--- Buffer currently holding the inline block, if any.
function M.block_buf()
  return block.buf
end

--- Screen geometry of the inline block, in `nvim_open_win` terms, so a window
--- can be placed exactly on top of it.
---@return table|nil
function M.block_geometry()
  if not M.inline_is_open() or not (block.win and vim.api.nvim_win_is_valid(block.win)) then
    return nil
  end
  local anchor_row = screen_row(block.win, block.line)
  if anchor_row == 0 then
    return nil -- the block has been scrolled off; nothing to land on
  end
  local info = vim.fn.getwininfo(block.win)[1]
  -- Origin of the block's *outer* box -- the top-left border glyph -- in 0-based
  -- editor coordinates. `nvim_open_win` places a bordered window by its outer
  -- box too, so these go straight through; adding one for the border is the
  -- off-by-one that drew the title twice, a row down and a column right.
  --
  -- Below the anchor the block starts on the screen row after it: 1-based
  -- anchor_row + 1 == 0-based anchor_row. Above it the block ends on the row
  -- before, so back up over all of its rows, borders included.
  local row = anchor_row
  if block.above then
    row = anchor_row - (block.height + 2) - 1
    if row < 0 then
      return nil -- the top of the block is off the top of the screen
    end
  end
  return {
    relative = 'editor',
    row = row,
    col = vim.fn.win_screenpos(block.win)[2] - 1 + info.textoff + block.indent,
    width = block.width,
    height = math.max(1, block.height),
  }
end

--- Blank the inline block without removing it.
---
--- The prose window lands on top of the block, so the block must not also draw
--- itself underneath. Deleting the extmark is not an option: the virtual rows
--- would vanish and every line below would jump up, collapsing the hole the
--- window is sitting in. Replacing the content with empty rows keeps the space
--- reserved and the layout still.
function M.suspend_block()
  if not M.inline_is_open() or block.suspended then
    return
  end
  local pos = vim.api.nvim_buf_get_extmark_by_id(block.buf, M.ns, block.id, {})
  if not pos or not pos[1] then
    return
  end
  block.suspended = block.lines
  local blanks = {}
  for i = 1, #block.lines do
    blanks[i] = {}
  end
  pcall(vim.api.nvim_buf_set_extmark, block.buf, M.ns, pos[1], 0, {
    id = block.id,
    virt_lines = blanks,
    virt_lines_above = block.above,
    priority = 120,
  })
end

--- Put the block's content back after the prose window closes.
function M.resume_block()
  if not block.suspended or not M.inline_is_open() then
    block.suspended = nil
    return
  end
  local pos = vim.api.nvim_buf_get_extmark_by_id(block.buf, M.ns, block.id, {})
  if pos and pos[1] then
    pcall(vim.api.nvim_buf_set_extmark, block.buf, M.ns, pos[1], 0, {
      id = block.id,
      virt_lines = block.suspended,
      virt_lines_above = block.above,
      priority = 120,
    })
  end
  block.suspended = nil
end

--- Drop the bookkeeping without deleting the extmark -- for when the whole
--- namespace has already been cleared out from under it.
function M.forget_block()
  block = {}
end

function M.close_inline()
  if M.inline_is_open() then
    pcall(vim.api.nvim_buf_del_extmark, block.buf, M.ns, block.id)
  end
  block = {}
end

--- Is the block currently blanked for a prose window?
function M.block_suspended()
  return block.suspended ~= nil
end

--- Attach the step's prose to the anchored line as virtual lines, pushing the
--- code out of its way rather than covering it.
---@param opts tour.FloatOpts
local function open_inline(opts)
  M.close_inline()
  local cfg = config().ui
  local bufnr = vim.api.nvim_win_get_buf(opts.code_win)

  local body = opts.broken and (('> ' .. opts.broken) .. '\n\n---\n\n' .. opts.body) or opts.body

  -- Sit under the anchored code rather than hard against the gutter, but do not
  -- indent so far that the prose is squeezed.
  local win_width = vim.api.nvim_win_get_width(opts.code_win) - vim.fn.getwininfo(opts.code_win)[1].textoff
  local indent_w = math.min(opts.loc.col, math.max(0, math.floor(win_width / 4)))

  local width = cfg.width
  if width <= 1 then
    width = math.floor(vim.o.columns * width)
  end
  width = math.max(20, math.min(width, win_width - indent_w - 4))

  -- A picture cannot be wrapped the way prose can, so the card widens to fit
  -- it -- up to the whole window, giving up the indent before the picture.
  local drawn
  if opts.diagram then
    local room = math.max(20, win_width - 4)
    drawn = opts.diagram(room)
    if drawn.width > width then
      width = math.min(room, drawn.width)
      indent_w = math.max(0, math.min(indent_w, win_width - 4 - width))
    end
  end

  local lines = require('tour.inline').build {
    title = opts.title,
    body = body,
    footer = M.footer(width),
    map = opts.map and M.stage_map(opts.map, width) or nil,
    width = width,
    indent = string.rep(' ', indent_w),
    border = type(cfg.border) == 'string' and cfg.border or 'rounded',
    style = cfg.style,
    highlight_code = cfg.highlight_code,
    drift = M.drift(opts.loc),
    diagram = drawn,
  }

  -- Above the anchor's first line, or below its last: either way the block hangs
  -- off the end of the anchored range rather than through the middle of it.
  -- Line 1 included: virtual lines above the first buffer line render since
  -- Neovim 0.11, they just start hidden until `topfill` scrolls them in.
  local above = cfg.inline_side ~= 'below'
  local anchor_line = above and opts.loc.line or opts.loc.end_line
  local row = math.min(anchor_line, vim.api.nvim_buf_line_count(bufnr)) - 1
  local ok, id = pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, row, 0, {
    virt_lines = lines,
    virt_lines_above = above,
    priority = 120,
  })
  if ok then
    block = {
      buf = bufnr,
      id = id,
      win = opts.code_win,
      line = anchor_line,
      above = above,
      indent = indent_w,
      width = width,
      height = #lines - 2, -- body rows, excluding the two borders
      lines = lines,
      diagram = drawn,
    }
    -- Make sure the whole block fits on screen. Centring the anchor is not
    -- enough on its own: a tall block runs off the bottom below the anchor, and
    -- off the top above it.
    local rows = #lines
    local win_height = vim.api.nvim_win_get_height(opts.code_win)
    pcall(vim.api.nvim_win_call, opts.code_win, function()
      local top = vim.fn.line 'w0'
      if rows + 3 < win_height then
        top = opts.loc.line - math.max(2, math.floor((win_height - rows - 1) / 2))
        if above then
          -- The block draws in the rows before the anchor, so the anchor sits
          -- `rows` lines further down the screen than its line number suggests;
          -- the top line has to be late enough to leave room for all of them.
          top = math.max(top, opts.loc.line + rows + 1 - win_height)
        end
      end
      -- Even when the block cannot fit, the anchor must not be the window's
      -- first line: the rows the block wants are the ones before it, and a line
      -- at the top of the window has none.
      if above then
        top = math.min(top, opts.loc.line - 1)
      end
      -- A block above line 1 sits before the topline itself; those rows only
      -- appear as filler, scrolled in via `topfill`.
      local topfill = 0
      if above and opts.loc.line == 1 then
        topfill = math.min(rows, win_height - 1)
      end
      vim.fn.winrestview { topline = math.max(1, top), topfill = topfill }
    end)
  end
end

--- Redraw only the footer of whatever prose is showing, so a stateful hint
--- (the focus toggle) can change without replaying the step -- replaying would
--- re-centre the window, which is a lot of movement for one glyph.
function M.refresh_footer()
  if M.float_is_open() then
    return M.reposition()
  end
  if not M.inline_is_open() then
    return
  end
  local cfg = config().ui
  block.lines[#block.lines] = require('tour.inline').footer_line {
    footer = M.footer(block.width),
    width = block.width,
    indent = string.rep(' ', block.indent),
    border = type(cfg.border) == 'string' and cfg.border or 'rounded',
    style = cfg.style,
  }
  if block.suspended then
    -- A prose window is sitting on the blanked block; the new footer will be
    -- drawn when it closes and the content comes back.
    block.suspended = block.lines
    return
  end
  local pos = vim.api.nvim_buf_get_extmark_by_id(block.buf, M.ns, block.id, {})
  if pos and pos[1] then
    pcall(vim.api.nvim_buf_set_extmark, block.buf, M.ns, pos[1], 0, {
      id = block.id,
      virt_lines = block.lines,
      virt_lines_above = block.above,
      priority = 120,
    })
  end
end

----------------------------------------------------------------------
-- Dimming (experimental)
----------------------------------------------------------------------

-- The two extmarks painting the buffer outside the step's scope, so the code
-- the step is about is the only code at full colour.
---@type { buf: integer?, ids: integer[] }
local dim = { ids = {} }

function M.dim_is_on()
  return dim.buf ~= nil and vim.api.nvim_buf_is_valid(dim.buf)
end

function M.clear_dim()
  if M.dim_is_on() then
    for _, id in ipairs(dim.ids) do
      pcall(vim.api.nvim_buf_del_extmark, dim.buf, M.ns, id)
    end
  end
  dim = { ids = {} }
end

--- Drop the bookkeeping when the namespace has been cleared out from under it.
function M.forget_dim(bufnr)
  if dim.buf == bufnr then
    dim = { ids = {} }
  end
end

--- Dim every line outside `ranges` (each `{from, to}`, 1-indexed, inclusive).
---
--- Several ranges rather than one because a stage's parts each bring a scope,
--- and the stage -- not the part -- is the thing being read: all of them stay
--- lit, and only the code between and around them drops back.
---
--- Fg-only highlights at a priority above Treesitter and semantic tokens, so
--- the surrounding code falls to a single quiet colour and the lit ranges read
--- as the only thing at full colour. Fg-only, because painting a background
--- over most of the buffer is a wall, not a wash.
---@param bufnr integer
---@param ranges [integer, integer][]
function M.apply_dim(bufnr, ranges)
  M.clear_dim()
  local last = vim.api.nvim_buf_line_count(bufnr)
  dim.buf = bufnr

  -- Sort and merge, so overlapping scopes cannot dim each other's insides.
  local lit = {}
  for _, r in ipairs(ranges) do
    lit[#lit + 1] = { math.max(1, r[1]), math.min(r[2], last) }
  end
  table.sort(lit, function(a, b)
    return a[1] < b[1]
  end)
  local merged = {}
  for _, r in ipairs(lit) do
    local open = merged[#merged]
    if open and r[1] <= open[2] + 1 then
      open[2] = math.max(open[2], r[2])
    else
      merged[#merged + 1] = r
    end
  end

  local function wash(start_row, end_row)
    -- end_col 0 on the row *after* the region: full lines, nothing partial.
    local ok, id = pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, start_row, 0, {
      end_row = end_row,
      end_col = 0,
      hl_group = 'TourDim',
      priority = 200,
      strict = false,
    })
    if ok then
      dim.ids[#dim.ids + 1] = id
    end
  end

  local at = 1 -- first still-undimmed line
  for _, r in ipairs(merged) do
    if r[1] > at then
      wash(at - 1, r[1] - 1)
    end
    at = r[2] + 1
  end
  if at <= last then
    wash(at - 1, last)
  end
end

----------------------------------------------------------------------
-- Term links (experimental)
----------------------------------------------------------------------

-- The extmarks underlining the prose's terms in the code, cleared with the
-- prose: they are the prose's fingers, not the buffer's own decoration.
---@type { buf: integer?, ids: integer[] }
local terms = { ids = {} }

function M.clear_terms()
  if terms.buf and vim.api.nvim_buf_is_valid(terms.buf) then
    for _, id in ipairs(terms.ids) do
      pcall(vim.api.nvim_buf_del_extmark, terms.buf, M.ns, id)
    end
  end
  terms = { ids = {} }
end

--- Drop the bookkeeping when the namespace has been cleared out from under it.
function M.forget_terms(bufnr)
  if terms.buf == bufnr then
    terms = { ids = {} }
  end
end

--- Underline every occurrence the resolver found.
---@param bufnr integer
---@param ranges { line: integer, col: integer, end_col: integer }[]
function M.apply_terms(bufnr, ranges)
  M.clear_terms()
  terms.buf = bufnr
  for _, r in ipairs(ranges) do
    local ok, id = pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, r.line - 1, r.col, {
      end_row = r.line - 1,
      end_col = r.end_col,
      hl_group = 'TourTerm',
      hl_mode = 'combine',
      priority = 205,
      strict = false,
    })
    if ok then
      terms.ids[#terms.ids + 1] = id
    end
  end
end

----------------------------------------------------------------------
-- Margin notes
----------------------------------------------------------------------

-- The step's short remarks, at the end of the lines they are about. Cleared
-- with the prose, like the term links: they are the step's voice, not the
-- buffer's own decoration.
---@type { buf: integer?, ids: integer[] }
local notes = { ids = {} }

function M.clear_notes()
  if notes.buf and vim.api.nvim_buf_is_valid(notes.buf) then
    for _, id in ipairs(notes.ids) do
      pcall(vim.api.nvim_buf_del_extmark, notes.buf, M.ns, id)
    end
  end
  notes = { ids = {} }
end

--- Drop the bookkeeping when the namespace has been cleared out from under it.
function M.forget_notes(bufnr)
  if notes.buf == bufnr then
    notes = { ids = {} }
  end
end

--- Pin each remark to the end of its resolved line.
---@param bufnr integer
---@param items { line: integer, note: string }[]
function M.apply_notes(bufnr, items)
  M.clear_notes()
  notes.buf = bufnr
  local last = vim.api.nvim_buf_line_count(bufnr)
  for _, item in ipairs(items) do
    local ok, id = pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, math.min(item.line, last) - 1, 0, {
      virt_text = { { '  ◂ ' .. item.note, 'TourNote' } },
      virt_text_pos = 'eol',
      hl_mode = 'combine',
      priority = 120,
      strict = false,
    })
    if ok then
      notes.ids[#notes.ids + 1] = id
    end
  end
end

----------------------------------------------------------------------
-- The diff (review tours)
----------------------------------------------------------------------

-- A review tour draws its change into the code you are reading, the way a
-- unified diff would but without leaving the file: the lines this side of the
-- change has are washed in its colour, the lines only the other side has hang
-- between them as virtual lines, and where one line became another the part
-- that changed is picked out on both.
---@type { buf: integer?, ids: integer[] }
local diffmarks = { ids = {} }

function M.clear_diff()
  if diffmarks.buf and vim.api.nvim_buf_is_valid(diffmarks.buf) then
    for _, id in ipairs(diffmarks.ids) do
      pcall(vim.api.nvim_buf_del_extmark, diffmarks.buf, M.ns, id)
    end
  end
  diffmarks = { ids = {} }
end

function M.forget_diff(bufnr)
  if diffmarks.buf == bufnr then
    diffmarks = { ids = {} }
  end
end

--- Byte lengths of the common prefix and suffix of two lines, never splitting
--- a UTF-8 character.
---@return integer prefix, integer suffix
function M.common_ends(a, b)
  local n = math.min(#a, #b)
  local p = 0
  while p < n and a:byte(p + 1) == b:byte(p + 1) do
    p = p + 1
  end
  local function continuation(s, i)
    local byte = s:byte(i)
    return byte and byte >= 0x80 and byte < 0xC0
  end
  while p > 0 and (continuation(a, p + 1) or continuation(b, p + 1)) do
    p = p - 1
  end
  local q = 0
  while q < n - p and a:byte(#a - q) == b:byte(#b - q) do
    q = q + 1
  end
  while q > 0 and (continuation(a, #a - q + 1) or continuation(b, #b - q + 1)) do
    q = q - 1
  end
  return p, q
end

--- Text as it displays from display column `col`: tabs expanded.
---@return string text, integer col  the column after it
local function expand(text, col, tabstop)
  local out = {}
  for ch in text:gmatch '[%z\1-\127\194-\244][\128-\191]*' do
    if ch == '\t' then
      local n = tabstop - col % tabstop
      out[#out + 1] = string.rep(' ', n)
      col = col + n
    else
      out[#out + 1] = ch
      col = col + vim.api.nvim_strwidth(ch)
    end
  end
  return table.concat(out), col
end

--- One line of the other side, as a virtual line: washed to `width`, with the
--- changed part picked out when it has a partner line on this side.
local function ghost(line, partner, width, tabstop, hl, text_hl)
  local parts
  if partner then
    local p, q = M.common_ends(line, partner)
    if p + q > 0 and p + q < #line then
      parts = { { line:sub(1, p), hl }, { line:sub(p + 1, #line - q), text_hl }, { line:sub(#line - q + 1), hl } }
    end
  end
  parts = parts or { { line, hl } }
  local chunks, col = {}, 0
  for _, part in ipairs(parts) do
    local text
    text, col = expand(part[1], col, tabstop)
    if text ~= '' then
      chunks[#chunks + 1] = { text, part[2] }
    end
  end
  if col < width then
    chunks[#chunks + 1] = { string.rep(' ', width - col), hl }
  end
  return chunks
end

--- How many lines of the other side to hang at one place before folding the
--- rest into a count. Enough for any change you would read line by line.
M.diff_ghost_max = 60

--- Draw a file's diff into the buffer showing one side of it.
---@param bufnr integer
---@param fd tour.FileDiff
---@param side 'old'|'new'  the side this buffer holds
---@param width integer     the window's text width, for washing whole lines
function M.apply_diff(bufnr, fd, side, width)
  M.clear_diff()
  diffmarks.buf = bufnr
  local other = side == 'new' and 'old' or 'new'
  local here_lines, there_lines = fd[side], fd[other]
  local hl, text_hl, sign_hl, there_hl, there_text_hl
  if side == 'new' then
    hl, text_hl, sign_hl = 'TourDiffAdd', 'TourDiffAddText', 'TourDiffAddSign'
    there_hl, there_text_hl = 'TourDiffDelete', 'TourDiffDeleteText'
  else
    hl, text_hl, sign_hl = 'TourDiffDelete', 'TourDiffDeleteText', 'TourDiffDeleteSign'
    there_hl, there_text_hl = 'TourDiffAdd', 'TourDiffAddText'
  end
  local tabstop = vim.bo[bufnr].tabstop
  local last = vim.api.nvim_buf_line_count(bufnr)

  local function mark(row, col, opts)
    if row < 0 or row >= last then
      return
    end
    opts.strict = false
    local ok, id = pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, row, col, opts)
    if ok then
      diffmarks.ids[#diffmarks.ids + 1] = id
    end
  end

  for _, h in ipairs(fd.hunks) do
    local hs, hc = h[side .. '_start'], h[side .. '_count']
    local ts, tc = h[other .. '_start'], h[other .. '_count']
    local paired = hc == tc

    for k = 0, hc - 1 do
      local line = here_lines[hs + k] or ''
      mark(hs + k - 1, 0, {
        line_hl_group = hl,
        sign_text = side == 'new' and '+' or '-',
        sign_hl_group = sign_hl,
        priority = 90,
      })
      if paired then
        local p, q = M.common_ends(line, there_lines[ts + k] or '')
        if p + q > 0 and p + q < #line then
          mark(hs + k - 1, p, { end_col = #line - q, hl_group = text_hl, priority = 91 })
        end
      end
    end

    if tc > 0 then
      local virt = {}
      for k = 0, math.min(tc, M.diff_ghost_max) - 1 do
        virt[#virt + 1] = ghost(
          there_lines[ts + k] or '',
          paired and (here_lines[hs + k] or '') or nil,
          width,
          tabstop,
          there_hl,
          there_text_hl
        )
      end
      if tc > M.diff_ghost_max then
        virt[#virt + 1] = { { string.format('  … %d more', tc - M.diff_ghost_max), there_hl } }
      end
      -- Where the other side's lines go: before this side's version of them,
      -- or, when this side has none, into the gap the hunk sits in.
      if hc > 0 then
        mark(hs - 1, 0, { virt_lines = virt, virt_lines_above = true, priority = 90 })
      elseif hs == 0 then
        mark(0, 0, { virt_lines = virt, virt_lines_above = true, priority = 90 })
      else
        mark(hs - 1, 0, { virt_lines = virt, priority = 90 })
      end
    end
  end
end

----------------------------------------------------------------------
-- The trail (stages)
----------------------------------------------------------------------

-- The current stage's other parts, collapsed to one quiet line each at their
-- anchors. The full card is where you are; the trail is where the stage has
-- been and where it is going, scattered through the code it is about.
---@type { buf: integer?, ids: integer[] }
local trail = { ids = {} }

function M.clear_trail()
  if trail.buf and vim.api.nvim_buf_is_valid(trail.buf) then
    for _, id in ipairs(trail.ids) do
      pcall(vim.api.nvim_buf_del_extmark, trail.buf, M.ns, id)
    end
  end
  trail = { ids = {} }
end

--- Drop the bookkeeping when the namespace has been cleared out from under it.
function M.forget_trail(bufnr)
  if trail.buf == bufnr then
    trail = { ids = {} }
  end
end

--- A part's prose collapsed to one line: its first sentence, markdown stripped.
---@param body string
---@return string
function M.trail_text(body)
  local first
  for _, line in ipairs(vim.split(body, '\n', { plain = true })) do
    if not line:match '^%s*$' then
      first = line
      break
    end
  end
  if not first then
    return ''
  end
  first = require('tour.inline').strip_links(first)
  first = first:gsub('[`*_]', ''):gsub('^#+%s*', ''):gsub('^>%s*', '')
  first = vim.trim(first:gsub('%s+', ' '))
  -- The first sentence, when one ends early enough to be worth cutting at.
  local sentence = first:match '^(.-%.)%s'
  if sentence and #sentence >= 20 then
    first = sentence
  end
  if vim.fn.strdisplaywidth(first) > 72 then
    first = vim.fn.strcharpart(first, 0, 71) .. '…'
  end
  return first
end

--- Collapse each sibling part to a single line above its anchor.
---@param bufnr integer
---@param items { line: integer, text: string }[]  `text` is the part's full prose
function M.apply_trail(bufnr, items)
  M.clear_trail()
  if #items == 0 then
    return
  end
  trail.buf = bufnr
  local last = vim.api.nvim_buf_line_count(bufnr)
  for _, item in ipairs(items) do
    local row = math.min(item.line, last) - 1
    local indent = (vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ''):match '^%s*' or ''
    local ok, id = pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, row, 0, {
      virt_lines = { { { indent .. '▸ ' .. M.trail_text(item.text), 'TourTrail' } } },
      virt_lines_above = row > 0,
      priority = 110,
      strict = false,
    })
    if ok then
      trail.ids[#trail.ids + 1] = id
    end
  end
end

----------------------------------------------------------------------
-- Mode dispatch
----------------------------------------------------------------------

--- Show a step's prose, in whichever style is configured.
---@param opts tour.FloatOpts
function M.show(opts)
  -- `float` forces the float: Vim's diff mode aligns the two sides by real
  -- lines, and a card made of virtual lines would push one side out of step.
  if config().ui.position == 'inline' and not opts.float then
    M.close_float()
    open_inline(opts)
  else
    M.close_inline()
    M.open_float(opts)
  end
end

--- Hide the prose without ending the tour. The highlight and the one-line
--- summary stay, so you can still see where you are.
function M.dismiss()
  M.close_float()
  M.close_inline()
  M.clear_dim()
  M.clear_terms()
  M.clear_notes()
  M.clear_trail()
  local keys = M.keys_win_open()
  if keys then
    pcall(vim.api.nvim_win_close, keys, true)
  end
end

function M.is_open()
  return M.float_is_open() or M.inline_is_open()
end

--- The diagram as the prose currently shows it, at the width it was drawn.
---@return tour.DiagramRender|nil
function M.current_diagram()
  if M.inline_is_open() then
    return block.diagram
  end
  if M.float_is_open() then
    return float.diagram
  end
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
