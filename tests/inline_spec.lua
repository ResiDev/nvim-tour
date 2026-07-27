local t = require 'tests.runner'
local inline = require 'tour.inline'
local eq, contains, truthy, falsy = t.expect.eq, t.expect.contains, t.expect.truthy, t.expect.falsy

--- Flatten chunk lists back into plain strings, which is what a reader sees.
local function text_of(lines)
  return vim.tbl_map(function(chunks)
    return table.concat(vim.tbl_map(function(c)
      return c[1]
    end, chunks))
  end, lines)
end

local function hl_of(chunks, want)
  for _, chunk in ipairs(chunks) do
    if chunk[2] == want then
      return chunk[1]
    end
  end
end

t.describe('inline: markdown segments', function()
  t.it('leaves plain text alone', function()
    eq(inline.segments('just words', 'Base'), { { 'just words', 'Base' } })
  end)

  t.it('marks code spans and drops the backticks', function()
    local segs = inline.segments('the `stats` field', 'Base')
    eq(segs, { { 'the ', 'Base' }, { 'stats', 'TourCode' }, { ' field', 'Base' } })
  end)

  t.it('marks bold and drops the asterisks', function()
    local segs = inline.segments('ships **raw accumulators** only', 'Base')
    eq(hl_of(segs, 'TourBold'), 'raw accumulators')
    eq(table.concat(vim.tbl_map(function(c)
      return c[1]
    end, segs)), 'ships raw accumulators only')
  end)

  t.it('marks italics', function()
    eq(hl_of(inline.segments('what it is *not*: state', 'Base'), 'TourItalic'), 'not')
  end)

  t.it('does not treat snake_case as emphasis', function()
    -- `virt_text` and `snake_case` are far more common in these tours than
    -- underscore italics, so underscores are never markup.
    eq(inline.segments('set virt_text on the extmark', 'Base'), { { 'set virt_text on the extmark', 'Base' } })
  end)

  t.it('does not treat a lone asterisk as emphasis', function()
    eq(inline.segments('a * b * c', 'Base'), { { 'a * b * c', 'Base' } })
  end)

  t.it('leaves markup inside a code span alone', function()
    local segs = inline.segments('call `a ** b` here', 'Base')
    eq(hl_of(segs, 'TourCode'), 'a ** b')
    falsy(hl_of(segs, 'TourBold'))
  end)

  t.it('handles an unclosed marker without dropping text', function()
    local segs = inline.segments('an unclosed `span', 'Base')
    eq(table.concat(vim.tbl_map(function(c)
      return c[1]
    end, segs)), 'an unclosed `span')
  end)
end)

t.describe('inline: wrapping', function()
  t.it('wraps to the given width', function()
    local segs = { { 'one two three four five six seven', 'Base' } }
    local lines = text_of(inline.wrap_segments(segs, 13, ''))
    for _, line in ipairs(lines) do
      truthy(#line <= 13, 'line too long: ' .. line)
    end
    eq(table.concat(lines, ' '), 'one two three four five six seven')
  end)

  t.it('carries a highlighted span across a wrap boundary', function()
    -- The span starts mid-line and continues onto the next one.
    local segs = { { 'aaaa ', 'Base' }, { 'bbbb cccc dddd', 'TourCode' } }
    local lines = inline.wrap_segments(segs, 10, '')
    eq(#lines, 2)
    eq(hl_of(lines[1], 'Base'), 'aaaa ')
    eq(hl_of(lines[1], 'TourCode'), 'bbbb')
    eq(hl_of(lines[2], 'TourCode'), 'cccc dddd')
  end)

  t.it('never separates punctuation from the emphasis it follows', function()
    -- `*not*:` renders as "not:" -- the markup is invisible to the reader, so it
    -- must be invisible to the line breaker too.
    local lines = text_of(inline.wrap_segments(inline.segments('it is *not*: a state', 'Base'), 40, ''))
    eq(lines, { 'it is not: a state' })
  end)

  t.it('applies a hanging indent to continuation lines', function()
    local lines = text_of(inline.wrap_segments({ { 'alpha beta gamma', 'Base' } }, 11, '  '))
    eq(lines[2]:sub(1, 2), '  ')
  end)

  t.it('never starts a wrapped line with a space', function()
    local lines = text_of(inline.wrap_segments({ { 'aaaaa bbbbb ccccc', 'Base' } }, 6, ''))
    for _, line in ipairs(lines) do
      falsy(line:match '^ ')
    end
  end)
end)

t.describe('inline: body layout', function()
  t.it('keeps blank lines as paragraph breaks', function()
    local lines = text_of(inline.body_lines('first\n\nsecond', 40))
    eq(lines, { 'first', '', 'second' })
  end)

  t.it('renders list markers and hangs the continuation', function()
    local lines = text_of(inline.body_lines('- alpha beta gamma delta', 12))
    eq(lines[1]:sub(1, 2), '- ')
    eq(lines[2]:sub(1, 2), '  ')
  end)

  t.it('strips heading hashes and bolds the text', function()
    local lines = inline.body_lines('## A heading', 40)
    eq(text_of(lines), { 'A heading' })
    eq(hl_of(lines[1], 'TourBold'), 'A heading')
  end)

  t.it('renders a blockquote with a gutter bar', function()
    local lines = text_of(inline.body_lines('> something broke', 40))
    truthy(vim.startswith(lines[1], '▌ '), lines[1])
    contains(lines[1], 'something broke')
  end)

  t.it('renders a horizontal rule at full width', function()
    eq(text_of(inline.body_lines('---', 8)), { '────────' })
  end)

  t.it('drops fence markers but keeps the code verbatim', function()
    local lines = text_of(inline.body_lines('```lua\nlocal x = 1\n```', 40))
    eq(lines, { 'local x = 1' })
  end)
end)

t.describe('inline: block assembly', function()
  local function build(opts)
    return inline.build(vim.tbl_extend('force', {
      title = 'Step 1/10 — The wire',
      body = 'Ships **raw accumulators**.',
      footer = ']t next  [t prev  q close',
      width = 40,
      indent = '',
      border = 'rounded',
    }, opts or {}))
  end

  t.it('draws a box with the title and footer on the borders', function()
    local lines = text_of(build())
    truthy(vim.startswith(lines[1], '╭'), lines[1])
    contains(lines[1], 'Step 1/10 — The wire')
    truthy(vim.startswith(lines[#lines], '╰'), lines[#lines])
    contains(lines[#lines], ']t next')
  end)

  t.it('makes every line the same display width', function()
    local lines = text_of(build { body = 'short\n\na much longer line that will need to be wrapped somewhere' })
    local first = vim.fn.strdisplaywidth(lines[1])
    for i, line in ipairs(lines) do
      eq(vim.fn.strdisplaywidth(line), first, 'line ' .. i .. ': ' .. line)
    end
  end)

  t.it('indents the whole block to sit under the anchored code', function()
    local lines = text_of(build { indent = '    ' })
    for _, line in ipairs(lines) do
      eq(line:sub(1, 4), '    ')
    end
  end)

  t.it('honours the border style', function()
    truthy(vim.startswith(text_of(build { border = 'double' })[1], '╔'))
    truthy(vim.startswith(text_of(build { border = 'single' })[1], '┌'))
  end)

  t.it('falls back to a rounded border for an unknown style', function()
    truthy(vim.startswith(text_of(build { border = { '', '', '' } })[1], '╭'))
  end)

  t.it('survives a body with no text at all', function()
    local lines = build { body = '' }
    truthy(#lines >= 2)
  end)
end)
