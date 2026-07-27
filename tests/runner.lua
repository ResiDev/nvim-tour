--- A ~60-line test harness. Adding plenary or busted just to run assertions
--- would break the zero-dependency rule for no benefit.

local M = { suites = {}, failures = {}, passed = 0 }

local function fmt(v)
  return type(v) == 'string' and string.format('%q', v) or vim.inspect(v)
end

M.expect = {}

function M.expect.eq(actual, expected, msg)
  if not vim.deep_equal(actual, expected) then
    error(string.format('%sexpected %s, got %s', msg and (msg .. ': ') or '', fmt(expected), fmt(actual)), 2)
  end
end

function M.expect.truthy(v, msg)
  if not v then
    error(string.format('%sexpected a truthy value, got %s', msg and (msg .. ': ') or '', fmt(v)), 2)
  end
end

function M.expect.falsy(v, msg)
  if v then
    error(string.format('%sexpected a falsy value, got %s', msg and (msg .. ': ') or '', fmt(v)), 2)
  end
end

--- Assert that `s` contains `needle` (plain text), so error-message tests do not
--- pin down exact wording.
function M.expect.contains(s, needle, msg)
  if type(s) ~= 'string' or not s:lower():find(needle:lower(), 1, true) then
    error(string.format('%sexpected %s to contain %s', msg and (msg .. ': ') or '', fmt(s), fmt(needle)), 2)
  end
end

function M.describe(name, fn)
  M.suites[#M.suites + 1] = { name = name, tests = {} }
  M.current = M.suites[#M.suites]
  fn()
  M.current = nil
end

function M.it(name, fn)
  table.insert(M.current.tests, { name = name, fn = fn })
end

function M.run(files)
  for _, file in ipairs(files) do
    dofile(file)
  end
  for _, suite in ipairs(M.suites) do
    print(suite.name)
    for _, test in ipairs(suite.tests) do
      local ok, err = pcall(test.fn)
      if ok then
        M.passed = M.passed + 1
        print('  ok   ' .. test.name)
      else
        M.failures[#M.failures + 1] = string.format('%s > %s\n    %s', suite.name, test.name, err)
        print('  FAIL ' .. test.name)
      end
    end
  end

  print ''
  if #M.failures > 0 then
    print(string.format('%d passed, %d FAILED\n', M.passed, #M.failures))
    for _, f in ipairs(M.failures) do
      print(f)
    end
    vim.cmd 'cquit 1'
  end
  print(string.format('%d passed', M.passed))
  vim.cmd 'qall!'
end

return M
