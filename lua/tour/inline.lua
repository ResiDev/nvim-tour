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
  { open = '``', close = '``', hl = 'TourCode' },
  { open = '`', close = '`', hl = 'TourCode' },
  { open = '**', close = '**', hl = 'TourBold' },
  { open = '*', close = '*', hl = 'TourItalic' },
}

local function width_of(s)
  return vim.fn.strdisplaywidth(s)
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
          and not content:match '^%s'
          and not content:match '%s$'
          and not content:find(rule.open, 1, true)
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
  local lines, current, used = {}, {}, 0

  local function push()
    if #current > 0 then
      lines[#lines + 1] = current
    end
    current, used = {}, 0
  end

  for _, seg in ipairs(segments) do
    local text, hl = seg[1], seg[2]
    -- Keep the whitespace between words so runs of spaces inside a code span
    -- survive, but never start a wrapped line with a space.
    for word in text:gmatch '%S+' do
      local w = width_of(word)
      local sep = used > 0 and 1 or 0
      if used > 0 and used + sep + w > width then
        push()
        if hang ~= '' then
          current[#current + 1] = { hang, 'TourFloat' }
          used = width_of(hang)
        end
      elseif used > 0 then
        current[#current + 1] = { ' ', 'TourFloat' }
        used = used + 1
      end
      current[#current + 1] = { word, hl }
      used = used + w
    end
  end

  push()
  return lines
end

--- Turn a markdown body into wrapped, highlighted lines.
---@param body string
---@param width integer
---@return table[][]
function M.body_lines(body, width)
  local out = {}
  local in_fence = false

  for _, raw in ipairs(vim.split(body, '\n', { plain = true })) do
    if raw:match '^%s*```' then
      in_fence = not in_fence
      -- The fence markers themselves carry no information here.
    elseif in_fence then
      out[#out + 1] = { { raw:sub(1, width), 'TourCode' } }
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
---@field footer string|nil
---@field width integer   content width, excluding borders and padding
---@field indent string   leading whitespace, to sit under the anchored code
---@field border string

--- Build the `virt_lines` block for a step.
---@param opts tour.InlineOpts
---@return table[][]
function M.build(opts)
  local b = BORDERS[opts.border] or BORDERS.rounded
  local tl, hz, tr, vt, bl, br = b[1], b[2], b[3], b[4], b[5], b[6]
  local width = math.max(20, opts.width)
  local indent = opts.indent or ''
  local bordered = vt ~= ''

  local lines = {}
  local left = bordered and { { indent .. vt .. ' ', 'TourFloatBorder' } } or { { indent, 'TourFloat' } }

  -- Top border, carrying the title.
  local title = ' ' .. vim.trim(opts.title) .. ' '
  local title_w = width_of(title)
  local fill = math.max(0, width + 2 - title_w - 1)
  lines[#lines + 1] = {
    { indent .. tl .. hz, 'TourFloatBorder' },
    { title, 'TourTitle' },
    { string.rep(hz, fill) .. tr, 'TourFloatBorder' },
  }

  for _, chunks in ipairs(M.body_lines(opts.body, width)) do
    local line = vim.deepcopy(left)
    vim.list_extend(line, chunks)
    pad(line, width_of(indent) + (bordered and 2 or 0) + width)
    if bordered then
      line[#line + 1] = { ' ' .. vt, 'TourFloatBorder' }
    end
    lines[#lines + 1] = line
  end

  -- Bottom border, carrying the key hints.
  local hint = opts.footer and (' ' .. vim.trim(opts.footer) .. ' ') or ''
  local hint_w = width_of(hint)
  local lead = math.max(0, width + 2 - hint_w - 1)
  lines[#lines + 1] = {
    { indent .. bl .. string.rep(hz, lead), 'TourFloatBorder' },
    { hint, 'TourFooter' },
    { hz .. br, 'TourFloatBorder' },
  }

  return lines
end

return M
