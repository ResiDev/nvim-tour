--- Step -> buffer position. Pure given the file's content.
---
--- The contract that matters: this module never returns a position it is not
--- sure about. If a `pattern` fails to match, it returns an error -- it does not
--- quietly fall back to `line`, because landing on the wrong line with confident
--- prose attached is worse than saying "I lost this one".

local match = require 'tour.match'

local M = {}

---@class tour.Location
---@field line integer       1-indexed
---@field col integer        0-indexed byte column
---@field end_line integer   1-indexed, inclusive
---@field end_col integer    0-indexed byte column, exclusive
---@field via 'text'|'pattern'|'symbol'|'selection'|'line'|'default'
---@field confidence number|nil  `text` anchors only; 1 means exact

-- Characters that keep their regex meaning verbatim in Vim's very-magic mode.
local VIM_PASSTHROUGH = { [')'] = true, ['|'] = true, ['^'] = true, ['$'] = true, ['.'] = true }
-- Characters that mean something in very-magic mode and so must be escaped when
-- the JS source intended them literally.
local VIM_NEEDS_ESCAPE = '[{}%[%]<>=@%%&~/]'

-- JS `\b` is "a boundary between a word character and a non-word character or an
-- edge of the string". Vim's `\<` and `\>` are the two halves of that, but which
-- half applies depends on the *text* at the match position, not on the pattern,
-- so it cannot be decided while translating; and both follow 'iskeyword', which
-- JS's fixed `[0-9A-Za-z_]` does not. Spelling the assertion out with lookaround
-- is exact, position-independent, and independent of the user's options.
--
-- Read as: (not preceded by a word char AND followed by one) OR (preceded by one
-- AND not followed by one). `\B` is the same two clauses with the negations
-- swapped: both sides word, or neither.
--
-- The lookbehinds cost something -- scanning a 3000-line file for a pattern
-- containing `\b` takes ~130ms against ~0.2ms without one -- but that is per
-- whole-file scan, once per step, and exactness is the point of the module.
local WORD_BOUNDARY = [[%(\w@<!\w@=|\w@<=\w@!)]]
local NOT_WORD_BOUNDARY = [[%(\w@<=\w@=|\w@<!\w@!)]]

-- Node types whose `name` field is a definition, across the grammars people
-- actually tour. Matched as substrings, so `function_declaration`,
-- `function_definition` and `local_function` all land.
local DEFINITION_NODES = {
  'function',
  'method',
  'class',
  'struct',
  'interface',
  'enum',
  'module',
  'namespace',
  'type_alias',
  'type_declaration',
  'declaration',
  'definition',
  'assignment',
  'variable',
  'field',
  'constant',
}

--- Whether a Treesitter node type reads like a definition. The markers are
--- substrings, and `function` is also in `function_call` (Lua) -- which has a
--- `name` field of its own, so without the exclusion the first *call* to a
--- function would win over its definition further down the file.
---@param kind string
---@return boolean
local function is_definition_kind(kind)
  if kind:find('call', 1, true) then
    return false
  end
  for _, marker in ipairs(DEFINITION_NODES) do
    if kind:find(marker, 1, true) then
      return true
    end
  end
  return false
end

local CLASS_IN_COLLECTION = {
  d = '0-9',
  w = '0-9A-Za-z_',
  s = ' \t',
}

--- Translate a `[...]` collection. JS and Vim agree on most of it; the shorthand
--- classes are the exception.
---@return string|nil consumed_vim_text, integer|nil next_index, string|nil err
local function translate_collection(js, i)
  local out = { '[' }
  local j = i + 1
  local negated = js:sub(j, j) == '^'
  if negated then
    out[#out + 1] = '^'
    j = j + 1
  end
  -- Where Perl and Vim read a leading `]` as a literal member, JS closes the
  -- collection there: `[]` is the class that matches nothing and `[^]` the one
  -- that matches anything. Following Vim here would silently widen `[]x]` from
  -- "never matches" to "matches ] or x".
  if js:sub(j, j) == ']' then
    if negated then
      return '.', j + 1, nil
    end
    return nil, nil, 'empty character class `[]` matches nothing in JavaScript'
  end
  -- Did the member just emitted expand from a shorthand class? A `-` on either
  -- side of one cannot be a range endpoint in JS -- `[\w-z]` means "word char,
  -- hyphen, or z" -- but the expansion leaves a bare character next to the `-`,
  -- which Vim would happily read as a range. `[\s-z]` became "tab through z",
  -- silently matching most of ASCII.
  local prev_class = false
  local function class_follows(at)
    return js:sub(at, at) == '\\' and CLASS_IN_COLLECTION[js:sub(at + 1, at + 1)] ~= nil
  end

  while j <= #js do
    local c = js:sub(j, j)
    if c == ']' then
      out[#out + 1] = ']'
      return table.concat(out), j + 1, nil
    elseif c == '-' and (prev_class or class_follows(j + 1)) then
      out[#out + 1] = '\\-'
      prev_class = false
      j = j + 1
    elseif c == '\\' then
      local nx = js:sub(j + 1, j + 1)
      prev_class = CLASS_IN_COLLECTION[nx] ~= nil
      if nx == '' then
        return nil, nil, 'trailing backslash inside `[...]`'
      elseif CLASS_IN_COLLECTION[nx] then
        out[#out + 1] = CLASS_IN_COLLECTION[nx]
      elseif nx == 'D' or nx == 'W' or nx == 'S' then
        return nil, nil, string.format('unsupported inside `[...]`: \\%s (negated class)', nx)
      elseif nx == 'n' or nx == 't' or nx == 'r' or nx == 'e' then
        out[#out + 1] = '\\' .. nx
      elseif nx == ']' or nx == '\\' or nx == '^' or nx == '-' then
        out[#out + 1] = '\\' .. nx
      else
        -- `\.` `\/` and friends: the backslash is noise inside a collection.
        out[#out + 1] = nx
      end
      j = j + 2
    else
      out[#out + 1] = c
      prev_class = false
      j = j + 1
    end
  end
  return nil, nil, 'unterminated `[` in pattern'
end

--- Translate a JS-flavoured regex into a Vim very-magic pattern.
---
--- Anything that cannot be translated faithfully is reported rather than
--- approximated, for the same reason we do not fall back to `line`.
---@param js string
---@return string|nil vim_pattern, string|nil err
local function js_to_vim(js)
  if type(js) ~= 'string' or js == '' then
    return nil, 'pattern must be a non-empty string'
  end

  local out = {}
  local i = 1
  local n = #js

  while i <= n do
    local c = js:sub(i, i)

    if c == '\\' then
      local nx = js:sub(i + 1, i + 1)
      if nx == '' then
        return nil, 'trailing backslash in pattern'
      elseif nx:match '[dDwWsS]' or nx == 'n' or nx == 't' or nx == 'r' or nx == 'e' then
        out[#out + 1] = '\\' .. nx
        i = i + 2
      elseif nx == 'b' then
        out[#out + 1] = WORD_BOUNDARY
        i = i + 2
      elseif nx == 'B' then
        out[#out + 1] = NOT_WORD_BOUNDARY
        i = i + 2
      elseif nx:match '%d' then
        return nil, string.format('unsupported: backreference \\%s', nx)
      elseif nx:match '[uxcpPk]' then
        return nil, string.format('unsupported escape: \\%s', nx)
      else
        out[#out + 1] = '\\' .. nx
        i = i + 2
      end
    elseif c == '[' then
      local chunk, next_i, err = translate_collection(js, i)
      if not chunk then
        return nil, err
      end
      out[#out + 1] = chunk
      i = next_i
    elseif c == '(' then
      local head3 = js:sub(i, i + 2)
      if head3 == '(?:' then
        out[#out + 1] = '%('
        i = i + 3
      elseif js:sub(i, i + 1) == '(?' then
        return nil, 'unsupported: lookaround / named group `' .. js:sub(i, i + 2) .. '`'
      else
        out[#out + 1] = '('
        i = i + 1
      end
    elseif c == '*' or c == '+' or c == '?' then
      local lazy = js:sub(i + 1, i + 1) == '?'
      if lazy then
        out[#out + 1] = (c == '*' and '{-}') or (c == '+' and '{-1,}') or '{-0,1}'
        i = i + 2
      else
        out[#out + 1] = c
        i = i + 1
      end
    elseif c == '{' then
      local close = js:find('}', i + 1, true)
      local spec = close and js:sub(i + 1, close - 1) or nil
      -- JS requires the lower bound: `{,3}` is not a quantifier there but three
      -- literal characters, whereas Vim reads it as `{0,3}`.
      if not spec or not spec:match '^%d+,?%d*$' then
        -- Not a quantifier; JS treats a stray `{` as a literal.
        out[#out + 1] = '\\{'
        i = i + 1
      elseif js:sub(close + 1, close + 1) == '?' then
        out[#out + 1] = '{-' .. spec .. '}'
        i = close + 2
      else
        out[#out + 1] = '{' .. spec .. '}'
        i = close + 1
      end
    elseif VIM_PASSTHROUGH[c] then
      out[#out + 1] = c
      i = i + 1
    elseif c:match(VIM_NEEDS_ESCAPE) then
      out[#out + 1] = '\\' .. c
      i = i + 1
    else
      out[#out + 1] = c
      i = i + 1
    end
  end

  return table.concat(out), nil
end

--- Compile a JS-flavoured pattern into a `vim.regex` object.
---@param js string
---@return vim.regex|nil, string|nil
local function compile(js)
  local vimpat, err = js_to_vim(js)
  if not vimpat then
    return nil, err
  end
  -- `\%#=2` pins the NFA engine, `\C` keeps matching case-sensitive regardless
  -- of the user's 'ignorecase', and `\v` is very magic.
  --
  -- The engine choice is not a preference. Left on 'auto', Vim tries the NFA
  -- engine and falls back to the *backtracking* one for any pattern it finds too
  -- complex -- and that one is exponential: `(\b[^.]{2,})+\(` against a
  -- fifty-character line never returns, freezing Neovim on arrival at the step.
  -- The NFA engine answers the same pattern in 15ms, and where it genuinely
  -- cannot cope it gives up and reports no match, which surfaces as a broken
  -- anchor -- the failure this module is built around. Measured at no cost to
  -- ordinary patterns.
  local ok, re = pcall(vim.regex, '\\%#=2\\v\\C' .. vimpat)
  if not ok then
    return nil, string.format('pattern is not translatable to a Vim regex (%s)', vimpat)
  end
  return re, nil
end

--- First line whose content matches. "First match wins" is the documented rule:
--- a tour that means the third occurrence should say so with a more specific
--- pattern, not rely on an index we would have to keep in sync.
---@param js string
---@param lines string[]
---@return tour.Location|nil, string|nil
function M.find_pattern(js, lines)
  local re, err = compile(js)
  if not re then
    return nil, err
  end
  for lnum, line in ipairs(lines) do
    local s, e = re:match_str(line)
    if s then
      return { line = lnum, col = s, end_line = lnum, end_col = e, via = 'pattern' }, nil
    end
  end
  return nil, string.format('pattern did not match anything in this file: /%s/', js)
end

--- The configured floor for `text` anchors. Read lazily: `resolve` is loaded by
--- `check` and `health` in contexts where `setup()` may never have run.
---@return number
local function floor()
  local ok, tour = pcall(require, 'tour')
  return (ok and tour.config and tour.config.match_floor) or match.FLOOR
end

--- Locate a line by the text the tour author quoted from it.
---
--- Unlike every other anchor this one has a middle state. A regex either
--- matches or it does not; quoted text can match a line that has since been
--- *edited*, and the honest answer is "here, and I am 82% sure". The score rides
--- along on the location so the renderer can colour it; below the floor there is
--- no plausible candidate and this reports a failure like any other anchor.
---@param text string
---@param lines string[]
---@param hint integer|nil  the step's `line`, used to break ties
---@return tour.Location|nil, string|nil
local function find_text(text, lines, hint)
  local found, err = match.find(text, lines, { hint = hint, floor = floor() })
  if not found then
    return nil, err
  end
  local line = lines[found.line]
  return {
    line = found.line,
    col = 0,
    end_line = found.line,
    end_col = #line,
    via = 'text',
    confidence = found.confidence,
  }, nil
end

--- Locate a margin note's line: the same quote-the-line ladder as a `text`
--- anchor, tolerating the same drift.
---@param note tour.Note
---@param lines string[]
---@return tour.Location|nil, string|nil
function M.note(note, lines)
  return find_text(note.text, lines, note.line)
end

--- Locate a definition by name, using Treesitter's `locals` query.
---
--- A tour.nvim extension over CodeTour: an agent writing `"symbol": "M.start"`
--- gets a semantic anchor without having to hand-escape a regex, and one that
--- survives a rename of the surrounding code far better than a line number.
---
--- `M.start` matches a definition named either `M.start` or `start`, so the
--- author can write whichever form reads better.
---@param name string
---@param lines string[]
---@param lang string|nil Treesitter language
---@return tour.Location|nil, string|nil
local function find_symbol(name, lines, lang)
  if not lang or lang == '' then
    return nil, string.format('cannot resolve symbol `%s`: unknown language for this file', name)
  end
  lang = vim.treesitter.language.get_lang(lang) or lang

  local src = table.concat(lines, '\n')
  local ok, parser = pcall(vim.treesitter.get_string_parser, src, lang)
  if not ok or not parser then
    return nil, string.format('cannot resolve symbol `%s`: no Treesitter parser for %s', name, lang)
  end
  local tree = (parser:parse() or {})[1]
  if not tree then
    return nil, string.format('cannot resolve symbol `%s`: %s source did not parse', name, lang)
  end

  local tail = name:match '[%w_]+$'
  local exact, partial

  local function consider(node)
    local text = vim.treesitter.get_node_text(node, src)
    if text ~= name and text ~= tail and text:match '[%w_]+$' ~= tail then
      return
    end
    local sr, sc, er, ec = node:range()
    local loc = { line = sr + 1, col = sc, end_line = er + 1, end_col = ec, via = 'symbol' }
    if text == name then
      exact = exact or loc
    else
      partial = partial or loc
    end
  end

  -- Preferred source: the `locals` query, when the runtime has one.
  local ok_q, query = pcall(vim.treesitter.query.get, lang, 'locals')
  if ok_q and query then
    for id, node in query:iter_captures(tree:root(), src, 0, -1) do
      if query.captures[id]:match '^local%.definition' then
        consider(node)
      end
    end
  end

  -- Fallback that needs only the parser: walk for nodes whose type reads like a
  -- definition and take their `name` field. Query files are not always on the
  -- runtimepath -- Neovim ships parsers for more languages than it ships
  -- `locals` queries for -- and a symbol anchor that only works on some setups
  -- would be worse than none.
  if not exact then
    local function walk(node)
      local kind = node:type()
      if is_definition_kind(kind) then
        local ok_f, named = pcall(node.field, node, 'name')
        for _, nm in ipairs((ok_f and named) or {}) do
          consider(nm)
        end
      end
      for child in node:iter_children() do
        if child:named() then
          walk(child)
        end
      end
    end
    walk(tree:root())
  end

  local found = exact or partial
  if not found then
    return nil, string.format('no definition named `%s` in this file', name)
  end
  return found
end

--- Resolve a step against the lines of its file.
---
--- Order: `text`, `pattern`, `symbol`, `selection.start`, `line`, then the top
--- of the file. `text` leads because it is the anchor an author can always get
--- right, and the only one that survives the line being edited.
---
--- `line` is not a fallback for any of the first three -- a failed anchor is
--- reported, never quietly downgraded. Alongside `text` it is a tie-break hint.
---@param step tour.Step
---@param lines string[]
---@param lang string|nil filetype, needed only for `symbol` anchors
---@return tour.Location|nil, string|nil
function M.step(step, lines, lang)
  if type(lines) ~= 'table' then
    return nil, 'no file content to resolve against'
  end
  local last = #lines
  if last == 0 then
    if step.text then
      return nil, string.format('no line matching this text in the file: %q', step.text)
    end
    if step.pattern then
      return nil, string.format('pattern did not match anything in this file: /%s/', step.pattern)
    end
    if step.symbol then
      return nil, string.format('no definition named `%s` in this file', step.symbol)
    end
    return { line = 1, col = 0, end_line = 1, end_col = 0, via = 'default' }, nil
  end

  if step.text then
    return find_text(step.text, lines, step.line)
  end

  if step.pattern then
    return M.find_pattern(step.pattern, lines)
  end

  if step.symbol then
    return find_symbol(step.symbol, lines, lang)
  end

  if step.selection then
    local s, e = step.selection.start, step.selection.end_
    if s.line > last then
      return nil,
        string.format('selection starts at line %d but the file has %d line%s', s.line, last, last == 1 and '' or 's')
    end
    local end_line = math.min(e.line, last)
    -- CodeTour's `character` is 1-based; extmarks and cursors are 0-based.
    local start_col = math.min(math.max(s.character - 1, 0), #lines[s.line])
    local end_col = math.min(math.max(e.character - 1, 0), #lines[end_line])
    if end_line < s.line or (end_line == s.line and end_col < start_col) then
      return nil, 'selection ends before it starts'
    end
    return { line = s.line, col = start_col, end_line = end_line, end_col = end_col, via = 'selection' }, nil
  end

  if step.line then
    if step.line > last then
      return nil,
        string.format('line %d is past the end of the file (%d line%s)', step.line, last, last == 1 and '' or 's')
    end
    return { line = step.line, col = 0, end_line = step.line, end_col = #lines[step.line], via = 'line' }, nil
  end

  return { line = 1, col = 0, end_line = 1, end_col = #lines[1], via = 'default' }, nil
end

--- The blank-line-delimited block around `lnum` -- the "paragraph" of code.
---
--- The scope fallback for buffers without a Treesitter parser: no syntax to
--- lean on, but blank lines are how every language groups related statements.
---@param lines string[]
---@param lnum integer 1-indexed
---@return integer from, integer to  1-indexed, inclusive
function M.paragraph_range(lines, lnum)
  lnum = math.max(1, math.min(lnum, #lines))
  local function blank(i)
    return (lines[i] or ''):match '^%s*$' ~= nil
  end
  local from, to = lnum, lnum
  while from > 1 and not blank(from - 1) do
    from = from - 1
  end
  while to < #lines and not blank(to + 1) do
    to = to + 1
  end
  return from, to
end

--- The lines a step is "about": the smallest definition-shaped Treesitter
--- ancestor of the anchor, so dimming leaves a whole function or class lit
--- rather than one line in a sea of grey. Falls back to the paragraph when no
--- parser is available or no ancestor qualifies.
---
--- The range always contains the anchored range -- a scope that cropped its own
--- anchor would dim the very line the step points at.
---@param bufnr integer
---@param loc tour.Location
---@return integer from, integer to  1-indexed, inclusive
function M.scope(bufnr, loc)
  local from, to

  local ok, parser = pcall(vim.treesitter.get_parser, bufnr)
  local tree = ok and parser and (parser:parse() or {})[1] or nil
  if tree then
    local node = tree:root():named_descendant_for_range(loc.line - 1, loc.col, loc.end_line - 1, loc.end_col)
    while node do
      local kind = node:type()
      if is_definition_kind(kind) then
        local sr, _, er = node:range()
        -- Take the innermost qualifying ancestor that is more than the
        -- anchored line itself; a one-line scope dims nothing worth dimming.
        if er > sr then
          from, to = sr + 1, er + 1
        end
      end
      if from then
        break
      end
      node = node:parent()
    end
  end

  if not from then
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    from, to = M.paragraph_range(lines, loc.line)
  end

  return math.min(from, loc.line), math.max(to, loc.end_line)
end

--- Every whole-word occurrence of `terms` in `lines[from..to]`.
---
--- Whole-word: an occurrence bounded by identifier characters is a different
--- name -- `start` must not light up inside `restart`. The boundary characters
--- are `[%w_]` on both sides, checked manually because the terms themselves may
--- contain dots and colons, which Lua's `%f` frontier cannot express as a set.
---@param lines string[]
---@param from integer 1-indexed, inclusive
---@param to integer   1-indexed, inclusive
---@param terms string[]
---@return { line: integer, col: integer, end_col: integer }[] 0-based columns
function M.term_ranges(lines, from, to, terms)
  local out = {}
  for lnum = math.max(1, from), math.min(to, #lines) do
    local line = lines[lnum]
    for _, term in ipairs(terms) do
      local init = 1
      while true do
        local s, e = line:find(term, init, true)
        if not s then
          break
        end
        local before = s > 1 and line:sub(s - 1, s - 1) or ''
        local after = line:sub(e + 1, e + 1)
        if not before:match '[%w_.]' and not after:match '[%w_]' then
          out[#out + 1] = { line = lnum, col = s - 1, end_col = e }
        end
        init = e + 1
      end
    end
  end
  return out
end

--- Read a file as a list of lines. Impure; kept here so callers have one place
--- to go from a step to a location.
---@param path string
---@return string[]|nil, string|nil
function M.read_lines(path)
  local stat = vim.uv.fs_stat(path)
  if not stat then
    return nil, 'file not found'
  end
  if stat.type == 'directory' then
    return nil, 'path is a directory, not a file'
  end
  local fd, oerr = vim.uv.fs_open(path, 'r', 438)
  if not fd then
    return nil, tostring(oerr)
  end
  local data = vim.uv.fs_read(fd, stat.size, 0)
  vim.uv.fs_close(fd)
  if not data then
    return nil, 'could not read file'
  end
  return vim.split((data:gsub('\r\n', '\n')), '\n', { plain = true }), nil
end

--- Filetype for a path, without opening it.
---@param path string
---@return string|nil
local function filetype(path)
  local ok, ft = pcall(vim.filetype.match, { filename = path })
  return ok and ft or nil
end

--- Resolve a step against its file, rooted at `root`: on disk, or at the
--- revision `step.rev` names when a review tour set one.
---@param step tour.Step
---@param root string
---@return tour.Location|nil, string|nil
function M.locate(step, root)
  local path = root .. '/' .. (step.file:gsub('^%./', ''))
  local lines, err
  if step.rev then
    -- A review tour's anchor reads its file at a revision, not on disk.
    lines, err = require('tour.git').show(root, step.rev, step.file)
    if not lines then
      return nil, err
    end
  else
    lines, err = M.read_lines(path)
  end
  if not lines then
    return nil, string.format('%s: %s', step.file, err)
  end
  return M.step(step, lines, filetype(path))
end

--- Not the interface. The regex translator and the symbol walker are the two
--- pieces with enough behaviour of their own to deserve unit tests, and testing
--- them only through `locate` would trade the coverage that catches dialect bugs
--- for the appearance of a smaller surface. Callers outside this repo have
--- `locate`, `step` and `find_pattern`; nothing here is stable.
M._internal = {
  js_to_vim = js_to_vim,
  compile = compile,
  find_symbol = find_symbol,
  find_text = find_text,
  filetype = filetype,
  floor = floor,
}

return M
