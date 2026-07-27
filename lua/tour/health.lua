--- `:checkhealth tour`

local M = {}

local MIN_NVIM = { 0, 10, 0 }

function M.check()
  local h = vim.health
  h.start 'tour.nvim'

  local v = vim.version()
  local version = string.format('%d.%d.%d', v.major, v.minor, v.patch)
  if vim.version.ge(v, MIN_NVIM) then
    h.ok(string.format('Neovim %s', version))
  else
    h.error(string.format('Neovim %s is too old; tour.nvim needs 0.10 or newer', version))
  end

  if vim.uv then
    h.ok 'vim.uv available'
  else
    h.error 'vim.uv is missing (Neovim 0.10+ required)'
  end

  local session = require 'tour.session'
  local root, dir = session.root(), session.tour_dir()
  h.info(string.format('repo root: %s', root))

  if not vim.uv.fs_stat(dir) then
    h.warn(string.format('no tour directory at %s', dir), {
      'Create it and add a `.tour` file, or set `tour_dir` in setup().',
    })
    return
  end
  h.ok(string.format('tour directory: %s', dir))

  local entries = session.discover()
  if #entries == 0 then
    h.warn(string.format('%s exists but contains no .tour files', dir))
    return
  end

  local good, bad = 0, {}
  local resolve = require 'tour.resolve'
  for _, entry in ipairs(entries) do
    local tour, err = session.load(entry.path)
    if not tour then
      bad[#bad + 1] = err
    else
      good = good + 1
      -- Validation only proves the file is well-formed; check the anchors too,
      -- since a stale `pattern` is the failure a tour author actually cares about.
      local unresolved = {}
      for i, step in ipairs(tour.steps) do
        local _, rerr = resolve.locate(step, root)
        if rerr then
          unresolved[#unresolved + 1] = string.format('step %d: %s', i, rerr)
        end
      end
      if #unresolved > 0 then
        h.warn(
          string.format('%s: %d of %d steps do not resolve', entry.name, #unresolved, #tour.steps),
          unresolved
        )
      else
        h.ok(string.format('%s: %d steps, all anchors resolve', entry.name, #tour.steps))
      end
    end
  end

  h.info(string.format('%d of %d tour file(s) parsed', good, #entries))
  for _, err in ipairs(bad) do
    h.error(err)
  end
end

return M
