--- Colours derived from whatever colorscheme is loaded.
---
--- The inline block sits *inside* your buffer, so it must not look like a
--- floating window borrowed from somewhere else. Instead of linking to
--- `NormalFloat` -- a different surface, usually a different black -- every
--- colour here is mixed from the `Normal` highlight and one accent taken from
--- the colorscheme itself. The block ends up reading as a raised card on the
--- page you are already looking at.
---
--- Transparent setups are respected: if `Normal` has no background, neither do
--- we, and the block is drawn with borders and accents alone.

local M = {}

----------------------------------------------------------------------
-- Colour maths (pure)
----------------------------------------------------------------------

---@param n integer 24-bit colour
---@return integer, integer, integer
function M.to_rgb(n)
  return math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256
end

---@return integer
function M.from_rgb(r, g, b)
  local function clamp(v)
    return math.max(0, math.min(255, math.floor(v + 0.5)))
  end
  return clamp(r) * 65536 + clamp(g) * 256 + clamp(b)
end

--- Mix `alpha` of `top` over `bottom`.
---@param top integer
---@param bottom integer
---@param alpha number 0..1
---@return integer
function M.blend(top, bottom, alpha)
  local tr, tg, tb = M.to_rgb(top)
  local br, bg, bb = M.to_rgb(bottom)
  return M.from_rgb(br + (tr - br) * alpha, bg + (tg - bg) * alpha, bb + (tb - bb) * alpha)
end

--- Perceived brightness, 0..1. Used to decide which way a tint should go.
---@param n integer
---@return number
function M.luminance(n)
  local r, g, b = M.to_rgb(n)
  return (0.299 * r + 0.587 * g + 0.114 * b) / 255
end

----------------------------------------------------------------------
-- Reading the colorscheme
----------------------------------------------------------------------

---@return table
local function hl(name)
  local ok, def = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return ok and def or {}
end

--- First group in `names` that defines a foreground.
---@param names string[]
---@return integer|nil
local function first_fg(names)
  for _, name in ipairs(names) do
    local def = hl(name)
    if def.fg then
      return def.fg
    end
  end
end

--- The palette the highlight groups are built from.
---@return table
function M.palette()
  local normal = hl 'Normal'
  local dark = vim.o.background == 'dark'

  local bg = normal.bg
  local fg = normal.fg or (dark and 0xd0d0d0 or 0x303030)

  -- The one saturated colour we borrow, for the title, the rail and the anchor.
  local accent = first_fg { '@markup.heading', 'Title', 'Function', '@function', 'Identifier', 'Directory' }
    or (dark and 0x7aa2f7 or 0x2a5db0)

  local muted = first_fg { 'Comment', 'NonText' } or M.blend(fg, bg or (dark and 0x000000 or 0xffffff), 0.45)
  local code = first_fg { '@markup.raw', 'String', '@string' } or accent
  local error_fg = first_fg { 'DiagnosticError', 'ErrorMsg' } or (dark and 0xdb4b4b or 0xb02a2a)
  -- The two ends of the drift ramp. Every colorscheme defines the diagnostic
  -- groups, and they already carry "worse" and "fine" in the reader's head.
  local warn_fg = first_fg { 'DiagnosticWarn', 'WarningMsg' } or (dark and 0xe0af68 or 0xb8860b)
  local ok_fg = first_fg { 'DiagnosticOk', 'DiagnosticHint', 'String' } or (dark and 0x9ece6a or 0x3a7a33)

  -- What a diff is drawn in: the scheme's own added/removed colours, which
  -- every modern scheme defines for gitsigns and friends.
  local added = first_fg { 'Added', 'diffAdded', 'GitSignsAdd', 'DiffAdd' } or ok_fg
  local removed = first_fg { 'Removed', 'diffRemoved', 'GitSignsDelete', 'DiffDelete' } or error_fg

  return {
    bg = bg,
    fg = fg,
    added = added,
    removed = removed,
    accent = accent,
    muted = muted,
    code = code,
    error = error_fg,
    warn = warn_fg,
    ok = ok_fg,
    dark = dark,
  }
end

----------------------------------------------------------------------
-- Building the highlight groups
----------------------------------------------------------------------

--- Compute every `Tour*` highlight from a palette.
---
--- Split out from `apply` so it can be tested without touching the editor.
---@param p table palette
---@param style 'card'|'rail'|'plain'
---@return table<string, table>
function M.groups(p, style)
  local groups = {}

  -- Without a Normal background we are on a transparent colorscheme; adding one
  -- would punch an opaque hole in the terminal, so we simply do not.
  local card = p.bg and M.blend(p.fg, p.bg, p.dark and 0.06 or 0.04) or nil
  local raised = p.bg and M.blend(p.fg, p.bg, p.dark and 0.13 or 0.09) or nil
  local base = p.bg or 0x000000

  local function on_card(def)
    if card and style ~= 'rail' then
      def.bg = def.bg or card
    end
    return def
  end

  groups.TourFloat = on_card {}
  groups.TourFloatBorder = on_card { fg = M.blend(p.fg, base, 0.24) }
  groups.TourRail = on_card { fg = M.blend(p.accent, base, 0.65) }
  groups.TourTitle = on_card { fg = p.accent, bold = true }
  -- Two tones: the labels sit at the colorscheme's own muted colour -- quiet,
  -- but no quieter than a comment, which is the floor of readable -- and the
  -- keys a notch firmer, so a glance finds the thing to press.
  groups.TourFooter = on_card { fg = p.muted, italic = true }
  groups.TourFooterKey = on_card { fg = M.blend(p.fg, base, 0.80) }

  groups.TourBold = on_card { fg = M.blend(p.fg, base, 1.0), bold = true }
  groups.TourItalic = on_card { italic = true }
  groups.TourCode = on_card { fg = p.code, bg = raised }
  groups.TourLink = on_card { fg = p.accent, underline = true }

  -- The anchor: a quiet tint across the line, a firmer one on the exact range.
  -- `Search` was far too loud for something that stays on screen for minutes.
  groups.TourAnchorLine = p.bg and { bg = M.blend(p.accent, p.bg, 0.07) } or {}
  groups.TourHighlight = p.bg and { bg = M.blend(p.accent, p.bg, 0.20), bold = true }
    or { fg = p.accent, bold = true }
  groups.TourSign = { fg = p.accent }
  groups.TourVirtText = { fg = M.blend(p.muted, base, 0.85), italic = true }

  -- A margin note sits at the end of a code line, so it must read as clearly
  -- not-code: italic, at the muted colour -- quiet, but readable, because
  -- unlike the summary it is content, not a reminder.
  groups.TourNote = { fg = p.muted, italic = true }

  -- A trail line is a sibling part folded to one line: same not-code voice as
  -- a margin note, and it must stay quieter than the full card beside it.
  groups.TourTrail = { fg = p.muted, italic = true }

  -- The stage map lives inside the card: visited and coming parts in the
  -- footer's quiet colour, the part you are on in the accent.
  groups.TourMap = on_card { fg = p.muted }
  groups.TourMapCurrent = on_card { fg = p.accent, bold = true }

  -- A term the prose names, where it occurs in the code. A tint plus the
  -- underline, in the same accent family as the anchor highlight but one notch
  -- lighter: the token keeps its syntax colour, and the wash reads the way an
  -- LSP reference highlight does -- "this word and the prose's word are the
  -- same word". Underline alone was tried first and disappears in most
  -- terminal setups.
  groups.TourTerm = p.bg and { bg = M.blend(p.accent, p.bg, 0.32), underline = true, sp = p.accent }
    or { fg = p.accent, underline = true, bold = true }

  -- Dimmed context: everything outside the step's scope, washed toward the
  -- background far enough to recede but not so far it becomes unreadable --
  -- the point is "look here first", not "there is nothing else".
  groups.TourDim = { fg = M.blend(p.fg, base, p.dark and 0.35 or 0.45) }

  groups.TourBroken = { fg = p.error, italic = true }
  groups.TourBrokenBg = p.bg and { bg = M.blend(p.error, p.bg, 0.14) } or { fg = p.error }

  -- Diagrams. The structure -- boxes, lines, lifelines -- stays quiet, a step
  -- above the card's border; what you can follow is in the accent, like a link;
  -- the node you are standing on is the one bold thing in the picture.
  groups.TourDiagramBox = on_card { fg = M.blend(p.fg, base, 0.45) }
  groups.TourDiagramEdge = on_card { fg = M.blend(p.fg, base, 0.55) }
  groups.TourDiagramLifeline = on_card { fg = M.blend(p.fg, base, 0.28) }
  groups.TourDiagramNode = on_card { fg = p.accent }
  groups.TourDiagramText = on_card { fg = M.blend(p.fg, base, 0.90) }
  groups.TourDiagramLabel = on_card { fg = p.muted, italic = true }
  groups.TourDiagramHint = on_card { fg = M.blend(p.muted, base, 0.75) }
  groups.TourDiagramHere =
    on_card { fg = p.accent, bold = true, bg = p.bg and M.blend(p.accent, card or p.bg, 0.16) or nil }

  -- Review tours draw their diff into the code: a wash on the lines the change
  -- touched, a firmer one on the part of a line that changed. A wash and not
  -- `DiffAdd`, which in many schemes is loud enough to drown the anchor.
  local added = p.added or (p.dark and 0x9ece6a or 0x3a7a33)
  local removed = p.removed or p.error
  if p.bg then
    groups.TourDiffAdd = { bg = M.blend(added, p.bg, 0.13) }
    groups.TourDiffAddText = { bg = M.blend(added, p.bg, 0.30) }
    groups.TourDiffDelete = { bg = M.blend(removed, p.bg, 0.13), fg = M.blend(p.fg, p.bg, 0.75) }
    groups.TourDiffDeleteText = { bg = M.blend(removed, p.bg, 0.30), fg = M.blend(p.fg, p.bg, 0.85) }
  else
    groups.TourDiffAdd = { fg = added }
    groups.TourDiffAddText = { fg = added, bold = true, underline = true }
    groups.TourDiffDelete = { fg = removed }
    groups.TourDiffDeleteText = { fg = removed, bold = true, strikethrough = true }
  end
  groups.TourDiffAddSign = { fg = added }
  groups.TourDiffDeleteSign = { fg = removed }

  -- How far a `text` anchor drifted, worst to best. A ramp rather than four
  -- unrelated colours: `DiagnosticInfo` would be the obvious fourth diagnostic
  -- group, but it is blue in most schemes and would break the red-to-green
  -- reading. The middle two are mixed instead, so the scale stays monotonic in
  -- whatever palette is loaded.
  --
  -- Defaulted here rather than assumed, because `groups` takes any palette --
  -- one built by hand for a test need not carry every key.
  local warn = p.warn or M.blend(0xe0af68, p.error, 0.5)
  local ok = p.ok or (p.dark and 0x9ece6a or 0x3a7a33)
  groups.TourDrift1 = on_card { fg = p.error }
  groups.TourDrift2 = on_card { fg = M.blend(warn, p.error, 0.5) }
  groups.TourDrift3 = on_card { fg = warn }
  groups.TourDrift4 = on_card { fg = ok }

  return groups
end

--- Define the highlight groups, and keep them in step with `:colorscheme`.
---@param style string|nil
function M.apply(style)
  local groups = M.groups(M.palette(), style or 'card')
  for name, def in pairs(groups) do
    -- `default = true` so an explicit user definition still wins.
    def.default = true
    pcall(vim.api.nvim_set_hl, 0, name, def)
  end

  if not M._augroup then
    M._augroup = vim.api.nvim_create_augroup('TourTheme', { clear = true })
    vim.api.nvim_create_autocmd('ColorScheme', {
      group = M._augroup,
      callback = function()
        vim.schedule(function()
          M.apply(require('tour').config.ui.style)
        end)
      end,
    })
  end
end

return M
