--- Rendering a step's prose as virtual lines, so the code flows around it.
---
--- `virt_lines` extmarks insert rows into the buffer's layout without touching
--- its text: the code below the anchor is pushed down, the way an inline image
--- pushes text down in a word processor. Nothing can be covered, and the block
--- scrolls with the buffer for free.
---
--- Everything here is pure -- markdown in, `virt_lines` chunks out -- which is
--- also what makes it testable.

local M = {}

--- Border glyphs: top-left, horizontal, top-right, vertical, bottom-left,
--- bottom-right.
local BORDERS = {
  rounded = { '╭', '─', '╮', '│', '╰', '╯' },
  single = { '┌', '─', '┐', '│', '└', '┘' },
  double = { '╔', '═', '╗', '║', '╚', '╝' },
  solid = { '▛', '▀', '▜', '▌', '▙', '▟' },
  none = { '', '', '', '', '', '' },
}

--- Inline markdown we recognise. Code spans come first so that markup inside
--- backticks is left alone.
local INLINE = {
  -- Sentinels left behind by `strip_links`; not markdown the author typed.
  { open = '\1', close = '\2', hl = 'TourLink', relaxed = true },
  { open = '``', close = '``', hl = 'TourCode' },
  { open = '`', close = '`', hl = 'TourCode' },
  { open = '**', close = '**', hl = 'TourBold' },
  { open = '*', close = '*', hl = 'TourItalic' },
}

--- `[label](target)` -> the label alone, marked as a link. The target is kept
--- out of the prose but recorded, so `gf` on the step can follow it.
---@param line string
---@return string, string[] stripped line, targets in order
function M.strip_links(line)
  local targets = {}
  local out = line:gsub('%[([^%]]*)%]%(([^)]+)%)', function(label, target)
    targets[#targets + 1] = target
    return '\1' .. label .. '\2'
  end)
  return out, targets
end

--- Every `[label](target)` in a body, in reading order.
---@param body string
---@return { label: string, target: string }[]
function M.links(body)
  local out = {}
  for label, target in body:gmatch '%[([^%]]*)%]%(([^)]+)%)' do
    out[#out + 1] = { label = label, target = target }
  end
  return out
end

--- The identifier-shaped code spans of a body, in reading order, deduplicated.
---
--- These are the terms the prose is *about*: anything the author put in
--- backticks that looks like a name rather than a phrase. Fenced code blocks
--- are excluded -- quoting a block is showing code, not naming a term -- and so
--- is anything with spaces, operators or no letters in it.
---@param body string
---@return string[]
function M.code_terms(body)
  local seen, out = {}, {}
  local prose = body:gsub('```.-```', ''):gsub('```.*$', '')
  for term in prose:gmatch '`([^`\n]+)`' do
    -- Names: word characters, dots, colons -- `M.start`, `vim.opt`, `job_id`.
    -- Trailing `()` is how prose says "the function"; the code says it bare.
    term = term:gsub('%(%)$', '')
    if #term >= 2 and term:match '^[%w_][%w_.:]*$' and term:match '%a' and not seen[term] then
      seen[term] = true
      out[#out + 1] = term
    end
  end
  return out
end

--- The link whose `[label](target)` span contains `col` on this line.
---
--- Used by the prose window, where the markdown is real text and the cursor can
--- actually sit on a link.
---@param line string
---@param col integer 0-indexed byte column
---@return string|nil target
function M.link_at(line, col)
  local from = 1
  while true do
    local s, e, _, target = line:find('%[([^%]]*)%]%(([^)]+)%)', from)
    if not s then
      return nil
    end
    if col >= s - 1 and col <= e - 1 then
      return target
    end
    from = e + 1
  end
end

local function width_of(s)
  return vim.fn.strdisplaywidth(s)
end

--- Syntax-highlight a fenced code block with Treesitter.
---
--- `virt_lines` take `{text, highlight}` chunks rather than a buffer, so no
--- highlighter will do this for us: parse the snippet, collect the captures, and
--- run-length encode them back into chunks.
---@param src string
---@param lang string
---@return table[][]|nil one chunk list per line
function M.highlight_code(src, lang)
  lang = vim.treesitter.language.get_lang(lang) or lang
  local ok, parser = pcall(vim.treesitter.get_string_parser, src, lang)
  if not ok or not parser then
    return nil
  end
  local query
  ok, query = pcall(vim.treesitter.query.get, lang, 'highlights')
  if not ok or not query then
    return nil
  end

  local lines = vim.split(src, '\n', { plain = true })
  -- One highlight slot per byte, filled in capture order so that the more
  -- deeply nested (later) capture wins, which is what a highlighter does.
  local marks = {}
  for i, line in ipairs(lines) do
    marks[i] = {}
    for j = 1, #line do
      marks[i][j] = false
    end
  end

  local tree = parser:parse()[1]
  if not tree then
    return nil
  end
  for id, node in query:iter_captures(tree:root(), src, 0, -1) do
    local hl = '@' .. query.captures[id] .. '.' .. lang
    local sr, sc, er, ec = node:range()
    for row = sr, math.min(er, #lines - 1) do
      local from = row == sr and sc + 1 or 1
      local to = row == er and ec or #(lines[row + 1] or '')
      for col = from, to do
        if marks[row + 1] then
          marks[row + 1][col] = hl
        end
      end
    end
  end

  local out = {}
  for i, line in ipairs(lines) do
    local chunks, current, hl = {}, nil, nil
    for col = 1, #line do
      local this = marks[i][col] or 'TourCode'
      if this ~= hl then
        if current then
          chunks[#chunks + 1] = { current, hl }
        end
        current, hl = line:sub(col, col), this
      else
        current = current .. line:sub(col, col)
      end
    end
    if current then
      chunks[#chunks + 1] = { current, hl }
    end
    out[i] = chunks
  end
  return out
end

--- Split one line of markdown into `{text, highlight}` segments, with the
--- markers removed.
---
--- Deliberately conservative: `_underscores_` are not treated as emphasis,
--- because `virt_text` and `snake_case` are far more common in the prose these
--- tours contain than italics are.
---@param line string
---@param base string base highlight for unmarked text
---@return { [1]: string, [2]: string }[]
function M.segments(line, base)
  base = base or 'TourFloat'
  line = M.strip_links(line)
  local out = {}
  local plain = {}

  local function flush()
    if #plain > 0 then
      out[#out + 1] = { table.concat(plain), base }
      plain = {}
    end
  end

  local i, n = 1, #line
  while i <= n do
    local matched = false
    for _, rule in ipairs(INLINE) do
      local olen = #rule.open
      if line:sub(i, i + olen - 1) == rule.open then
        local from = i + olen
        local close = line:find(rule.close, from, true)
        -- `*` only opens emphasis when it hugs its content: `a * b` is maths.
        local content = close and line:sub(from, close - 1) or nil
        local hugs = content
          and content ~= ''
          and (rule.relaxed or (not content:match '^%s' and not content:match '%s$' and not content:find(
            rule.open,
            1,
            true
          )))
        if hugs then
          flush()
          out[#out + 1] = { content, rule.hl }
          i = close + #rule.close
          matched = true
          break
        end
      end
    end
    if not matched then
      plain[#plain + 1] = line:sub(i, i)
      i = i + 1
    end
  end

  flush()
  return out
end

--- Greedy word wrap over highlighted segments.
---@param segments { [1]: string, [2]: string }[]
---@param width integer
---@param hang string indent applied to continuation lines
---@return table[][] one chunk list per output line
function M.wrap_segments(segments, width, hang)
  hang = hang or ''

  -- Flatten to one string with a highlight per byte, then wrap that. Wrapping
  -- each segment separately would break words apart at every highlight
  -- boundary, turning `*not*:` into "not :" -- the markup is invisible to the
  -- reader, so it must be invisible to the line breaker too.
  local parts, hls = {}, {}
  for _, seg in ipairs(segments) do
    parts[#parts + 1] = seg[1]
    for _ = 1, #seg[1] do
      hls[#hls + 1] = seg[2]
    end
  end
  local text = table.concat(parts)
  local hang_w = width_of(hang)

  local ranges, current, pos = {}, nil, 1
  while true do
    local s, e = text:find('%S+', pos)
    if not s then
      break
    end
    if not current then
      current = { from = s, to = e, hang = false }
    else
      local avail = width - (current.hang and hang_w or 0)
      if width_of(text:sub(current.from, e)) <= avail then
        current.to = e
      else
        ranges[#ranges + 1] = current
        current = { from = s, to = e, hang = true }
      end
    end
    pos = e + 1
  end
  if current then
    ranges[#ranges + 1] = current
  end

  local lines = {}
  for _, range in ipairs(ranges) do
    local chunks = {}
    if range.hang and hang ~= '' then
      chunks[1] = { hang, 'TourFloat' }
    end
    local buf, hl = {}, nil
    for i = range.from, range.to do
      local this = hls[i] or 'TourFloat'
      if this ~= hl then
        if #buf > 0 then
          chunks[#chunks + 1] = { table.concat(buf), hl }
        end
        buf, hl = {}, this
      end
      buf[#buf + 1] = text:sub(i, i)
    end
    if #buf > 0 then
      chunks[#chunks + 1] = { table.concat(buf), hl }
    end
    lines[#lines + 1] = chunks
  end

  return lines
end

--- Turn a markdown body into wrapped, highlighted lines.
---@param body string
---@param width integer
---@return table[][]
function M.body_lines(body, width, opts)
  opts = opts or {}
  local out = {}
  local fence_lang, fence = nil, nil

  local function flush_fence()
    local src = table.concat(fence, '\n')
    local highlighted = opts.highlight_code ~= false and fence_lang and fence_lang ~= '' and M.highlight_code(src, fence_lang)
      or nil
    for i, code in ipairs(fence) do
      if highlighted and highlighted[i] then
        out[#out + 1] = highlighted[i]
      else
        out[#out + 1] = { { code, 'TourCode' } }
      end
    end
    fence, fence_lang = nil, nil
  end

  for _, raw in ipairs(vim.split(body, '\n', { plain = true })) do
    if raw:match '^%s*```' then
      if fence then
        flush_fence()
      else
        fence_lang = vim.trim(raw:gsub('^%s*```', ''))
        fence = {}
      end
    elseif fence then
      fence[#fence + 1] = raw:sub(1, width)
    elseif raw:match '^%s*$' then
      out[#out + 1] = {}
    elseif raw:match '^%s*[%-%*%+]%s' or raw:match '^%s*%d+%.%s' then
      -- Continuation lines of a list item line up under the text, not the marker.
      local indent = raw:match '^%s*'
      local marker = raw:match '^%s*([%-%*%+]%s+)' or raw:match '^%s*(%d+%.%s+)'
      local hang = indent .. string.rep(' ', #marker)
      local rest = M.segments(raw:sub(#indent + #marker + 1), 'TourFloat')
      local wrapped = M.wrap_segments(rest, width - #hang, hang)
      for j, chunks in ipairs(wrapped) do
        if j == 1 then
          table.insert(chunks, 1, { indent .. marker, 'TourVirtText' })
        end
        out[#out + 1] = chunks
      end
    elseif raw:match '^%s*#+%s' then
      local text = raw:gsub('^%s*#+%s+', '')
      vim.list_extend(out, M.wrap_segments({ { text, 'TourBold' } }, width, ''))
    elseif raw:match '^%s*>%s?' then
      local text = raw:gsub('^%s*>%s?', '')
      for _, chunks in ipairs(M.wrap_segments(M.segments(text, 'TourBroken'), width - 2, '')) do
        table.insert(chunks, 1, { '▌ ', 'TourBroken' })
        out[#out + 1] = chunks
      end
    elseif raw:match '^%s*%-%-%-+%s*$' then
      out[#out + 1] = { { string.rep('─', width), 'TourFloatBorder' } }
    else
      vim.list_extend(out, M.wrap_segments(M.segments(raw, 'TourFloat'), width, ''))
    end
  end

  if fence then
    flush_fence() -- unterminated fence: render what we have rather than dropping it
  end

  return out
end

local function pad(chunks, width)
  local used = 0
  for _, chunk in ipairs(chunks) do
    used = used + width_of(chunk[1])
  end
  if used < width then
    chunks[#chunks + 1] = { string.rep(' ', width - used), 'TourFloat' }
  end
  return chunks
end

---@class tour.InlineOpts
---@field title string
---@field body string
---@field footer string|[string, string][]|nil
---@field map [string, string][]|nil  stage-map chunks, drawn as the last body row
---@field width integer   content width, excluding borders and padding
---@field indent string   leading whitespace, to sit under the anchored code
---@field border string
---@field drift { label: string, hl: string }|nil  shown beside the title
---@field diagram tour.DiagramRender|nil  drawn under the prose

--- The block's bottom line: the border row carrying the key hints. Split out
--- from `build` so the footer can be redrawn in place when a hint changes
--- state (the focus toggle), without rebuilding the whole block.
---@param opts { footer: string|[string, string][]|nil, width: integer, indent: string|nil, border: string, style: string|nil }
---@return table[]
function M.footer_line(opts)
  local style = opts.style or 'card'
  local b = BORDERS[opts.border] or BORDERS.rounded
  if style == 'rail' then
    b = { '', '', '', '▎', '', '' }
  end
  local hz, vt, bl, br = b[2], b[4], b[5], b[6]
  local width = math.max(20, opts.width)
  local indent = opts.indent or ''

  -- The footer arrives as `{text, highlight}` chunks; a bare string is wrapped
  -- into one, padded the way the chunks come pre-padded.
  local chunks = opts.footer or {}
  if type(chunks) == 'string' then
    local text = vim.trim(chunks)
    chunks = text ~= '' and { { ' ' .. text .. ' ', 'TourFooter' } } or {}
  end
  local hint_w = 0
  for _, chunk in ipairs(chunks) do
    hint_w = hint_w + width_of(chunk[1])
  end

  if style == 'rail' then
    local line = { { indent .. vt .. ' ', 'TourRail' } }
    vim.list_extend(line, vim.deepcopy(chunks))
    return pad(line, width_of(indent) + 2 + width)
  end
  local lead = math.max(0, width + 2 - hint_w - 1)
  local line = { { indent .. bl .. string.rep(hz, lead), 'TourFloatBorder' } }
  vim.list_extend(line, vim.deepcopy(chunks))
  line[#line + 1] = { hz .. br, 'TourFloatBorder' }
  return line
end

--- A diagram's rows as they sit in a card `width` wide: a blank row to part
--- it from the prose, the picture centred, and -- when it had to be drawn
--- simpler than asked -- a quiet line saying so, rather than letting a
--- shortened label pass for the real one.
---@param r tour.DiagramRender
---@param width integer
---@return table[][] rows, integer offset  rows, and the column the picture starts at
function M.diagram_rows(r, width)
  local offset = math.max(0, math.floor((width - r.width) / 2))
  local lead = string.rep(' ', offset)
  local rows = { {} }
  for _, row in ipairs(r.rows) do
    local line = offset > 0 and { { lead, 'TourFloat' } } or {}
    vim.list_extend(line, vim.deepcopy(row))
    rows[#rows + 1] = line
  end
  if r.degraded then
    rows[#rows + 1] = { { lead .. '(' .. r.degraded .. ')', 'TourDiagramHint' } }
  end
  return rows, offset
end

--- The same rows as plain buffer text, for windows that hold real lines (the
--- float, the prose window): the strings, and the highlights as byte ranges.
---@param r tour.DiagramRender
---@param width integer
---@return string[] lines, { row: integer, from: integer, to: integer, hl: string }[] marks, integer offset
function M.diagram_text(r, width)
  local rows, offset = M.diagram_rows(r, width)
  local lines, marks = {}, {}
  for i, chunks in ipairs(rows) do
    local parts, byte = {}, 0
    for _, chunk in ipairs(chunks) do
      parts[#parts + 1] = chunk[1]
      if chunk[2] ~= 'TourFloat' then
        marks[#marks + 1] = { row = i - 1, from = byte, to = byte + #chunk[1], hl = chunk[2] }
      end
      byte = byte + #chunk[1]
    end
    lines[i] = (table.concat(parts):gsub('%s+$', ''))
  end
  return lines, marks, offset
end

--- Build the `virt_lines` block for a step.
---@param opts tour.InlineOpts
---@return table[][]
function M.build(opts)
  local style = opts.style or 'card'
  local b = BORDERS[opts.border] or BORDERS.rounded
  if style == 'rail' then
    b = { '', '', '', '▎', '', '' }
  end
  local tl, hz, tr, vt = b[1], b[2], b[3], b[4]
  local width = math.max(20, opts.width)
  local indent = opts.indent or ''
  local bordered = vt ~= ''
  -- The rail is a single left edge; only a box has a right-hand side.
  local right_edge = bordered and style ~= 'rail'

  local lines = {}
  -- The left edge carries the accent; the rest of the frame stays quiet.
  local left = bordered and { { indent .. vt .. ' ', 'TourRail' } } or { { indent, 'TourFloat' } }

  -- Top border, carrying the title and, when the anchor drifted, how far.
  local drift = opts.drift
  if style == 'rail' then
    local head = pad({
      { indent .. vt .. ' ', 'TourRail' },
      { vim.trim(opts.title), 'TourTitle' },
    }, width_of(indent) + 2 + width)
    if drift then
      table.insert(head, #head, { ' ' .. drift.label, drift.hl })
    end
    lines[#lines + 1] = head
  else
    local title = ' ' .. vim.trim(opts.title) .. ' '
    local badge = drift and (drift.label .. ' ') or ''
    local fill = math.max(0, width + 2 - width_of(title) - width_of(badge) - 1)
    lines[#lines + 1] = {
      { indent .. tl .. hz, 'TourFloatBorder' },
      { title, 'TourTitle' },
      { badge, drift and drift.hl or 'TourFloatBorder' },
      { string.rep(hz, fill) .. tr, 'TourFloatBorder' },
    }
  end

  for _, chunks in ipairs(M.body_lines(opts.body, width, { highlight_code = opts.highlight_code })) do
    local line = vim.deepcopy(left)
    vim.list_extend(line, chunks)
    if right_edge then
      pad(line, width_of(indent) + 2 + width)
      line[#line + 1] = { ' ' .. vt, 'TourFloatBorder' }
    elseif style ~= 'rail' then
      pad(line, width_of(indent) + width)
    end
    lines[#lines + 1] = line
  end

  -- The diagram, under the prose and centred in the card. Its rows arrive as
  -- chunks already, so they go in as they are: wrapping a picture would
  -- destroy it, which is why the card is widened to fit it instead.
  if opts.diagram and #opts.diagram.rows > 0 then
    local rows = M.diagram_rows(opts.diagram, width)
    for _, row in ipairs(rows) do
      local line = vim.deepcopy(left)
      vim.list_extend(line, row)
      if right_edge then
        pad(line, width_of(indent) + 2 + width)
        line[#line + 1] = { ' ' .. vt, 'TourFloatBorder' }
      elseif style ~= 'rail' then
        pad(line, width_of(indent) + width)
      end
      lines[#lines + 1] = line
    end
  end

  -- The stage map, as one more body row: where this part sits in its stage's
  -- journey, dots for parts and filenames for where they land.
  if opts.map and #opts.map > 0 then
    for _, row in ipairs { {}, vim.deepcopy(opts.map) } do
      local line = vim.deepcopy(left)
      vim.list_extend(line, row)
      if right_edge then
        pad(line, width_of(indent) + 2 + width)
        line[#line + 1] = { ' ' .. vt, 'TourFloatBorder' }
      elseif style ~= 'rail' then
        pad(line, width_of(indent) + width)
      end
      lines[#lines + 1] = line
    end
  end

  -- Bottom border, carrying the key hints.
  lines[#lines + 1] = M.footer_line(opts)

  return lines
end

return M
