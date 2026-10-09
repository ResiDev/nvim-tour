--- tour.nvim -- play back guided, annotated walkthroughs of a codebase.
---
--- The plugin is a player. Tours are authored elsewhere (by you, or by an agent)
--- as CodeTour-compatible `.tours/*.tour` files.
---
--- `setup()` is optional: every command works without it.

local M = {}

---@class tour.Config
M.config = {
  --- Directory holding `.tour` files, relative to the repo root.
  tour_dir = '.tours',

  --- Normal-mode mappings, active only while a tour is playing and restored on
  --- `:TourStop`. Each action takes one key or a list of keys; set any of them
  --- to `false` to leave the keys alone.
  ---@type table<string, string|string[]|false>
  mappings = {
    --- `L` and `H` because following a tour is reading, and h/l is already how
    --- a Vim hand says back and forward -- shifted, so the bare motions keep
    --- working. Their built-in meanings (cursor to top/bottom of screen) are
    --- shadowed only while the tour plays. `]t`/`[t` remain as the
    --- bracket-family spelling.
    next = { 'L', ']t' },
    prev = { 'H', '[t' },
    --- A stage at a time: `J` to the next stage's opening part; `K` back to
    --- this stage's opening part, then the previous stage's -- the way `(`
    --- and `{` move. Join and keywordprg are shadowed only while the tour
    --- plays, like `L`/`H`'s screen motions.
    stage_next = 'J',
    stage_prev = 'K',
    dismiss = 'q',
    --- Follow a link in the step's prose, without leaving your code.
    follow = '<CR>',
    --- Open the prose in a real window you can enter: search it, yank from it,
    --- `gf` out of it. Inline prose is virtual text, so nothing can put a
    --- cursor in it -- this is the way in.
    open = 'gO',
    --- Go back to the step you are on, after editing or wandering off. `g.`
    --- because it is one of the few two-key `g` sequences Vim leaves entirely
    --- alone -- `gt`, `go`, `g]` and `gh` all already mean something, and `]T`
    --- is `:tlast`.
    here = 'g.',
    --- Toggle focus -- dimming of the code outside the step's scope -- for the
    --- rest of the tour. `gz` because, like `g.`, it is a two-key `g` sequence
    --- Vim leaves alone. The footer's `focus` hint shows the current state.
    dim = 'gz',
    --- Show every live tour key in a small float. `g?` shadows the rot13
    --- operator only while the tour plays; it is also what Neovim's own UIs
    --- (netrw, |gO|-style panels) train a hand to press for help. The footer
    --- teaches only the essentials and points here for the rest.
    help = 'g?',
    --- The map: the whole tour zoomed out -- what it covers, where you are,
    --- and a way to skip to any stage. `gm` (screen-line middle) is shadowed
    --- only while the tour plays.
    map = 'gm',
  },

  --- Lowest similarity a `text` anchor may resolve at. Above it the step plays
  --- and the renderer colours how far the line has drifted; below it there is no
  --- plausible candidate and the step is reported broken rather than dropping
  --- the cursor on the least-bad line in the file.
  match_floor = 0.6,

  ui = {
    --- Open the map when a tour starts, so you know what is coming before the
    --- first card -- for any tour with more than one stage or an `overview`.
    map_on_start = true,

    --- Content width in columns. A value <= 1 is a fraction of `&columns`.
    width = 64,

    --- How the prose is drawn:
    ---   'card'   a boxed panel, tinted a shade off your Normal background,
    ---            with an accent rail down the left edge
    ---   'rail'   no box and no background -- just the accent rail and the
    ---            title, for the lightest possible touch
    ---   'plain'  a box with no background tint
    ---@type 'card'|'rail'|'plain'
    style = 'card',

    --- Box glyphs: 'rounded', 'single', 'double', 'solid' or 'none'.
    border = 'rounded',

    --- How the prose is placed next to the code:
    ---   'inline'  virtual lines directly under the anchored line, pushing the
    ---             code below it down -- adjacent, and covers nothing
    ---   'beside'  a float to the right of the code, level with the step, when
    ---             the widest line on screen leaves room; falls back to 'far'
    ---   'far'     a float pinned to the screen edge furthest from the step
    ---   'cursor'  a float hugging the anchored range
    ---@type 'inline'|'beside'|'far'|'cursor'
    position = 'inline',

    --- Which side of the anchored code inline prose sits on.
    ---
    --- 'above' by default: an anchor is usually the head of something -- a
    --- function signature, a class, an `if` -- and prose below it wedges itself
    --- between the head and the body, splitting the construct you are reading
    --- about. Above the anchor it reads as an introduction and leaves the code
    --- whole. Only applies when `position` is 'inline'.
    ---@type 'above'|'below'
    inline_side = 'above',

    --- Cap on a *float's* height, as a fraction of the screen. Inline prose has
    --- no limit -- the code moves out of its way instead.
    max_height = 0.4,

    --- Show `Tour 3/11 — The wire` in the winbar of the window the tour plays
    --- in. Off by default: the winbar is your layout, not ours. `tour.status()`
    --- returns the same string for a statusline.
    winbar = false,

    --- Syntax-highlight fenced code blocks in a step's description, using the
    --- Treesitter parser for the fence's language when one is installed.
    highlight_code = true,

    --- Experimental. Underline each identifier the step's prose names in
    --- backticks where it occurs in the step's scope, so the explanation's
    --- words are visibly wired to the code's. Cleared with the prose.
    link_terms = true,

    --- Experimental. While a step is showing, dim every line outside its scope
    --- (the enclosing function or class, or the surrounding paragraph), so the
    --- code the prose is about is the only code at full colour. Toggle it live
    --- with the `dim` mapping; `q` clears it along with the prose.
    dim = true,
  },
}

--- Optional. Merges into the defaults.
---@param opts table|nil
function M.setup(opts)
  M.config = vim.tbl_deep_extend('force', M.config, opts or {})
  require('tour.render').setup_highlights()
end

----------------------------------------------------------------------
-- Public API
----------------------------------------------------------------------

--- Start a tour. With no name, opens the picker.
---@param name string|nil
function M.start(name)
  if name and name ~= '' then
    return require('tour.session').start_by_name(name)
  end
  require('tour.picker').open()
end

--- Go back to the step you are on.
function M.here()
  require('tour.session').here()
end

function M.next()
  require('tour.session').next()
end

function M.prev()
  require('tour.session').prev()
end

function M.next_stage()
  require('tour.session').next_stage()
end

function M.prev_stage()
  require('tour.session').prev_stage()
end

---@param n integer
function M.goto_step(n)
  require('tour.session').goto_step(n)
end

function M.stop()
  require('tour.session').stop()
end

--- Pick any step of the active tour and jump to it.
function M.list()
  local session = require 'tour.session'
  local state = session.current()
  if not state then
    return vim.notify('[tour] no tour is active', vim.log.levels.WARN)
  end
  local items = {}
  for i, step in ipairs(state.tour.steps) do
    items[i] = { index = i, step = step }
  end
  vim.ui.select(items, {
    prompt = state.tour.title .. ':',
    format_item = function(item)
      local label = item.step.title
      if not label or label == '' then
        label = (vim.split(item.step.description, '\n', { plain = true })[1] or ''):gsub('[`*_#]', '')
      end
      return string.format('%2d. %s  (%s)', item.index, vim.trim(label), item.step.file)
    end,
  }, function(choice)
    if choice then
      session.goto_step(choice.index)
    end
  end)
end

--- Follow a link in the current step's prose.
---@param index integer|nil
function M.follow(index)
  require('tour.session').follow(index)
end

--- Open the current step's prose in a real, focusable window.
function M.open_prose()
  require('tour.session').open_prose()
end

--- Send every step of the active tour to the quickfix list.
function M.quickfix()
  local n = require('tour.session').to_quickfix()
  if n > 0 then
    vim.cmd 'copen'
  end
end

--- Review tours: the step's file before and after, side by side.
function M.toggle_diff()
  require('tour.session').toggle_split()
end

--- Review tours: every hunk of the diff in the quickfix list, with the steps
--- that explain it.
function M.changes()
  if require('tour.session').changes_quickfix() > 0 then
    vim.cmd 'copen'
  end
end

--- The map of the active tour: what it covers, where you are, and a way to
--- jump to any stage.
function M.map()
  require('tour.session').open_map()
end

--- `Tour 3/11 — The wire`, for a statusline. Empty when no tour is playing.
---@return string
function M.status()
  return require('tour.session').status()
end

--- Resolve every anchor of every tour without playing them.
---
--- Headless this prints a report and exits non-zero on failure, which is how an
--- agent verifies a tour it just wrote:
---   `nvim --headless -c 'TourCheck' -c 'qall'`
---@param name string|nil
function M.check(name)
  return require('tour.check').command(name)
end

--- Names usable with `:Tour {name}`.
---@return string[]
function M.names()
  local out = {}
  for _, entry in ipairs(require('tour.session').discover()) do
    out[#out + 1] = entry.name
  end
  return out
end

return M
