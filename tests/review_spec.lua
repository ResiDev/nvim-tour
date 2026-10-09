local t = require 'tests.runner'
local parse = require 'tour.parse'
local git = require 'tour.git'
local review = require 'tour.review'
local render = require 'tour.render'
local eq, contains, truthy, falsy = t.expect.eq, t.expect.contains, t.expect.truthy, t.expect.falsy

local has_git = vim.fn.executable 'git' == 1

--- A throwaway repo with two commits: `cache.lua` grows an eviction policy and
--- loses `clear`; `old.lua` is deleted; `new.lua` is added.
local function fixture()
  local repo = vim.fn.tempname()
  vim.fn.mkdir(repo, 'p')
  local function sh(args)
    local obj = vim.system(vim.list_extend({ 'git', '-C', repo }, args), { text = true }):wait()
    assert(obj.code == 0, obj.stderr)
  end
  sh { 'init', '-q' }
  sh { 'config', 'user.email', 't@t' }
  sh { 'config', 'user.name', 't' }
  sh { 'config', 'commit.gpgsign', 'false' }
  vim.fn.writefile({
    'local M = {}',
    'local store = {}',
    'function M.get(key)',
    '  return store[key]',
    'end',
    '',
    '-- kept',
    'function M.clear()',
    '  store = {}',
    'end',
    'return M',
  }, repo .. '/cache.lua')
  vim.fn.writefile({ 'return 1' }, repo .. '/old.lua')
  sh { 'add', '.' }
  sh { 'commit', '-qm', 'base' }
  vim.fn.writefile({
    'local M = {}',
    'local store = {}',
    'local limit = 100',
    'function M.get(key)',
    '  return store[key].value',
    'end',
    '',
    '-- kept',
    'return M',
  }, repo .. '/cache.lua')
  vim.fn.delete(repo .. '/old.lua')
  vim.fn.writefile({ 'return 2' }, repo .. '/new.lua')
  sh { 'add', '-A' }
  sh { 'commit', '-qm', 'change' }
  return repo, function(args)
    sh(args)
  end
end

local function tour(spec)
  local tr, err = parse.validate(spec)
  if not tr then
    error('expected a valid tour, got: ' .. err, 2)
  end
  return tr
end

t.describe('review: parsing', function()
  t.it('derives each anchor’s revision from its side', function()
    local tr = tour {
      title = 'x',
      diff = { base = 'main', head = 'feature' },
      steps = {
        { file = 'a.lua', line = 1, description = 'new' },
        {
          file = 'a.lua',
          line = 1,
          side = 'old',
          description = 'old',
          diagram = {
            kind = 'calls',
            root = { label = 'a', file = 'a.lua', line = 1, children = { { label = 'b', file = 'b.lua', line = 1, side = 'new' } } },
          },
        },
      },
    }
    eq(tr.diff.base, 'main')
    eq(tr.steps[1].rev, 'feature')
    eq(tr.steps[2].rev, 'main')
    local nodes = require('tour.diagram').nodes(tr.steps[2].diagram)
    eq(nodes[1].rev, 'main') -- inherits the step's side
    eq(nodes[2].rev, 'feature') -- or names its own
  end)

  t.it('reads the working tree when head is left out', function()
    local tr = tour { title = 'x', diff = { base = 'HEAD' }, steps = { { file = 'a', line = 1, description = 'd' } } }
    eq(tr.steps[1].rev, nil)
  end)

  t.it('rejects side outside a review tour, and bad diffs', function()
    local _, err = parse.validate { title = 'x', steps = { { file = 'a', line = 1, side = 'old', description = 'd' } } }
    contains(err, 'review tour')
    _, err = parse.validate { title = 'x', diff = { head = 'x' }, steps = { { file = 'a', line = 1, description = 'd' } } }
    contains(err, 'diff.base')
    _, err = parse.validate {
      title = 'x',
      diff = { base = 'x' },
      steps = { { file = 'a', line = 1, side = 'left', description = 'd' } },
    }
    contains(err, '"old" or "new"')
    _, err = parse.validate { title = 'x', diff = { base = 'x', ignore = 'a' }, steps = { { file = 'a', description = 'd' } } }
    contains(err, 'diff.ignore')
  end)
end)

t.describe('review: ignore', function()
  t.it('matches a path, a file name, or anything under a directory', function()
    local d = { ignore = { '*.lock', 'docs/*', 'gen', './vendor/' } }
    truthy(review.ignored(d, 'Cargo.lock'))
    truthy(review.ignored(d, 'sub/yarn.lock'))
    truthy(review.ignored(d, 'docs/a.md'))
    truthy(review.ignored(d, 'docs/api/index.md'))
    truthy(review.ignored(d, 'gen/x.lua'))
    truthy(review.ignored(d, 'vendor/lib/a.c'))
    truthy(review.ignored(d, '.tours/x.tour'))
    falsy(review.ignored(d, 'src/docs.lua'))
    falsy(review.ignored(d, 'generated.lua'))
  end)
end)

t.describe('review: hunks', function()
  t.it('matches git’s unified numbering', function()
    local h = git.hunks({ 'a', 'b', 'c' }, { 'a', 'B', 'c', 'd' })
    eq(h, {
      { old_start = 2, old_count = 1, new_start = 2, new_count = 1 },
      { old_start = 3, old_count = 0, new_start = 4, new_count = 1 },
    })
    eq(git.hunks({}, { 'x' }), { { old_start = 0, old_count = 0, new_start = 1, new_count = 1 } })
    eq(git.hunks({ 'x' }, { 'x' }), {})
  end)

  t.it('spans an empty side as the gap it sits in', function()
    local h = { old_start = 3, old_count = 0, new_start = 4, new_count = 2 }
    eq({ git.span(h, 'old') }, { 3, 4 })
    eq({ git.span(h, 'new') }, { 4, 5 })
    eq({ git.span({ old_start = 0, old_count = 0, new_start = 1, new_count = 1 }, 'old') }, { 1, 1 })
  end)

  t.it('finds the changed middle of a line without splitting a character', function()
    eq({ render.common_ends('local limit = 100', 'local limit = 200') }, { 14, 2 })
    eq({ render.common_ends('a', 'a') }, { 1, 0 })
    -- é and è share a lead byte; the prefix must stop before it, not inside it.
    eq({ render.common_ends('café', 'cafè') }, { 3, 0 })
  end)

  t.it('splits file contents the way a buffer holds them', function()
    eq(git.split 'a\nb\n', { 'a', 'b' })
    eq(git.split 'a\r\nb', { 'a', 'b' })
    eq(git.split '', { '' })
  end)
end)

t.describe('review: against a repository', function()
  if not has_git then
    t.it('skipped: no git on PATH', function() end)
    return
  end
  local repo = fixture()

  t.it('reads files at a revision and lists the change', function()
    git.reset()
    eq(git.show(repo, 'HEAD~1', 'cache.lua')[8], 'function M.clear()')
    local _, err = git.show(repo, 'HEAD', 'old.lua')
    contains(err, 'does not exist at HEAD')
    _, err = git.resolve(repo, 'no-such-branch')
    contains(err, 'not a commit')
    local changes = git.changes(repo, 'HEAD~1', 'HEAD')
    eq(
      vim.tbl_map(function(c)
        return c.status .. ' ' .. c.path
      end, changes),
      { 'M cache.lua', 'A new.lua', 'D old.lua' }
    )
  end)

  t.it('resolves an old-side anchor against the base', function()
    local tr = tour {
      title = 'x',
      diff = { base = 'HEAD~1', head = 'HEAD' },
      steps = { { file = 'cache.lua', side = 'old', symbol = 'M.clear', description = 'gone' } },
    }
    local loc, err = require('tour.resolve').locate(tr.steps[1], repo)
    eq(err, nil)
    eq(loc.line, 8)
  end)

  t.it('counts a hunk covered when a step’s scope overlaps it, on its side', function()
    local tr = tour {
      title = 'x',
      diff = { base = 'HEAD~1', head = 'HEAD', ignore = { 'new.lua' } },
      steps = {
        { file = 'cache.lua', text = 'local limit = 100', description = 'limit' },
        { file = 'old.lua', side = 'old', line = 1, description = 'deleted' },
      },
    }
    local coverage = review.coverage(tr, repo)
    local summary = vim.tbl_map(function(c)
      return string.format('%s %s %s', c.file.change.path, git.header(c.hunk), table.concat(c.steps, ','))
    end, coverage)
    -- new.lua is ignored. `local limit` is no definition, so its scope is its
    -- paragraph, which takes in M.get; the M.clear deletion is unexplained.
    eq(summary, {
      'cache.lua @@ -2,0 +3,1 @@ 1',
      'cache.lua @@ -4,1 +5,1 @@ 1',
      'cache.lua @@ -8,3 +8,0 @@ ',
      'old.lua @@ -1,1 +0,0 @@ 2',
    })
  end)

  t.it('counts a margin note as explaining the hunk on its line', function()
    local tr = tour {
      title = 'x',
      diff = { base = 'HEAD~1', head = 'HEAD', ignore = { '*.lua' } },
      steps = { { file = 'cache.lua', line = 1, description = 'd' } },
    }
    eq(#review.coverage(tr, repo), 0) -- everything ignored
    tr = tour {
      title = 'x',
      diff = { base = 'HEAD~1', head = 'HEAD', ignore = { 'old.lua', 'new.lua' } },
      steps = {
        {
          file = 'cache.lua',
          line = 8,
          description = 'd',
          notes = { { text = '  return store[key].value', note = 'unwrapped' } },
        },
      },
    }
    local covered = vim.tbl_map(function(c)
      return #c.steps
    end, review.coverage(tr, repo))
    eq(covered, { 0, 1, 1 })
  end)

  t.it('reports how much of the diff the tour walks, without failing on it', function()
    vim.fn.mkdir(repo .. '/.tours', 'p')
    vim.fn.writefile({
      vim.json.encode {
        title = 'Review',
        diff = { base = 'HEAD~1', head = 'HEAD' },
        steps = {
          { file = 'cache.lua', symbol = 'M.get', description = 'values are wrapped' },
          { file = 'cache.lua', side = 'old', symbol = 'M.clear', description = 'clear goes' },
          { file = 'old.lua', side = 'old', line = 1, description = 'deleted' },
        },
      },
    }, repo .. '/.tours/review.tour')
    local cwd = vim.fn.getcwd()
    vim.cmd.cd(repo)
    local ok, report = pcall(require('tour.check').run, 'review')
    vim.cmd.cd(cwd)
    assert(ok, report)
    truthy(report.ok, 'hunks the tour leaves out are not a failure')
    local lines = table.concat(require('tour.check').format(report), '\n')
    contains(lines, 'diff HEAD~1..HEAD: 3 files, 3/5 hunks walked by the tour')
    eq(#report.tours[1].review.untouched, 2)
    -- The tour directory is never part of the change it explains.
    falsy(lines:find '.tours/review.tour', 'the tour file should not count as a change')
  end)

  t.it('fails when a revision does not exist', function()
    vim.fn.writefile({
      vim.json.encode {
        title = 'Gone',
        diff = { base = 'no-such-rev' },
        steps = { { file = 'cache.lua', line = 1, description = 'd' } },
      },
    }, repo .. '/.tours/gone.tour')
    local cwd = vim.fn.getcwd()
    vim.cmd.cd(repo)
    local report = require('tour.check').run 'gone'
    vim.cmd.cd(cwd)
    vim.fn.delete(repo .. '/.tours/gone.tour')
    falsy(report.ok)
    contains(table.concat(require('tour.check').format(report), '\n'), '`no-such-rev` is not a commit')
  end)

  t.it('prints the hunks each step explains in the preview', function()
    local cwd = vim.fn.getcwd()
    vim.cmd.cd(repo)
    local session = require 'tour.session'
    local tr = session.load(repo .. '/.tours/review.tour')
    local out = table.concat(require('tour.preview').cards(tr, repo, 100), '\n')
    vim.cmd.cd(cwd)
    contains(out, 'cache.lua:8  (old side, HEAD~1)')
    contains(out, '  @@ -8,3 +8,0 @@\n  -function M.clear()')
    contains(out, '  -  return store[key]\n  +  return store[key].value')
  end)

  t.it('reads the working tree when head is left out', function()
    vim.fn.writefile({ 'return 3' }, repo .. '/new.lua')
    local tr = tour {
      title = 'x',
      diff = { base = 'HEAD' },
      steps = { { file = 'new.lua', text = 'return 3', description = 'bumped' } },
    }
    git.reset()
    local coverage = review.coverage(tr, repo)
    eq(#coverage, 1)
    eq(coverage[1].steps, { 1 })
    eq(coverage[1].file.old, { 'return 2' })
  end)
end)
