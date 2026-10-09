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
---@field stage string|nil      opens a new stage titled this; parts follow
---@field diagram table|nil     a diagram drawn in the card, validated by `tour.diagram`
---@field side 'old'|'new'|nil  review tours: which side of the diff the anchor reads
---@field rev string|nil        derived: the revision the anchor reads, nil for the working tree
---@field stage_index integer   derived: which stage this step belongs to
---@field part integer          derived: 1-based position within its stage
---
---@class tour.Stage
---@field title string|nil      nil for a legacy step promoted to its own stage
---@field from integer          index of the stage's first step
---@field to integer            index of its last
---
---@class tour.Tour
---@field title string
---@field description string|nil
---@field steps tour.Step[]
---@field stages tour.Stage[]   derived: grouping of steps into stages
---@field staged boolean        derived: whether any step carried a `stage` field
---@field diff tour.Diff|nil    set for a review tour: the change it explains
---@field overview tour.Overview|nil  the author's zoomed-out view, shown on the map
---
---@class tour.Overview
---@field description string    what the tour is about to tell, and in what order
---@field diagram table|nil     how the stages fit together; nodes may link a `stage`
---
---@class tour.Diff
---@field base string           the revision before the change
---@field head string|nil       the revision after it; nil is the working tree
---@field ignore string[]|nil   globs of changed files the tour need not explain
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

  -- A tour.nvim extension: the step opens a new stage -- one concept, told
  -- across the parts (steps) that follow, until the next step carrying `stage`.
  -- VS Code ignores the field and plays the parts as ordinary steps.
  local stage = nilify(raw.stage)
  if stage ~= nil and (type(stage) ~= 'string' or stage == '') then
    return step_fail('`stage` must be a non-empty string (the stage title)')
  end

  -- A tour.nvim extension: a diagram drawn inside the card, under the prose,
  -- whose nodes are anchored to code the way steps are. VS Code ignores it.
  local diagram
  local diagram_raw = nilify(raw.diagram)
  if diagram_raw ~= nil then
    local derr
    diagram, derr = require('tour.diagram').validate(diagram_raw)
    if not diagram then
      return step_fail('diagram: %s', derr)
    end
  end

  -- A tour.nvim extension, for review tours: which side of the tour's diff the
  -- anchor reads. `new` (the default) is the code after the change, `old` the
  -- code before it -- the only place deleted code can still be pointed at.
  local side = nilify(raw.side)
  if side ~= nil and side ~= 'old' and side ~= 'new' then
    return step_fail('`side` must be "old" or "new", got %s', vim.inspect(side))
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
    stage = stage,
    diagram = diagram,
    side = side,
    ignored = #ignored > 0 and ignored or nil,
  }
end

--- Group the steps into stages, in place.
---
--- A step carrying `stage` opens a group that runs until the next one; a step
--- before any `stage` field is a stage of its own. A tour with no `stage`
--- fields at all therefore degrades to one stage per step -- exactly the old
--- model -- and `staged` records the difference so playback can keep the old
--- step-numbered titles for it.
---@param steps tour.Step[]
---@return tour.Stage[] stages, boolean staged
local function group_stages(steps)
  local stages = {}
  for i, step in ipairs(steps) do
    local open = stages[#stages]
    if step.stage ~= nil or not open then
      stages[#stages + 1] = { title = step.stage, from = i, to = i }
    elseif open.title == nil then
      -- The open group is a promoted solo step; the next untitled step is its
      -- own stage too, not a part of it.
      stages[#stages + 1] = { title = nil, from = i, to = i }
    else
      open.to = i
    end
    local stage = stages[#stages]
    step.stage_index = #stages
    step.part = i - stage.from + 1
  end
  local staged = false
  for _, stage in ipairs(stages) do
    if stage.title ~= nil then
      staged = true
      break
    end
  end
  return stages, staged
end

--- A review tour's `diff`: the change it explains.
---@return tour.Diff|nil, string|nil
local function validate_diff(raw)
  if raw == nil then
    return nil
  end
  if not is_object(raw) then
    return fail('`diff` must be an object: { "base": "<rev>", "head": "<rev>" }')
  end
  local base = nilify(raw.base)
  if type(base) ~= 'string' or base == '' then
    return fail('`diff.base` must be a revision (a commit id, branch or tag)')
  end
  local head = nilify(raw.head)
  if head ~= nil and (type(head) ~= 'string' or head == '') then
    return fail('`diff.head` must be a revision; leave it out for the working tree')
  end
  local ignore = nilify(raw.ignore)
  if ignore ~= nil then
    if type(ignore) ~= 'table' or is_object(ignore) then
      return fail('`diff.ignore` must be an array of globs')
    end
    for j, g in ipairs(ignore) do
      if type(g) ~= 'string' or g == '' then
        return fail('`diff.ignore[%d]` must be a non-empty glob', j)
      end
    end
  end
  return { base = base, head = head, ignore = ignore }
end

local function rev_for(diff, side)
  if side == 'old' then
    return diff.base
  end
  return diff.head
end

--- The tour's `overview`: prose saying what the tour is about to tell, and
--- optionally a diagram of how its stages fit together. A bare string is the
--- prose alone.
---@return tour.Overview|nil, string|nil
local function validate_overview(raw, stages)
  if raw == nil then
    return nil
  end
  if type(raw) == 'string' then
    raw = { description = raw }
  end
  if not is_object(raw) then
    return fail('`overview` must be a string, or an object with `description` and an optional `diagram`')
  end
  local description = nilify(raw.description)
  if type(description) ~= 'string' or description == '' then
    return fail('`overview.description` must be a non-empty string')
  end
  local diagram
  if nilify(raw.diagram) ~= nil then
    local d, derr = require('tour.diagram').validate(raw.diagram)
    if not d then
      return fail('overview: diagram: %s', derr)
    end
    for _, node in ipairs(require('tour.diagram').nodes(d)) do
      if node.stage then
        if not stages[node.stage] then
          return fail('overview: diagram node "%s" links stage %d of %d', node.label, node.stage, #stages)
        end
        node.step = stages[node.stage].from
      end
    end
    diagram = d
  end
  return { description = description, diagram = diagram }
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

  local diff, derr = validate_diff(nilify(raw.diff))
  if derr then
    return nil, derr
  end
  for i, step in ipairs(steps) do
    local sides = step.side and { step.side } or {}
    for _, node in ipairs(step.diagram and require('tour.diagram').nodes(step.diagram) or {}) do
      sides[#sides + 1] = node.side
    end
    if #sides > 0 and not diff then
      return fail('step %d: `side` only means something in a review tour, one with a top-level `diff`', i)
    end
    if diff then
      -- Resolved once here, so everything that reads an anchor -- playback,
      -- check, preview -- reads the same version without knowing about diffs.
      step.rev = rev_for(diff, step.side)
      for _, node in ipairs(step.diagram and require('tour.diagram').nodes(step.diagram) or {}) do
        if node.file then
          node.rev = rev_for(diff, node.side or step.side)
        end
      end
    end
  end

  local stages, staged = group_stages(steps)

  local overview, oerr = validate_overview(nilify(raw.overview), stages)
  if oerr then
    return nil, oerr
  end
  for i, step in ipairs(steps) do
    for _, node in ipairs(step.diagram and require('tour.diagram').nodes(step.diagram) or {}) do
      if node.stage then
        local stage = stages[node.stage]
        if not stage then
          return fail('step %d: diagram node "%s" links stage %d of %d', i, node.label, node.stage, #stages)
        end
        node.step = stage.from
      end
    end
  end

  return {
    title = title,
    description = description,
    steps = steps,
    stages = stages,
    staged = staged,
    diff = diff,
    overview = overview,
  }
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
