--- The Neovim half of the differential fuzz test (see differential.mjs).
---
--- Usage: nvim -l translate.lua <dir> <start> <count> <outfile>
---
--- Reads `corpus.json` from <dir>, translates `count` patterns from `start`,
--- matches each against every line, and writes one
--- `[pattern, status, detail, vim_pattern]` row per pattern to <outfile>, where
--- `status` is `ok` (detail is the match, or null), `refused` (detail is why) or
--- `uncompilable` (detail is why).
---
--- Rows are written and flushed one at a time. Vim's regex engine can hang on a
--- pathological pattern and there is no timeout to pass it, so the caller runs
--- this in bounded slices and kills it; whatever was written before the pattern
--- that hung has to survive that.

local dir = arg[1] or error 'usage: nvim -l translate.lua <dir> <start> <count> <outfile>'
local start = tonumber(arg[2]) or 0
local count = tonumber(arg[3]) or math.huge
local outfile = arg[4] or (dir .. '/vim.jsonl')

local resolve = require 'tour.resolve'

local corpus = vim.json.decode(assert(io.open(dir .. '/corpus.json')):read '*a')
local out = assert(io.open(outfile, 'w'))

for offset = 1, math.min(count, #corpus.patterns - start) do
  local pattern = corpus.patterns[start + offset]
  local row
  local vim_pattern, translate_err = resolve._internal.js_to_vim(pattern)
  if not vim_pattern then
    row = { pattern, 'refused', translate_err }
  else
    local re, compile_err = resolve._internal.compile(pattern)
    if not re then
      row = { pattern, 'uncompilable', compile_err, vim_pattern }
    else
      local hit = vim.NIL
      for lnum, line in ipairs(corpus.lines) do
        local ok, s, e = pcall(re.match_str, re, line)
        if not ok then
          hit = 'error: ' .. tostring(s)
          break
        end
        if s then
          hit = { lnum, s, e }
          break
        end
      end
      row = { pattern, 'ok', hit, vim_pattern }
    end
  end
  out:write(vim.json.encode(row), '\n')
  out:flush()
end

out:close()
