--- Review tours: a tour pinned to a diff, explaining a change rather than a
--- codebase.
---
---     "diff": { "base": "<rev>", "head": "<rev>", "ignore": ["*.lock"] }
---
--- `head` left out is the working tree. A step reads the new side of its file
--- by default and the old side with `"side": "old"`; either way its anchor is
--- resolved against that version, so a step can point at code that the change
--- deleted. Every hunk of the diff is expected to be covered by some step --
--- that is what makes it an explanation of the change and not a selection
--- from it -- and `:TourCheck` names the hunks that are not.

local git = require 'tour.git'
local resolve = require 'tour.resolve'

local M = {}

--- The revision an anchor on `side` reads: the base, the head, or nil for the
--- working tree.
---@param diff { base: string, head: string|nil }
---@param side 'old'|'new'|nil
---@return string|nil
function M.rev_for(diff, side)
  if side == 'old' then
    return diff.base
  end
  return diff.head
end

--- The lines of `file` an anchor reads: from git at `rev`, or from disk.
---@param root string
---@param file string
---@param rev string|nil
---@return string[]|nil, string|nil
function M.lines(root, file, rev)
  if rev then
    return git.show(root, rev, file)
  end
  return resolve.read_lines(root .. '/' .. (file:gsub('^%./', '')))
end

---@class tour.FileDiff
---@field change tour.Change
---@field old string[]
---@field new string[]
---@field hunks tour.Hunk[]

--- Whether `path` is one the tour says to leave out.
---@param diff table
---@param path string
---@return boolean
function M.ignored(diff, path)
  -- The tours themselves are never part of the change they explain.
  local dir = require('tour').config.tour_dir:gsub('^%./', ''):gsub('/$', '')
  if path:sub(1, #dir + 1) == dir .. '/' then
    return true
  end
  -- A glob matches the path, the file's name (`*.lock`), or a directory the
  -- path is under (`docs/*` and `docs` take in docs/api/index.md too).
  for _, glob in ipairs(diff.ignore or {}) do
    glob = glob:gsub('^%./', ''):gsub('/$', '')
    for _, g in ipairs { glob, glob .. '/**' } do
      local ok, lpeg = pcall(vim.glob.to_lpeg, g)
      if ok and (lpeg:match(path) or lpeg:match(vim.fs.basename(path))) then
        return true
      end
    end
  end
  return false
end

--- Old and new contents of one changed file, and the hunks between them.
--- `new` can be given -- the live buffer, when the head is the working tree.
---@param root string
---@param diff table
---@param change tour.Change
---@param new string[]|nil
---@return tour.FileDiff
function M.file_diff(root, diff, change, new)
  local old = change.status ~= 'A' and git.show(root, diff.base, change.old_path) or {}
  if not new then
    new = change.status ~= 'D' and M.lines(root, change.path, diff.head) or {}
    -- read_lines keeps the empty string after a final newline; git.split does
    -- not, and a phantom last line would read as a change.
    if not diff.head and #new > 1 and new[#new] == '' then
      new = vim.list_slice(new, 1, #new - 1)
    end
  end
  return { change = change, old = old, new = new, hunks = git.hunks(old, new) }
end

--- Every changed file of the tour's diff, ignored ones dropped.
---@param root string
---@param diff table
---@return tour.FileDiff[]|nil, string|nil
function M.files(root, diff)
  local changes, err = git.changes(root, diff.base, diff.head)
  if not changes then
    return nil, err
  end
  local out = {}
  for _, change in ipairs(changes) do
    if not M.ignored(diff, change.path) then
      out[#out + 1] = M.file_diff(root, diff, change)
    end
  end
  return out
end

--- The change touching `file` on `side`, if any.
---@param root string
---@param diff table
---@param file string
---@param side 'old'|'new'
---@return tour.Change|nil
function M.change_for(root, diff, file, side)
  file = file:gsub('^%./', '')
  for _, change in ipairs(git.changes(root, diff.base, diff.head) or {}) do
    if (side == 'old' and change.old_path or change.path) == file then
      return change
    end
  end
end

--- The lines a step explains, as an inclusive range: its anchor widened to
--- the enclosing definition, the same scope the dimming lights. Computed in a
--- scratch buffer so Treesitter can see the code.
---@param lines string[]
---@param file string
---@param loc tour.Location
---@return integer from, integer to
function M.scope(lines, file, loc)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ft = vim.filetype.match { filename = file, buf = buf }
  if ft then
    vim.bo[buf].filetype = ft
  end
  local ok, from, to = pcall(resolve.scope, buf, loc)
  vim.api.nvim_buf_delete(buf, { force = true })
  if not ok then
    return loc.line, loc.end_line
  end
  return from, to
end

local function overlaps(a1, a2, b1, b2)
  return a1 <= b2 and b1 <= a2
end

---@class tour.Coverage
---@field file tour.FileDiff
---@field hunk tour.Hunk
---@field steps integer[]  the steps whose scope, or a margin note of which, takes in this hunk

--- Which steps explain which hunks. A step covers a hunk when the code it
--- explains -- its anchor's scope, or the line of one of its margin notes, on
--- its side of the diff -- overlaps the lines the hunk changes on that side.
---@param tour tour.Tour
---@param root string
---@return tour.Coverage[]|nil, string|nil
function M.coverage(tour, root)
  local files, err = M.files(root, tour.diff)
  if not files then
    return nil, err
  end

  -- What each step explains, resolved once: its anchor's scope, and each of
  -- its margin notes' lines -- a note is how one step explains a scatter of
  -- small changes (a rename's call sites) without a step for each.
  local scopes = {}
  for i, step in ipairs(tour.steps) do
    local lines = M.lines(root, step.file, step.rev)
    if lines then
      local file, side = (step.file:gsub('^%./', '')), step.side or 'new'
      local loc = resolve.step(step, lines, vim.filetype.match { filename = step.file })
      if loc then
        local from, to = M.scope(lines, step.file, loc)
        scopes[#scopes + 1] = { step = i, file = file, side = side, from = from, to = to }
      end
      for _, note in ipairs(step.notes or {}) do
        local nloc = resolve.note(note, lines)
        if nloc then
          scopes[#scopes + 1] = { step = i, file = file, side = side, from = nloc.line, to = nloc.line }
        end
      end
    end
  end

  local out = {}
  for _, fd in ipairs(files) do
    for _, hunk in ipairs(fd.hunks) do
      local covering, seen = {}, {}
      for _, s in ipairs(scopes) do
        local path = s.side == 'old' and fd.change.old_path or fd.change.path
        if s.file == path and not seen[s.step] then
          local from, to = git.span(hunk, s.side)
          if overlaps(s.from, s.to, from, to) then
            seen[s.step] = true
            covering[#covering + 1] = s.step
          end
        end
      end
      table.sort(covering)
      out[#out + 1] = { file = fd, hunk = hunk, steps = covering }
    end
  end
  return out
end

--- A read-only buffer holding `file` as it was at `rev`, reused across visits.
--- Named `tour://<rev>/<file>` so the tabline and `:ls` say what it is.
---@param root string
---@param rev string
---@param file string
---@return integer|nil bufnr, string|nil err
function M.buffer(root, rev, file)
  local lines, err = git.show(root, rev, file)
  if not lines then
    return nil, err
  end
  file = file:gsub('^%./', '')
  local name = string.format('tour://%s/%s', git.short(rev), file)
  local existing = vim.fn.bufnr(name)
  if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
    return existing
  end
  local buf = vim.api.nvim_create_buf(true, true)
  vim.api.nvim_buf_set_name(buf, name)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.bo[buf].bufhidden = 'hide'
  local ft = vim.filetype.match { filename = file, buf = buf }
  if ft then
    pcall(function()
      vim.bo[buf].filetype = ft
    end)
  end
  return buf
end

--- A hunk in unified form, `-`/`+` lines under its header, for reading back
--- in a terminal.
---@param fd tour.FileDiff
---@param h tour.Hunk
---@param max integer|nil  cap on body lines
---@return string[]
function M.unified(fd, h, max)
  local out = { git.header(h) }
  for i = h.old_start, h.old_start + h.old_count - 1 do
    out[#out + 1] = '-' .. (fd.old[i] or '')
  end
  for i = h.new_start, h.new_start + h.new_count - 1 do
    out[#out + 1] = '+' .. (fd.new[i] or '')
  end
  if max and #out - 1 > max then
    local cut = #out - 1 - max
    out = vim.list_slice(out, 1, max + 1)
    out[#out + 1] = string.format('   … %d more line%s', cut, cut == 1 and '' or 's')
  end
  return out
end

--- The first changed line of a hunk, for naming it in one line.
---@param fd tour.FileDiff
---@param h tour.Hunk
---@return string
function M.gist(fd, h)
  local line = h.new_count > 0 and ('+' .. (fd.new[h.new_start] or ''))
    or ('-' .. (fd.old[h.old_start] or ''))
  line = vim.trim(line:sub(1, 1) .. ' ' .. vim.trim(line:sub(2)))
  return #line > 60 and line:sub(1, 57) .. '...' or line
end

return M
