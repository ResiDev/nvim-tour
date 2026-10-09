-- Verify the tours in the current repo, and print their cards for reading back.
--
--     nvim -l <this skill's directory>/verify.lua [tour-name] [columns]
--
-- Run it from the repo root. `nvim -l` works the same on Linux, macOS and
-- Windows and loads no user config, so this script finds tour.nvim itself:
--
--   1. $TOUR_NVIM, if set: the plugin's directory
--   2. anything already on the runtimepath
--   3. the usual plugin-manager homes under Neovim's data directory
--      (lazy.nvim, packer, mini.deps, vim-plug, native packages)
--
-- Then it runs the same check as `:TourCheck` and prints every card the way it
-- renders -- prose wrapped, diagrams laid out -- the way `:TourPreview` does.
-- Exit status: 0 all good, 1 something does not resolve, 2 tour.nvim not found.

local name, columns
for _, a in ipairs(arg or {}) do
  if a:match '^%d+$' then
    columns = tonumber(a)
  elseif a ~= '' then
    name = a
  end
end
columns = columns or 120

local function has_plugin(dir)
  return dir and vim.uv.fs_stat(dir .. '/lua/tour/diagram/init.lua') ~= nil
end

local function find_plugin()
  local env = os.getenv 'TOUR_NVIM'
  if env and env ~= '' then
    return has_plugin(env) and env or nil, 'TOUR_NVIM=' .. env .. ' does not contain lua/tour/diagram/init.lua'
  end
  local on_rtp = vim.api.nvim_get_runtime_file('lua/tour/diagram/init.lua', false)[1]
  if on_rtp then
    return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(on_rtp))))
  end
  local data = vim.fn.stdpath 'data'
  local candidates = {}
  for _, base in ipairs {
    data .. '/lazy',
    data .. '/site/pack/packer/start',
    data .. '/site/pack/packer/opt',
    data .. '/site/pack/deps/start',
    data .. '/site/pack/deps/opt',
    data .. '/plugged',
    vim.fn.stdpath 'config' .. '/pack',
    data .. '/site/pack',
  } do
    for _, dir in ipairs(vim.fn.glob(base .. '/*', false, true)) do
      candidates[#candidates + 1] = dir
      -- native packages nest one level deeper: pack/<name>/{start,opt}/<plugin>
      for _, sub in ipairs(vim.fn.glob(dir .. '/{start,opt}/*', false, true)) do
        candidates[#candidates + 1] = sub
      end
    end
  end
  -- A checkout kept inside the config directory, as some people do.
  for _, dir in ipairs(vim.fn.glob(vim.fn.stdpath 'config' .. '/*', false, true)) do
    candidates[#candidates + 1] = dir
  end
  for _, dir in ipairs(candidates) do
    if has_plugin(dir) then
      return dir
    end
  end
  return nil, 'not on the runtimepath or under ' .. data
end

local plugin, why = find_plugin()
if not plugin then
  io.stderr:write(table.concat({
    'verify: could not find tour.nvim with diagram support (' .. why .. ').',
    'Set TOUR_NVIM to the plugin directory and re-run, e.g.',
    '  TOUR_NVIM=/path/to/tour.nvim nvim -l verify.lua',
    'If tour.nvim is not installed here, tell the user the tour is unverified.',
  }, '\n') .. '\n')
  os.exit(2)
end

vim.opt.runtimepath:prepend(plugin)
if not vim.uv.fs_stat(plugin .. '/lua/tour/review.lua') then
  io.stderr:write 'verify: this tour.nvim predates review tours; a `diff` field will be ignored.\n'
end
local check = require 'tour.check'
local preview = require 'tour.preview'
local session = require 'tour.session'

io.stdout:write('tour.nvim: ' .. plugin .. '\n\n')

local report = check.run(name)
for _, line in ipairs(check.format(report)) do
  io.stdout:write(line .. '\n')
end
io.stdout:write '\n'

for _, entry in ipairs(session.discover()) do
  if not name or entry.name == name then
    local tour = session.load(entry.path)
    if tour then
      io.stdout:write(string.format('==== %s (%d columns)\n', entry.name, columns))
      if preview.map then
        for _, line in ipairs(preview.map(tour, session.root(), columns)) do
          io.stdout:write(line .. '\n')
        end
      end
      for _, line in ipairs(preview.cards(tour, session.root(), columns)) do
        io.stdout:write(line .. '\n')
      end
    end
  end
end

os.exit(report.ok and 0 or 1)
