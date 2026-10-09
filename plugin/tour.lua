-- Command definitions only. Everything else is required on first use, so the
-- cost of having this plugin installed is one file read at startup.

if vim.g.loaded_tour then
  return
end
vim.g.loaded_tour = true

local function complete()
  return require('tour').names()
end

vim.api.nvim_create_user_command('Tour', function(opts)
  require('tour').start(opts.args)
end, { nargs = '?', complete = complete, desc = 'Start a code tour' })

vim.api.nvim_create_user_command('TourNext', function()
  require('tour').next()
end, { desc = 'Next tour step' })

vim.api.nvim_create_user_command('TourPrev', function()
  require('tour').prev()
end, { desc = 'Previous tour step' })

vim.api.nvim_create_user_command('TourStageNext', function()
  require('tour').next_stage()
end, { desc = "Jump to the next stage's first part" })

vim.api.nvim_create_user_command('TourStagePrev', function()
  require('tour').prev_stage()
end, { desc = "Jump back to this stage's first part, then the previous stage's" })

vim.api.nvim_create_user_command('TourGoto', function(opts)
  local n = tonumber(opts.args)
  if not n then
    return vim.notify('[tour] :TourGoto takes a step number', vim.log.levels.ERROR)
  end
  require('tour').goto_step(math.floor(n))
end, { nargs = 1, desc = 'Jump to a tour step by number' })

vim.api.nvim_create_user_command('TourHere', function()
  require('tour').here()
end, { desc = 'Go back to the current tour step' })

vim.api.nvim_create_user_command('TourList', function()
  require('tour').list()
end, { desc = 'Pick a step in the active tour' })

vim.api.nvim_create_user_command('TourCheck', function(opts)
  require('tour').check(opts.args ~= '' and opts.args or nil)
end, { nargs = '?', complete = complete, desc = 'Resolve every anchor of every tour' })

vim.api.nvim_create_user_command('TourPreview', function(opts)
  require('tour.preview').command(opts.args)
end, { nargs = '*', complete = complete, desc = "Print a tour's cards, diagrams included, as text" })

vim.api.nvim_create_user_command('TourFollow', function(opts)
  require('tour').follow(tonumber(opts.args))
end, { nargs = '?', desc = 'Follow a link in the current step' })

vim.api.nvim_create_user_command('TourOpen', function()
  require('tour').open_prose()
end, { desc = "Open the current step's prose in a focusable window" })

vim.api.nvim_create_user_command('TourQuickfix', function()
  require('tour').quickfix()
end, { desc = 'Send the active tour to the quickfix list' })

vim.api.nvim_create_user_command('TourMap', function()
  require('tour').map()
end, { desc = 'The whole tour zoomed out: its stages, where you are, and a way to jump' })

vim.api.nvim_create_user_command('TourDiff', function()
  require('tour').toggle_diff()
end, { desc = 'Review tours: the step\'s file before and after, side by side' })

vim.api.nvim_create_user_command('TourChanges', function()
  require('tour').changes()
end, { desc = 'Review tours: every hunk of the diff, with the steps explaining it' })

vim.api.nvim_create_user_command('TourStop', function()
  require('tour').stop()
end, { desc = 'Stop the active tour' })
