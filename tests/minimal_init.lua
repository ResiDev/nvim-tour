-- Runtime path for both the tests and the `nvim --clean` smoke check.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
package.path = root .. '/?.lua;' .. root .. '/?/init.lua;' .. package.path
vim.g.tour_test_root = root
