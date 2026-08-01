--- Pure JSON -> validated tour.
---
--- Nothing in this module touches the filesystem, the editor, or global state.
--- It takes a string of JSON and gives back either a tour table or a message
--- that names the offending step.
---
---@class tour.Position
---@field line integer  1-indexed
---@field character integer 1-indexed (CodeTour's schema is 1-based on both axes)
---
---@class tour.Selection
---@field start tour.Position
---@field end_ tour.Position
---
---@class tour.Note
---@field text string           the annotated line, quoted verbatim
---@field line integer|nil      1-indexed tie-break, like a step's
---@field note string           one short remark, shown at the end of the line
---
---@class tour.Step
---@field file string           repo-relative
---@field line integer|nil      1-indexed
---@field text string|nil       the anchored line, quoted verbatim
---@field pattern string|nil    JS-flavoured regex
---@field symbol string|nil     definition name, resolved with Treesitter
---@field title string|nil
---@field description string    markdown
---@field selection tour.Selection|nil
---@field notes tour.Note[]|nil margin notes scattered across the step's code
---
---@class tour.Tour
---@field title string
---@field description string|nil
---@field steps tour.Step[]
---@field name string|nil       basename of the .tour file, filled in by the loader
---@field path string|nil       absolute path, filled in by the loader

local M = {}

--- CodeTour step fields we deliberately do not implement. Seeing one is not an
--- error -- the tour stays playable in VS Code, we just ignore the directive --
--- but we collect them so `:checkhealth` can say what got dropped.
local IGNORED_STEP_FIELDS = { 'commands', 'shellCommands', 'view', 'nextTour' }

local function fail(fmt, ...)
  return nil, string.format(fmt, ...)
end

local function is_object(v)
  return type(v) == 'table' and not vim.islist(v)
end

--- vim.json.decode maps JSON null to vim.NIL; treat it as absent.
local function nilify(v)
  if v == vim.NIL then
    return nil
  end
  return v
end

---@return tour.Position|nil, string|nil
local function validate_position(pos, what)
  if not is_object(pos) then
    return fail('%s must be an object with `line` and `character`', what)
  end
  local line, char = nilify(pos.line), nilify(pos.character)
  if type(line) ~= 'number' or line < 1 or line % 1 ~= 0 then
    return fail('%s.line must be a positive integer', what)
  end
  if char ~= nil and (type(char) ~= 'number' or char < 1 or char % 1 ~= 0) then
    return fail('%s.character must be a positive integer', what)
  end
  return { line = line, character = char or 1 }
end

---@return tour.Selection|nil, string|nil
local function validate_selection(sel)
  if not is_object(sel) then
    return fail('`selection` must be an object with `start` and `end`')
  end
  local start, serr = validate_position(sel.start, 'selection.start')
  if not start then
    return nil, serr
  end
  local finish, eerr = validate_position(sel['end'], 'selection.end')
  if not finish then
    return nil, eerr
  end
  return { start = start, end_ = finish }
end

---@return tour.Step|nil, string|nil
local function validate_step(raw, index)
  local function step_fail(fmt, ...)
    return fail('step %d: ' .. fmt, index, ...)
  end

  if not is_object(raw) then
    return step_fail('must be an object')
  end

  local file = nilify(raw.file)
  if file == nil then
    for _, alt in ipairs { 'directory', 'uri' } do
      if nilify(raw[alt]) ~= nil then
        return step_fail('anchored by `%s`, which tour.nvim does not support (use `file`)', alt)
      end
    end
    return step_fail('missing required field `file`')
  end
  if type(file) ~= 'string' or file == '' then
    return step_fail('`file` must be a non-empty string')
  end

  local description = nilify(raw.description)
  if description == nil then
    return step_fail('missing required field `description`')
  end
  if type(description) ~= 'string' then
    return step_fail('`description` must be a string')
  end

  local title = nilify(raw.title)
  if title ~= nil and type(title) ~= 'string' then
    return step_fail('`title` must be a string')
  end

  local line = nilify(raw.line)
  if line ~= nil and (type(line) ~= 'number' or line < 1 or line % 1 ~= 0) then
    return step_fail('`line` must be a positive integer (1-indexed), got %s', vim.inspect(line))
  end

  local pattern = nilify(raw.pattern)
  if pattern ~= nil and (type(pattern) ~= 'string' or pattern == '') then
    return step_fail('`pattern` must be a non-empty string')
  end

  -- A tour.nvim extension, and the anchor to reach for first: the author quotes
  -- the line rather than describing it, so there is no regex to escape and a
  -- line that has since been edited still resolves, with a confidence score.
  -- One line only -- a step wanting a range should quote its most distinctive
  -- line and let `selection` widen it.
  local text = nilify(raw.text)
  if text ~= nil and (type(text) ~= 'string' or text == '') then
    return step_fail('`text` must be a non-empty string')
  end
  if type(text) == 'string' and text:find '\n' then
    return step_fail('`text` must be a single line, without a newline')
  end

  -- A tour.nvim extension. VS Code ignores unknown fields, so a tour using it
  -- still plays there -- it just falls back to whatever other anchor is given.
  local symbol = nilify(raw.symbol)
  if symbol ~= nil and (type(symbol) ~= 'string' or symbol == '') then
    return step_fail('`symbol` must be a non-empty string')
  end

  -- A tour.nvim extension: short remarks pinned to individual lines of the
  -- step's code, each anchored the way a `text` step is -- by quoting the line.
  -- The card carries the narrative; the notes sit on the lines themselves.
  local notes
  local notes_raw = nilify(raw.notes)
  if notes_raw ~= nil then
    if type(notes_raw) ~= 'table' or is_object(notes_raw) then
      return step_fail('`notes` must be an array')
    end
    notes = {}
    for j, n in ipairs(notes_raw) do
      if not is_object(n) then
        return step_fail('notes[%d] must be an object with `text` and `note`', j)
      end
      local ntext = nilify(n.text)
      if type(ntext) ~= 'string' or ntext == '' then
        return step_fail('notes[%d].text must be a non-empty string (the line, quoted verbatim)', j)
      end
      if ntext:find '\n' then
        return step_fail('notes[%d].text must be a single line, without a newline', j)
      end
      local nnote = nilify(n.note)
      if type(nnote) ~= 'string' or nnote == '' then
        return step_fail('notes[%d].note must be a non-empty string', j)
      end
      if nnote:find '\n' then
        return step_fail('notes[%d].note must be a single line -- a longer thought belongs in `description`', j)
      end
      local nline = nilify(n.line)
      if nline ~= nil and (type(nline) ~= 'number' or nline < 1 or nline % 1 ~= 0) then
        return step_fail('notes[%d].line must be a positive integer (1-indexed)', j)
      end
      notes[j] = { text = ntext, note = nnote, line = nline }
    end
    if #notes == 0 then
      notes = nil
    end
  end

  local selection
  local sel_raw = nilify(raw.selection)
  if sel_raw ~= nil then
    local ok, serr = validate_selection(sel_raw)
    if not ok then
      return step_fail('%s', serr)
    end
    selection = ok
  end

  local ignored = {}
  for _, field in ipairs(IGNORED_STEP_FIELDS) do
    if nilify(raw[field]) ~= nil then
      ignored[#ignored + 1] = field
    end
  end

  return {
    file = file,
    line = line,
    text = text,
    pattern = pattern,
    symbol = symbol,
    title = title,
    description = description,
    selection = selection,
    notes = notes,
    ignored = #ignored > 0 and ignored or nil,
  }
end

--- Validate an already-decoded tour table.
---@param raw any
---@return tour.Tour|nil, string|nil
function M.validate(raw)
  if not is_object(raw) then
    return fail('tour must be a JSON object')
  end

  local title = nilify(raw.title)
  if title == nil then
    return fail('missing required field `title`')
  end
  if type(title) ~= 'string' or title == '' then
    return fail('`title` must be a non-empty string')
  end

  local description = nilify(raw.description)
  if description ~= nil and type(description) ~= 'string' then
    return fail('`description` must be a string')
  end

  local steps_raw = nilify(raw.steps)
  if steps_raw == nil then
    return fail('missing required field `steps`')
  end
  if type(steps_raw) ~= 'table' or is_object(steps_raw) then
    return fail('`steps` must be an array')
  end
  if #steps_raw == 0 then
    return fail('tour has no steps')
  end

  local steps = {}
  for i, raw_step in ipairs(steps_raw) do
    local step, serr = validate_step(raw_step, i)
    if not step then
      return nil, serr
    end
    steps[i] = step
  end

  return { title = title, description = description, steps = steps }
end

--- Decode and validate a `.tour` file's contents.
---@param json string
---@return tour.Tour|nil, string|nil
function M.tour(json)
  if type(json) ~= 'string' then
    return fail('expected a string of JSON')
  end
  if json:match '^%s*$' then
    return fail 'file is empty'
  end
  local ok, decoded = pcall(vim.json.decode, json, { luanil = { object = true, array = true } })
  if not ok then
    return fail('invalid JSON: %s', (tostring(decoded):gsub('^.-:%d+:%s*', '')))
  end
  return M.validate(decoded)
end

return M
