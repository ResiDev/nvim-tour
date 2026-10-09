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

--- Verify the link targets in one step's prose.
---
--- Links rot exactly like anchors do, and a dead link is the same kind of
--- defect: prose that confidently points somewhere wrong.
---@param step tour.Step
---@param root string
---@param step_count integer
---@return string[] problems
function M.check_links(step, root, step_count)
  local resolve = require 'tour.resolve'
  local problems = {}

  for _, link in ipairs(require('tour.inline').links(step.description)) do
    local target = vim.trim(link.target)
    local step_ref = target:match '^#(%d+)$' or target:match '^step:(%d+)$'

    if step_ref then
      local n = tonumber(step_ref)
      if n < 1 or n > step_count then
        problems[#problems + 1] = string.format('link [%s] points at step %d of %d', link.label, n, step_count)
      end
    elseif not target:match '^%a[%w+.-]*://' then
      local path, anchor = target:match '^([^#]+)#(.+)$'
      local lnum
      if not path then
        path, lnum = target:match '^(.-):(%d+)$'
      end
      path = path or target

      local lines = resolve.read_lines(root .. '/' .. (path:gsub('^%./', '')))
      if not lines then
        problems[#problems + 1] = string.format('link [%s] points at a missing file: %s', link.label, path)
      elseif anchor then
        local _, perr = resolve.find_pattern(anchor, lines)
        if perr then
          problems[#problems + 1] = string.format('link [%s]: %s in %s', link.label, perr, path)
        end
      elseif lnum and tonumber(lnum) > #lines then
        problems[#problems + 1] =
          string.format('link [%s] points at line %s of %s, which has %d', link.label, lnum, path, #lines)
      end
    end
  end

  return problems
end

--- Resolve every margin note of a step. A note that no longer finds its line
--- is the same defect as a dead anchor: prose pointing at nothing.
---@param step tour.Step
---@param root string
---@return string[] problems
function M.check_notes(step, root)
  if not step.notes then
    return {}
  end
  local resolve = require 'tour.resolve'
  local lines = step.rev and require('tour.git').show(root, step.rev, step.file)
    or (not step.rev and resolve.read_lines(root .. '/' .. step.file))
  if not lines then
    return {} -- the missing file is already the anchor's problem to report
  end
  local problems = {}
  for j, note in ipairs(step.notes) do
    local _, err = resolve.note(note, lines)
    if err then
      problems[#problems + 1] = string.format('note %d (%s): %s', j, note.note, err)
    end
  end
  return problems
end

--- Resolve every node of a step's diagram. A node pointing at code that is
--- gone is a dead anchor drawn as a box: the same defect, just smaller.
---@param step tour.Step
---@param root string
---@param step_count integer
---@return string[] problems
function M.check_diagram(step, root, step_count)
  if not step.diagram then
    return {}
  end
  local diagram = require 'tour.diagram'
  local resolve = require 'tour.resolve'
  local problems = {}
  for _, node in ipairs(diagram.nodes(step.diagram)) do
    local name = node.label:gsub('\n', ' ')
    if node.step and node.step > step_count then
      problems[#problems + 1] = string.format('diagram node "%s" points at step %d of %d', name, node.step, step_count)
    elseif node.file then
      local _, err = resolve.locate(node, root)
      if err then
        problems[#problems + 1] = string.format('diagram node "%s": %s', name, err)
      end
    end
  end
  return problems
end

--- How a step's diagram fares in a typical card. Not a defect -- the reader
--- is told under the picture -- but an author should hear that the diagram
--- they wrote is being drawn simpler than they meant, so these are warnings.
--- 116 columns: the room in a 120-column window, the width `:TourPreview`
--- assumes headless.
---@param step tour.Step
---@return string[] warnings
function M.diagram_warnings(step)
  if not step.diagram then
    return {}
  end
  local r = require('tour.diagram').render(step.diagram, { max_width = 116 })
  if r.degraded then
    return { string.format('diagram %s at 116 columns', r.degraded) }
  end
  return {}
end

--- A review tour against its diff: the revisions must exist. How much of the
--- change the tour touches is reported, not enforced -- a good explanation of
--- a big diff walks what matters and leaves the mechanical rest to the diff.
--- `:TourChanges` shows which hunks the tour leaves out.
---@param tour tour.Tour
---@param root string
---@return { error: string|nil, summary: string|nil, untouched: { file: string, line: integer, text: string }[] }
function M.check_review(tour, root)
  local git = require 'tour.git'
  local review = require 'tour.review'
  local out = { untouched = {} }
  local coverage, err = review.coverage(tour, root)
  if not coverage then
    out.error = 'diff: ' .. err
    return out
  end
  local files, covered = {}, 0
  for _, c in ipairs(coverage) do
    files[c.file.change.path] = true
    if #c.steps > 0 then
      covered = covered + 1
    else
      local path = c.file.change.path
      local line = c.hunk.new_count > 0 and c.hunk.new_start or math.max(1, c.hunk.new_start)
      if c.file.change.status == 'D' then
        line = c.hunk.old_start
      end
      out.untouched[#out.untouched + 1] = {
        file = path,
        line = line,
        text = string.format('%s %s  %s', path, git.header(c.hunk), review.gist(c.file, c.hunk)),
      }
    end
  end
  out.summary = string.format(
    'diff %s..%s: %d file%s, %d/%d hunks walked by the tour',
    git.short(tour.diff.base),
    git.short(tour.diff.head),
    vim.tbl_count(files),
    vim.tbl_count(files) == 1 and '' or 's',
    covered,
    #coverage
  )
  return out
end

--- Resolve every anchor of every tour.
---@param only string|nil restrict to one tour by name
---@return { ok: boolean, root: string, dir: string, tours: tour.TourReport[], problems: integer }
function M.run(only)
  local session = require 'tour.session'
  local resolve = require 'tour.resolve'

  local root = session.root()
  require('tour.git').reset()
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
          local link_problems = M.check_links(step, root, #tour.steps)
          local note_problems = M.check_notes(step, root)
          local diagram_problems = M.check_diagram(step, root, #tour.steps)
          if not loc or #link_problems > 0 or #note_problems > 0 or #diagram_problems > 0 then
            tour_ok = false
            report.ok = false
            report.problems = report.problems + (loc and 0 or 1) + #link_problems + #note_problems + #diagram_problems
          end
          steps[i] = {
            index = i,
            file = step.file,
            title = step.title,
            ok = loc ~= nil,
            via = loc and loc.via,
            line = loc and loc.line,
            error = rerr,
            links = link_problems,
            notes = note_problems,
            diagram = diagram_problems,
            warnings = M.diagram_warnings(step),
          }
        end
        local entry_report = { name = entry.name, path = entry.path, title = tour.title, ok = tour_ok, steps = steps }
        -- The overview's diagram is checked like a step's: a box pointing at
        -- code that is gone is a dead anchor.
        if tour.overview and tour.overview.diagram then
          entry_report.overview = M.check_diagram({ diagram = tour.overview.diagram }, root, #tour.steps)
          entry_report.overview_warnings = M.diagram_warnings { diagram = tour.overview.diagram }
          if #entry_report.overview > 0 then
            entry_report.ok = false
            report.ok = false
            report.problems = report.problems + #entry_report.overview
          end
        end
        if tour.diff then
          local review = M.check_review(tour, root)
          entry_report.review = review
          if review.error then
            entry_report.ok = false
            report.ok = false
            report.problems = report.problems + 1
          end
        end
        report.tours[#report.tours + 1] = entry_report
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
        bad = bad + #(step.links or {}) + #(step.notes or {}) + #(step.diagram or {})
      end
      if tour.review then
        bad = bad + (tour.review.error and 1 or 0)
      end
      bad = bad + #(tour.overview or {})
      out[#out + 1] = string.format(
        '%s %s: %d step%s, %d problem%s',
        bad == 0 and 'ok  ' or 'FAIL',
        tour.name,
        #tour.steps,
        #tour.steps == 1 and '' or 's',
        bad,
        bad == 1 and '' or 's'
      )
      for _, step in ipairs(tour.steps) do
        if not step.ok then
          out[#out + 1] = string.format('       step %d (%s): %s', step.index, step.file, step.error)
        end
        for _, list in ipairs { step.links or {}, step.notes or {}, step.diagram or {} } do
          for _, problem in ipairs(list) do
            out[#out + 1] = string.format('       step %d (%s): %s', step.index, step.file, problem)
          end
        end
        for _, warning in ipairs(step.warnings or {}) do
          out[#out + 1] = string.format('  warn step %d (%s): %s', step.index, step.file, warning)
        end
      end
      for _, problem in ipairs(tour.overview or {}) do
        out[#out + 1] = '       overview: ' .. problem
      end
      for _, warning in ipairs(tour.overview_warnings or {}) do
        out[#out + 1] = '  warn overview: ' .. warning
      end
      local review = tour.review
      if review then
        if review.error then
          out[#out + 1] = '       ' .. review.error
        else
          out[#out + 1] = '       ' .. review.summary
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
      local flawed = not step.ok or #(step.links or {}) > 0 or #(step.notes or {}) > 0 or #(step.diagram or {}) > 0
      local lnum = flawed and (M.step_line(tour.path, step.index) or 1) or nil
      if not step.ok then
        items[#items + 1] = {
          filename = tour.path,
          -- The line of the step's entry in the JSON, so `:cnext` lands on it.
          lnum = lnum,
          text = string.format('step %d (%s): %s', step.index, step.file, step.error),
          type = 'E',
        }
      end
      for _, list in ipairs { step.links or {}, step.notes or {}, step.diagram or {} } do
        for _, problem in ipairs(list) do
          items[#items + 1] = {
            filename = tour.path,
            lnum = lnum,
            text = string.format('step %d (%s): %s', step.index, step.file, problem),
            type = 'W',
          }
        end
      end
    end
    if tour.review then
      if tour.review.error then
        items[#items + 1] = { filename = tour.path, lnum = 1, text = tour.review.error, type = 'E' }
      end
    end
  end
  return items
end

--- Which line of the `.tour` file holds step `index`? A JSON decoder throws
--- position away, so this scans for it: the `index`th object opened directly
--- inside a top-level array -- `steps` is the only one a tour has -- and within
--- it the step's own `"file"` key, where the anchor is. Counting `"file":` keys
--- through the whole file, which this used to do, miscounts as soon as a
--- diagram's nodes carry `file` too.
---@param path string
---@param index integer
---@return integer|nil
function M.step_line(path, index)
  local lines = require('tour.resolve').read_lines(path)
  if not lines then
    return nil
  end
  local stack, seen = {}, 0
  local in_string, escaped, str_start = false, false, nil
  local opened -- line of the wanted step's `{`, once found
  for lnum, line in ipairs(lines) do
    local i = 1
    while i <= #line do
      local ch = line:sub(i, i)
      if in_string then
        if escaped then
          escaped = false
        elseif ch == '\\' then
          escaped = true
        elseif ch == '"' then
          in_string = false
          -- A key of the wanted step itself, not of something nested in it.
          if opened and #stack == 3 and line:sub(str_start, i) == '"file"' and line:sub(i + 1):match '^%s*:' then
            return lnum
          end
        end
      elseif ch == '"' then
        in_string, str_start = true, i
      elseif ch == '{' or ch == '[' then
        if ch == '{' and #stack == 2 and stack[1] == '{' and stack[2] == '[' then
          seen = seen + 1
          if seen == index then
            opened = lnum
          end
        end
        stack[#stack + 1] = ch
      elseif ch == '}' or ch == ']' then
        stack[#stack] = nil
        if opened and #stack == 2 then
          return opened -- the step had no `file` key of its own
        end
      end
      i = i + 1
    end
  end
  return opened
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
