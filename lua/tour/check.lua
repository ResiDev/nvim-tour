--- Verifying tours without playing them.
---
--- The failure this exists for: an agent writes a tour, every pattern looks
--- plausible, and nobody finds out that three of them match nothing until you
--- are halfway through the walkthrough. An agent can run this and read its own
--- homework back.
---
--- Headless, it prints a report and exits non-zero if anything is wrong:
---
---     nvim --headless -c 'TourCheck' -c 'qall'
---
--- Interactive, it fills the quickfix list so you can jump to the problems.

local M = {}

---@class tour.StepReport
---@field index integer
---@field file string
---@field title string|nil
---@field ok boolean
---@field via string|nil       which anchor resolved it
---@field line integer|nil
---@field error string|nil

---@class tour.TourReport
---@field name string
---@field path string
---@field ok boolean
---@field error string|nil     set when the file did not even parse
---@field steps tour.StepReport[]

--- Resolve every anchor of every tour.
---@param only string|nil restrict to one tour by name
---@return { ok: boolean, root: string, dir: string, tours: tour.TourReport[], problems: integer }
function M.run(only)
  local session = require 'tour.session'
  local resolve = require 'tour.resolve'

  local root = session.root()
  local report = { ok = true, root = root, dir = session.tour_dir(), tours = {}, problems = 0 }

  for _, entry in ipairs(session.discover()) do
    if not only or entry.name == only then
      local tour, err = session.load(entry.path)
      if not tour then
        report.ok = false
        report.problems = report.problems + 1
        report.tours[#report.tours + 1] = { name = entry.name, path = entry.path, ok = false, error = err, steps = {} }
      else
        local steps = {}
        local tour_ok = true
        for i, step in ipairs(tour.steps) do
          local loc, rerr = resolve.locate(step, root)
          if not loc then
            tour_ok = false
            report.ok = false
            report.problems = report.problems + 1
          end
          steps[i] = {
            index = i,
            file = step.file,
            title = step.title,
            ok = loc ~= nil,
            via = loc and loc.via,
            line = loc and loc.line,
            error = rerr,
          }
        end
        report.tours[#report.tours + 1] =
          { name = entry.name, path = entry.path, title = tour.title, ok = tour_ok, steps = steps }
      end
    end
  end

  return report
end

--- Human- and agent-readable lines. Stable enough to grep.
---@param report table
---@return string[]
function M.format(report)
  local out = {}
  if #report.tours == 0 then
    return { string.format('no .tour files found in %s', report.dir) }
  end

  for _, tour in ipairs(report.tours) do
    if tour.error then
      out[#out + 1] = string.format('FAIL %s: %s', tour.name, tour.error)
    else
      local bad = 0
      for _, step in ipairs(tour.steps) do
        if not step.ok then
          bad = bad + 1
        end
      end
      out[#out + 1] = string.format(
        '%s %s: %d step%s, %d unresolved',
        bad == 0 and 'ok  ' or 'FAIL',
        tour.name,
        #tour.steps,
        #tour.steps == 1 and '' or 's',
        bad
      )
      for _, step in ipairs(tour.steps) do
        if not step.ok then
          out[#out + 1] = string.format('       step %d (%s): %s', step.index, step.file, step.error)
        end
      end
    end
  end

  out[#out + 1] = ''
  out[#out + 1] = report.ok and string.format('%d tour(s) ok', #report.tours)
    or string.format('%d problem%s', report.problems, report.problems == 1 and '' or 's')
  return out
end

--- Broken steps as quickfix entries, pointing at the `.tour` file itself --
--- that is where the fix goes.
---@param report table
---@return table[]
function M.quickfix(report)
  local items = {}
  for _, tour in ipairs(report.tours) do
    if tour.error then
      items[#items + 1] = { filename = tour.path, lnum = 1, text = tour.error, type = 'E' }
    end
    for _, step in ipairs(tour.steps or {}) do
      if not step.ok then
        items[#items + 1] = {
          filename = tour.path,
          -- The line of the step's entry in the JSON, so `:cnext` lands on it.
          lnum = M.step_line(tour.path, step.index) or 1,
          text = string.format('step %d (%s): %s', step.index, step.file, step.error),
          type = 'E',
        }
      end
    end
  end
  return items
end

--- Which line of the `.tour` file holds step `index`? Counting `"file":` keys is
--- crude, but a JSON decoder throws position away and this only has to be close
--- enough to put the cursor in the right neighbourhood.
---@param path string
---@param index integer
---@return integer|nil
function M.step_line(path, index)
  local lines = require('tour.resolve').read_lines(path)
  if not lines then
    return nil
  end
  local seen = 0
  for lnum, line in ipairs(lines) do
    if line:match '^%s*"file"%s*:' then
      seen = seen + 1
      if seen == index then
        return lnum
      end
    end
  end
  return nil
end

--- `:TourCheck`
---@param only string|nil
function M.command(only)
  local report = M.run(only)
  local lines = M.format(report)
  local headless = #vim.api.nvim_list_uis() == 0

  if headless then
    for _, line in ipairs(lines) do
      io.stdout:write(line .. '\n')
    end
    if not report.ok then
      -- Non-zero exit is the whole point: an agent can gate on it.
      vim.cmd 'cquit 1'
    end
    return report
  end

  local items = M.quickfix(report)
  if #items > 0 then
    vim.fn.setqflist({}, ' ', { title = 'tour: unresolved anchors', items = items })
  end
  vim.notify(table.concat(lines, '\n'), report.ok and vim.log.levels.INFO or vim.log.levels.WARN)
  return report
end

return M
