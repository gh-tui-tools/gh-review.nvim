-- Tests for routing the changed-files view through the configured adapter.

local h = require("test.helpers")
local fixtures = require("test.fixtures")
local state = require("gh_review.state")
local config = require("gh_review.config")
local explorer = require("gh_review.explorer")

local function load_pr()
  state.reset()
  state.set_repo_info("test-owner", "test-repo")
  state.set_pr(fixtures.mock_pr_data())
  state.set_threads(fixtures.mock_thread_nodes())
end

-- An adapter that records each call.
local function fake_adapter(omit)
  local calls = {}
  local adapter = { calls = calls }
  for _, name in ipairs({ "open", "close", "toggle", "refresh", "reveal", "is_open" }) do
    if not (omit and omit[name]) then
      adapter[name] = function(...)
        calls[#calls + 1] = { name, select(1, ...) }
        if name == "is_open" then return true end
      end
    end
  end
  return adapter
end

local function names(calls)
  return vim.tbl_map(function(c) return c[1] end, calls)
end

local function capture_notify(fn)
  local original = vim.notify
  local messages = {}
  vim.notify = function(msg) messages[#messages + 1] = msg end
  local ok, err = pcall(fn)
  vim.notify = original
  if not ok then error(err, 0) end
  return messages
end

h.run_test("Explorer: calls are no-ops before a review starts", function()
  explorer.stop()
  explorer.refresh()
  explorer.reveal("src/x.ts")
  explorer.close()
  h.assert_false(explorer.is_open())
end)

h.run_test("Explorer: builder receives the review API and drives the adapter", function()
  load_pr()
  local adapter = fake_adapter()
  local got
  config.setup({ file_explorer = function(review) got = review; return adapter end })
  explorer.start()
  h.assert_equal(require("gh_review.review"), got)

  explorer.open()
  explorer.toggle()
  explorer.refresh()
  explorer.reveal("src/existing.ts")
  h.assert_true(explorer.is_open())
  explorer.stop()
  h.assert_equal(
    table.concat({ "open", "toggle", "refresh", "reveal", "is_open", "close" }, ","),
    table.concat(names(adapter.calls), ","))
  h.assert_equal("src/existing.ts", adapter.calls[4][2])

  explorer.refresh()
  h.assert_equal(6, #adapter.calls, "a stopped explorer drops its adapter")
  config.reset()
end)

h.run_test("Explorer: the builder runs again for each review", function()
  load_pr()
  local builds = 0
  config.setup({ file_explorer = function() builds = builds + 1; return fake_adapter() end })
  explorer.start()
  explorer.stop()
  explorer.start()
  explorer.stop()
  h.assert_equal(2, builds)
  config.reset()
end)

h.run_test("Explorer: reveal and is_open are optional", function()
  load_pr()
  local adapter = fake_adapter({ reveal = true, is_open = true })
  config.setup({ file_explorer = function() return adapter end })
  explorer.start()
  explorer.reveal("src/existing.ts")
  h.assert_false(explorer.is_open())
  explorer.stop()
  config.reset()
end)

h.run_test("Explorer: a builder that errors falls back to builtin with a warning", function()
  load_pr()
  config.setup({ file_explorer = function() error("boom") end })
  local msgs = capture_notify(function() explorer.start() end)
  h.assert_equal(1, #msgs)
  h.assert_match("boom", msgs[1])
  explorer.open()
  h.assert_true(vim.fn.bufwinid(state.get_files_bufnr()) ~= -1, "builtin files list opened")
  explorer.stop()
  config.reset()
end)

h.run_test("Explorer: an adapter missing a required method falls back to builtin", function()
  load_pr()
  config.setup({ file_explorer = function() return fake_adapter({ refresh = true }) end })
  local msgs = capture_notify(function() explorer.start() end)
  h.assert_equal(1, #msgs)
  h.assert_match("refresh", msgs[1])
  explorer.open()
  h.assert_true(vim.fn.bufwinid(state.get_files_bufnr()) ~= -1, "builtin files list opened")
  explorer.stop()
  config.reset()
end)

h.run_test("Explorer: builtin adapter opens, reveals, and closes the files list", function()
  load_pr()
  config.reset()
  explorer.start()
  explorer.open()
  local bufnr = state.get_files_bufnr()
  local winid = vim.fn.bufwinid(bufnr)
  h.assert_true(winid ~= -1)
  h.assert_true(explorer.is_open())
  explorer.reveal("src/old_file.ts")
  h.assert_match("src/old_file.ts", vim.api.nvim_buf_get_lines(bufnr, vim.api.nvim_win_get_cursor(winid)[1] - 1, -1, false)[1])
  explorer.stop()
  h.assert_equal(-1, vim.fn.bufwinid(bufnr))
end)

h.write_results("/tmp/gh_review_test_explorer.txt")
