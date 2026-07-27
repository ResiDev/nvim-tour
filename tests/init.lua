-- Entry point: `nvim --headless -u tests/minimal_init.lua -l tests/init.lua`
local root = vim.g.tour_test_root or vim.fn.getcwd()
local runner = require 'tests.runner'

local specs = vim.fn.glob(root .. '/tests/*_spec.lua', false, true)
table.sort(specs)
runner.run(specs)
