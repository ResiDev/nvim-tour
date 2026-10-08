--- The little git a review tour needs: revisions, files at a revision, the
--- files a diff touches, and the hunks between two versions of one file.
---
--- Plain `git` and Neovim's own diff, nothing else. Every call is synchronous
--- and short; results that cannot change -- a file at a commit -- are cached by
--- commit id, so a moving name like `HEAD` is resolved again on every `reset`.

local M = {}

local shas = {} -- rev -> sha, until reset
local blobs = {} -- sha:path -> lines

--- Forget resolved revisions. Called when a tour starts or a check runs, so a
--- tour naming `HEAD` or a branch follows it as it moves.
function M.reset()
  shas = {}
end

--- Run git in `root`.
---@param root string
---@param args string[]
---@return string|nil stdout, string|nil err
function M.run(root, args)
  local cmd = { 'git', '-C', root }
  vim.list_extend(cmd, args)
  local ok, obj = pcall(function()
    return vim.system(cmd, { text = true }):wait()
  end)
  if not ok then
    return nil, 'git is not available: ' .. tostring(obj)
  end
  if obj.code ~= 0 then
    local err = vim.trim(obj.stderr or '')
    return nil, err ~= '' and err:gsub('\n.*', '') or ('git exited with ' .. obj.code)
  end
  return obj.stdout or ''
end

--- The commit a revision names.
---@param root string
---@param rev string
---@return string|nil sha, string|nil err
function M.resolve(root, rev)
  if shas[rev] then
    return shas[rev]
  end
  local out = M.run(root, { 'rev-parse', '--verify', '--quiet', '--end-of-options', rev .. '^{commit}' })
  if not out or vim.trim(out) == '' then
    return nil, string.format('`%s` is not a commit in this repository', rev)
  end
  shas[rev] = vim.trim(out)
  return shas[rev]
end

--- Split file contents into lines the way a buffer holds them: no phantom
--- empty line after the final newline.
---@param data string
---@return string[]
function M.split(data)
  local lines = vim.split((data:gsub('\r\n', '\n')), '\n', { plain = true })
  if #lines > 1 and lines[#lines] == '' then
    lines[#lines] = nil
  end
  return lines
end

--- A file as it was at a revision.
---@param root string
---@param rev string
---@param path string repo-relative
---@return string[]|nil lines, string|nil err
function M.show(root, rev, path)
  path = path:gsub('^%./', '')
  local sha, err = M.resolve(root, rev)
  if not sha then
    return nil, err
  end
  local key = sha .. ':' .. path
  if not blobs[key] then
    local out = M.run(root, { 'show', key })
    if not out then
      return nil, string.format('`%s` does not exist at %s', path, rev)
    end
    blobs[key] = M.split(out)
  end
  return blobs[key]
end

---@class tour.Change
---@field status string   A added, M modified, D deleted, R renamed
---@field path string     the path at the new side (the old one for a deletion)
---@field old_path string the path at the old side

--- The files that differ between `base` and `head`; `head` nil is the working
--- tree, untracked files included.
---@param root string
---@param base string
---@param head string|nil
---@return tour.Change[]|nil, string|nil
function M.changes(root, base, head)
  local base_sha, err = M.resolve(root, base)
  if not base_sha then
    return nil, err
  end
  local args = { 'diff', '--name-status', '-M', '-z', base_sha }
  if head then
    local head_sha, herr = M.resolve(root, head)
    if not head_sha then
      return nil, herr
    end
    args[#args + 1] = head_sha
  end
  args[#args + 1] = '--'
  local out, derr = M.run(root, args)
  if not out then
    return nil, derr
  end

  local fields = vim.split(out, '\0', { plain = true })
  local changes = {}
  local i = 1
  while i <= #fields and fields[i] ~= '' do
    local status = fields[i]:sub(1, 1)
    if status == 'R' or status == 'C' then
      changes[#changes + 1] = { status = status, old_path = fields[i + 1], path = fields[i + 2] }
      i = i + 3
    else
      changes[#changes + 1] = { status = status, old_path = fields[i + 1], path = fields[i + 1] }
      i = i + 2
    end
  end

  if not head then
    local untracked = M.run(root, { 'ls-files', '--others', '--exclude-standard', '-z' }) or ''
    for _, path in ipairs(vim.split(untracked, '\0', { plain = true, trimempty = true })) do
      changes[#changes + 1] = { status = 'A', path = path, old_path = path }
    end
  end
  table.sort(changes, function(a, b)
    return a.path < b.path
  end)
  return changes
end

---@class tour.Hunk
---@field old_start integer  1-indexed; with old_count 0, the line the insertion follows
---@field old_count integer
---@field new_start integer  likewise for the new side
---@field new_count integer

local diff = vim.text and vim.text.diff or vim.diff

--- The hunks turning `old` into `new`, from Neovim's built-in xdiff.
---@param old string[]
---@param new string[]
---@return tour.Hunk[]
function M.hunks(old, new)
  local function blob(lines)
    return #lines == 0 and '' or table.concat(lines, '\n') .. '\n'
  end
  local indices = diff(blob(old), blob(new), { result_type = 'indices', algorithm = 'histogram' })
  local out = {}
  for _, h in ipairs(indices or {}) do
    out[#out + 1] = { old_start = h[1], old_count = h[2], new_start = h[3], new_count = h[4] }
  end
  return out
end

--- The lines a hunk spans on one side, as an inclusive range. A side the hunk
--- adds nothing to (count 0) spans the gap it sits in: the lines either side.
---@param h tour.Hunk
---@param side 'old'|'new'
---@return integer from, integer to
function M.span(h, side)
  local start, count = h[side .. '_start'], h[side .. '_count']
  if count == 0 then
    return math.max(1, start), start + 1
  end
  return start, start + count - 1
end

--- `@@ -a,b +c,d @@`, the way git prints it.
---@param h tour.Hunk
---@return string
function M.header(h)
  return string.format('@@ -%d,%d +%d,%d @@', h.old_start, h.old_count, h.new_start, h.new_count)
end

--- A short name for a revision: seven characters of a commit id, the name
--- itself otherwise.
---@param rev string|nil
---@return string
function M.short(rev)
  if not rev then
    return 'working tree'
  end
  return rev:match '^%x+$' and #rev >= 12 and rev:sub(1, 7) or rev
end

return M
