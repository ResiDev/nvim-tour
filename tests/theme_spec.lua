local t = require 'tests.runner'
local theme = require 'tour.theme'
local inline = require 'tour.inline'
local eq, truthy, falsy = t.expect.eq, t.expect.truthy, t.expect.falsy

t.describe('theme: colour maths', function()
  t.it('round-trips rgb', function()
    eq({ theme.to_rgb(0x336699) }, { 0x33, 0x66, 0x99 })
    eq(theme.from_rgb(0x33, 0x66, 0x99), 0x336699)
  end)

  t.it('clamps out-of-range channels', function()
    eq(theme.from_rgb(-40, 300, 128), 0x00ff80)
  end)

  t.it('blends towards the top colour', function()
    eq(theme.blend(0xffffff, 0x000000, 0), 0x000000)
    eq(theme.blend(0xffffff, 0x000000, 1), 0xffffff)
    eq(theme.blend(0xffffff, 0x000000, 0.5), 0x808080)
  end)

  t.it('reports luminance', function()
    truthy(theme.luminance(0xffffff) > 0.99)
    truthy(theme.luminance(0x000000) < 0.01)
    truthy(theme.luminance(0x00ff00) > theme.luminance(0x0000ff))
  end)
end)

t.describe('theme: derived groups', function()
  local dark = { bg = 0x1a1b26, fg = 0xc0caf5, accent = 0x7aa2f7, muted = 0x565f89, code = 0x9ece6a, error = 0xdb4b4b, dark = true }
  local light = { bg = 0xfafafa, fg = 0x333333, accent = 0x2a5db0, muted = 0x999999, code = 0x448844, error = 0xcc0000, dark = false }

  t.it('tints the card off the buffer background, not off black', function()
    local g = theme.groups(dark, 'card')
    truthy(g.TourFloat.bg, 'card should have a background')
    -- Close to the buffer background: it is the same page, raised a little.
    local delta = math.abs(theme.luminance(g.TourFloat.bg) - theme.luminance(dark.bg))
    truthy(delta > 0, 'card must be distinguishable from the buffer')
    truthy(delta < 0.12, 'card must not read as a different surface, got ' .. delta)
  end)

  t.it('tints the same way on a light background', function()
    local g = theme.groups(light, 'card')
    local delta = math.abs(theme.luminance(g.TourFloat.bg) - theme.luminance(light.bg))
    truthy(delta > 0 and delta < 0.12, 'got ' .. delta)
  end)

  t.it('leaves the background alone when Normal is transparent', function()
    local g = theme.groups({ fg = 0xc0caf5, accent = 0x7aa2f7, muted = 0x565f89, code = 0x9ece6a, error = 0xdb4b4b, dark = true }, 'card')
    falsy(g.TourFloat.bg, 'a transparent colorscheme must stay transparent')
    truthy(g.TourFloatBorder.fg, 'borders still need a colour')
  end)

  t.it('gives the rail style no background at all', function()
    local g = theme.groups(dark, 'rail')
    falsy(g.TourFloat.bg)
    truthy(g.TourRail.fg)
  end)

  t.it('keeps the anchor highlight quiet rather than search-loud', function()
    local g = theme.groups(dark, 'card')
    -- The old default linked to Search. Both anchor tints must stay close to the
    -- buffer background, because they sit on screen for minutes.
    truthy(math.abs(theme.luminance(g.TourAnchorLine.bg) - theme.luminance(dark.bg)) < 0.08)
    truthy(math.abs(theme.luminance(g.TourHighlight.bg) - theme.luminance(dark.bg)) < 0.20)
    -- ...and the line wash must be quieter than the range tint.
    truthy(theme.luminance(g.TourAnchorLine.bg) < theme.luminance(g.TourHighlight.bg))
  end)

  t.it('keeps the footer readable: labels at muted, keys a notch firmer', function()
    local g = theme.groups(dark, 'card')
    -- The muted colour is the floor of readable -- the footer must not be
    -- washed out any further than a comment is.
    eq(g.TourFooter.fg, dark.muted)
    truthy(theme.luminance(g.TourFooterKey.fg) > theme.luminance(g.TourFooter.fg))
  end)

  t.it('derives every group the renderer asks for', function()
    local g = theme.groups(dark, 'card')
    for _, name in ipairs {
      'TourFloat',
      'TourFloatBorder',
      'TourRail',
      'TourTitle',
      'TourFooter',
      'TourFooterKey',
      'TourBold',
      'TourItalic',
      'TourCode',
      'TourLink',
      'TourAnchorLine',
      'TourHighlight',
      'TourSign',
      'TourVirtText',
      'TourNote',
      'TourBroken',
      'TourBrokenBg',
    } do
      truthy(g[name], 'missing ' .. name)
    end
  end)
end)

t.describe('inline: links', function()
  t.it('renders the label and hides the target', function()
    local text, targets = inline.strip_links 'see [the parser](lua/tour/parse.lua) for this'
    eq(targets, { 'lua/tour/parse.lua' })
    eq(text:gsub('[\1\2]', ''), 'see the parser for this')
  end)

  t.it('marks link labels in the rendered segments', function()
    local segs = inline.segments('see [the parser](lua/tour/parse.lua) now', 'Base')
    local found
    for _, seg in ipairs(segs) do
      if seg[2] == 'TourLink' then
        found = seg[1]
      end
    end
    eq(found, 'the parser')
  end)

  t.it('collects several targets in order', function()
    local _, targets = inline.strip_links '[a](one.lua) and [b](two.lua)'
    eq(targets, { 'one.lua', 'two.lua' })
  end)

  t.it('leaves a bare bracket alone', function()
    local text, targets = inline.strip_links 'array[0] is fine'
    eq(text, 'array[0] is fine')
    eq(targets, {})
  end)
end)

t.describe('inline: fenced code', function()
  local function text_of(lines)
    return vim.tbl_map(function(chunks)
      return table.concat(vim.tbl_map(function(c)
        return c[1]
      end, chunks))
    end, lines)
  end

  t.it('keeps the code verbatim whether or not a parser exists', function()
    local body = '```lua\nlocal x = 1\nreturn x\n```'
    eq(text_of(inline.body_lines(body, 40, { highlight_code = false })), { 'local x = 1', 'return x' })
    eq(text_of(inline.body_lines(body, 40, { highlight_code = true })), { 'local x = 1', 'return x' })
  end)

  t.it('splits highlighted code into more than one chunk when a parser exists', function()
    local highlighted = inline.highlight_code('local x = 1', 'lua')
    if highlighted then
      truthy(#highlighted[1] > 1, 'expected several highlight chunks')
      local text = table.concat(vim.tbl_map(function(c)
        return c[1]
      end, highlighted[1]))
      eq(text, 'local x = 1')
    end
  end)

  t.it('returns nil for a language with no parser', function()
    falsy(inline.highlight_code('whatever', 'definitely-not-a-language'))
  end)

  t.it('renders an unterminated fence rather than dropping it', function()
    eq(text_of(inline.body_lines('```lua\nlocal x = 1', 40)), { 'local x = 1' })
  end)
end)

t.describe('render: drift banding', function()
  local render = require 'tour.render'

  t.it('says nothing about an exact match', function()
    -- Silence is the signal: a badge on every step stops being read.
    falsy(render.drift { line = 1, confidence = 1 })
  end)

  t.it('says nothing when the anchor was not `text`', function()
    falsy(render.drift { line = 1, via = 'pattern' })
    falsy(render.drift(nil))
  end)

  t.it('bands the scale from the floor upwards', function()
    eq(render.drift({ confidence = 0.95 }).hl, 'TourDrift4')
    eq(render.drift({ confidence = 0.9 }).hl, 'TourDrift4')
    eq(render.drift({ confidence = 0.85 }).hl, 'TourDrift3')
    eq(render.drift({ confidence = 0.8 }).hl, 'TourDrift3')
    eq(render.drift({ confidence = 0.75 }).hl, 'TourDrift2')
    eq(render.drift({ confidence = 0.7 }).hl, 'TourDrift2')
    eq(render.drift({ confidence = 0.65 }).hl, 'TourDrift1')
  end)

  t.it('reports the score as a percentage', function()
    eq(render.drift({ confidence = 0.824 }).label, 'drifted 82%')
  end)

  t.it('gives the evidence only when there is drift to explain', function()
    falsy(render.drift_note(nil, 'a', 'b'))
    falsy(render.drift_note({ label = 'drifted 80%', hl = 'x' }, nil, 'b'))
    local note = render.drift_note({ label = 'drifted 80%', hl = 'x' }, 'expected line', 'found line')
    truthy(note:find('expected line', 1, true))
    truthy(note:find('found line', 1, true))
  end)
end)

t.describe('theme: the drift ramp', function()
  t.it('derives four distinct colours from the colorscheme', function()
    local groups = theme.groups(theme.palette(), 'card')
    local seen = {}
    for i = 1, 4 do
      local def = groups['TourDrift' .. i]
      truthy(def and def.fg)
      falsy(seen[def.fg])
      seen[def.fg] = true
    end
  end)

  t.it('runs the ramp from the error colour to the ok colour', function()
    local p = theme.palette()
    local groups = theme.groups(p, 'card')
    eq(groups.TourDrift1.fg, p.error)
    eq(groups.TourDrift3.fg, p.warn)
    eq(groups.TourDrift4.fg, p.ok)
  end)
end)

t.describe('inline: the drift badge', function()
  local function text_of(lines, row)
    local out = {}
    for _, chunk in ipairs(lines[row]) do
      out[#out + 1] = chunk[1]
    end
    return table.concat(out)
  end

  local BASE = { title = 'Step 1/3 — The wire', body = 'prose', width = 40, indent = '', border = 'rounded' }

  t.it('leaves the border alone when there is no drift', function()
    local lines = inline.build(BASE)
    falsy(text_of(lines, 1):find 'drifted')
  end)

  t.it('puts the badge on the top border in its own highlight', function()
    local opts = vim.tbl_extend('force', BASE, { drift = { label = 'drifted 82%', hl = 'TourDrift3' } })
    local lines = inline.build(opts)
    truthy(text_of(lines, 1):find('drifted 82%', 1, true))
    local badged = false
    for _, chunk in ipairs(lines[1]) do
      if chunk[2] == 'TourDrift3' then
        badged = true
      end
    end
    truthy(badged)
  end)

  t.it('keeps the badged border the same width as an unbadged one', function()
    local plain = inline.build(BASE)
    local drifted = inline.build(vim.tbl_extend('force', BASE, {
      drift = { label = 'drifted 82%', hl = 'TourDrift3' },
    }))
    eq(vim.fn.strdisplaywidth(text_of(drifted, 1)), vim.fn.strdisplaywidth(text_of(plain, 1)))
  end)

  t.it('badges the rail style too, which has no top border', function()
    local opts = vim.tbl_extend('force', BASE, {
      style = 'rail',
      drift = { label = 'drifted 68%', hl = 'TourDrift1' },
    })
    truthy(text_of(inline.build(opts), 1):find('drifted 68%', 1, true))
  end)
end)

t.describe('render: footer hints', function()
  local render = require 'tour.render'

  t.it('teaches the essentials and points at `keys` for the rest', function()
    local footer = render.footer_text(80)
    for _, want in ipairs { 'L next', 'H prev', 'gz focus', 'g? keys', 'q close' } do
      truthy(footer:find(want, 1, true), 'missing ' .. want)
    end
    -- The conveniences live in the overlay now, not on every card's border.
    falsy(footer:find('link', 1, true))
    falsy(footer:find('gO open', 1, true))
    falsy(footer:find('g. here', 1, true))
  end)

  t.it('teaches the first key of an action that has several', function()
    local footer = render.footer_text(80)
    truthy(footer:find('L next', 1, true))
    falsy(footer:find(']t', 1, true))
  end)

  t.it('spells keycodes out rather than printing <CR>', function()
    eq(render.key_label '<CR>', 'Enter')
    falsy(render.footer_text(80):find('<CR>', 1, true))
  end)

  t.it('fits the width it is given, at every width', function()
    -- The hint is drawn into the border: one too many pushes the corner off the
    -- end and the box stops being a box.
    for width = 20, 80 do
      local footer = render.footer_text(width)
      if footer then
        truthy(
          vim.fn.strdisplaywidth(footer) <= width,
          string.format('footer is %d wide at width %d', vim.fn.strdisplaywidth(footer), width)
        )
      end
    end
  end)

  t.it('drops focus first in a narrow box, keeping the way to the overlay', function()
    -- `g? keys` is the escape hatch that teaches everything else, so it must
    -- outlive the stateful convenience.
    local footer = render.footer_text(44)
    truthy(footer:find('L next', 1, true))
    truthy(footer:find('g? keys', 1, true))
    falsy(footer:find('gz focus', 1, true))
  end)

  t.it('keeps the focus state when there is room for it', function()
    truthy(render.footer_text(56):find('gz focus', 1, true))
  end)

  t.it('gives up entirely rather than overflowing a hopeless width', function()
    falsy(render.footer_text(4))
  end)
end)

t.describe('render: the g? keys overlay', function()
  local render = require 'tour.render'

  t.it('lists every live mapping, all keys of each, keycodes spelled out', function()
    local lines = table.concat((render.keys_lines()), '\n')
    for _, want in ipairs {
      'L  ]t', -- both keys of an action, not just the first
      'H  [t',
      'J',
      'K',
      'Enter', -- <CR>, spelled for reading
      'gO',
      'g.',
      'gz',
      'g?',
      'q',
      'next part',
      'next stage',
      'follow a link',
      'dismiss the prose',
    } do
      truthy(lines:find(want, 1, true), 'missing ' .. want)
    end
    falsy(lines:find('<CR>', 1, true))
  end)

end)
