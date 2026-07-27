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

  t.it('derives every group the renderer asks for', function()
    local g = theme.groups(dark, 'card')
    for _, name in ipairs {
      'TourFloat',
      'TourFloatBorder',
      'TourRail',
      'TourTitle',
      'TourFooter',
      'TourBold',
      'TourItalic',
      'TourCode',
      'TourLink',
      'TourAnchorLine',
      'TourHighlight',
      'TourSign',
      'TourVirtText',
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
