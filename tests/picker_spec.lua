local t = require 'tests.runner'
local picker = require 'tour.picker'
local eq, truthy, falsy = t.expect.eq, t.expect.truthy, t.expect.falsy

t.describe('picker: relative time', function()
  local NOW = 1000000

  t.it('says just now under a minute', function()
    eq(picker.relative_time(NOW - 5, NOW), 'just now')
    eq(picker.relative_time(NOW - 59, NOW), 'just now')
  end)

  t.it('counts minutes, hours, days and weeks', function()
    eq(picker.relative_time(NOW - 60, NOW), '1m ago')
    eq(picker.relative_time(NOW - 20 * 60, NOW), '20m ago')
    eq(picker.relative_time(NOW - 2 * 3600, NOW), '2h ago')
    eq(picker.relative_time(NOW - 3 * 86400, NOW), '3d ago')
    eq(picker.relative_time(NOW - 21 * 86400, NOW), '3w ago')
  end)

  t.it('does not go backwards for a file from the future', function()
    eq(picker.relative_time(NOW + 500, NOW), 'just now')
  end)
end)

t.describe('picker: rows', function()
  local NOW = 1000000
  local function entry(over)
    return vim.tbl_extend('force', {
      name = 'why-stats-are-raw',
      path = '/x/.tours/why-stats-are-raw.tour',
      mtime = NOW - 20 * 60,
      tour = { title = 'Where collection stats get computed', steps = { {}, {}, {} } },
    }, over or {})
  end

  t.it('leads with the name, then the title, age and step count', function()
    local row = picker.row(entry(), NOW)
    truthy(row:find('why%-stats%-are%-raw'))
    truthy(row:find('Where collection stats get computed', 1, true))
    truthy(row:find('20m ago', 1, true))
    truthy(row:find('3 steps', 1, true))
  end)

  t.it('does not pluralise a single step', function()
    local row = picker.row(entry { tour = { title = 'T', steps = { {} } } }, NOW)
    truthy(row:find('1 step', 1, true))
    falsy(row:find('1 steps', 1, true))
  end)

  t.it('shows an unparseable tour rather than hiding it', function()
    -- Built by hand: `vim.tbl_extend` drops nil, so it cannot clear `tour`.
    local row = picker.row({
      name = 'why-stats-are-raw',
      path = '/x/.tours/why-stats-are-raw.tour',
      mtime = NOW - 20 * 60,
      err = 'invalid JSON',
    }, NOW)
    truthy(row:find('why%-stats%-are%-raw'))
    truthy(row:find('will not parse', 1, true))
  end)
end)

t.describe('picker: selection', function()
  local selected = picker._internal.selected

  t.it('falls back to the row under the cursor', function()
    local rows, explicit = selected({}, nil, 4)
    eq(rows, { 4 })
    falsy(explicit)
  end)

  t.it('takes scattered marks made with x', function()
    local rows, explicit = selected({ [2] = true, [5] = true }, nil, 9)
    eq(rows, { 2, 5 })
    truthy(explicit)
  end)

  t.it('takes a contiguous range anchored with v', function()
    eq(selected({}, 2, 5), { 2, 3, 4, 5 })
    -- The anchor may be below the cursor.
    eq(selected({}, 5, 2), { 2, 3, 4, 5 })
  end)

  t.it('unions a range with scattered marks', function()
    eq(selected({ [8] = true }, 2, 3), { 2, 3, 8 })
  end)

  t.it('does not double up where a mark falls inside the range', function()
    eq(selected({ [3] = true }, 2, 4), { 2, 3, 4 })
  end)

  t.it('ignores the cursor once anything is explicitly selected', function()
    local rows = selected({ [1] = true }, nil, 7)
    eq(rows, { 1 })
  end)
end)

t.describe('picker: ordering on disk', function()
  local session = require 'tour.session'
  local repo = vim.fn.tempname()

  local function write(name, tbl, mtime)
    vim.fn.mkdir(repo .. '/.tours', 'p')
    local path = repo .. '/.tours/' .. name .. '.tour'
    vim.fn.writefile({ type(tbl) == 'string' and tbl or vim.json.encode(tbl) }, path)
    if mtime then
      vim.uv.fs_utime(path, mtime, mtime)
    end
    return path
  end

  local function step()
    return { file = 'src.lua', text = 'local M = {}', description = 'd' }
  end

  local function in_repo(fn)
    local cwd = vim.fn.getcwd()
    vim.cmd('cd ' .. vim.fn.fnameescape(repo))
    local ok, err = pcall(fn)
    vim.cmd('cd ' .. vim.fn.fnameescape(cwd))
    if not ok then
      error(err)
    end
  end

  t.it('lists the newest playable tour first, with broken ones below', function()
    local now = os.time()
    write('old', { title = 'Oldest', steps = { step() } }, now - 3600)
    write('new', { title = 'Newest', steps = { step() } }, now - 60)
    write('mid', { title = 'Middle', steps = { step() } }, now - 600)
    -- Written most recently of all, and still must not take the cursor.
    write('bad', 'not json at all', now)

    in_repo(function()
      local entries = picker.entries()
      eq(#entries, 4)
      eq(
        vim.tbl_map(function(e)
          return e.name
        end, entries),
        { 'new', 'mid', 'old', 'bad' }
      )
      truthy(entries[1].tour)
      falsy(entries[4].tour)
      truthy(entries[4].err)
    end)
  end)

  t.it('refuses to delete anything outside the tour directory', function()
    local outside = vim.fn.tempname() .. '.tour'
    vim.fn.writefile({ '{}' }, outside)
    in_repo(function()
      local deleted, errors = session.delete { outside, '/etc/passwd' }
      eq(deleted, 0)
      eq(#errors, 2)
    end)
    truthy(vim.uv.fs_stat(outside), 'the file outside the tour dir must survive')
  end)

  t.it('deletes a tour inside the directory and drops it from the list', function()
    in_repo(function()
      local before = #picker.entries()
      local deleted, errors = session.delete { repo .. '/.tours/mid.tour' }
      eq(deleted, 1)
      eq(#errors, 0)
      eq(#picker.entries(), before - 1)
    end)
  end)
end)
