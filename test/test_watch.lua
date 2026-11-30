-- Tests for the local working-tree check and the GitHub poll.

local h = require("test.helpers")
local fixtures = require("test.fixtures")
local state = require("gh_review.state")
local config = require("gh_review.config")
local review = require("gh_review.review")
local watch = require("gh_review.watch")
local api = require("gh_review.api")

local function load_pr(checkout)
  state.reset()
  state.set_repo_info("test-owner", "test-repo")
  state.set_pr(fixtures.mock_pr_data())
  state.set_threads(fixtures.mock_thread_nodes())
  state.set_local_checkout(checkout)
end

local function sync_of(path)
  for _, f in ipairs(review.files()) do
    if f.path == path then return f.sync end
  end
end

-- Stub api.run_cmd_async with one git answer for the length of fn.
local function with_git(stdout, code, fn)
  local original = api.run_cmd_async
  local cmds = {}
  api.run_cmd_async = function(cmd, cb)
    cmds[#cmds + 1] = cmd
    cb(stdout, "", code)
  end
  local ok, err = pcall(fn, cmds)
  api.run_cmd_async = original
  if not ok then error(err, 0) end
end

h.run_test("Watch: local check marks files whose working tree differs from the loaded head", function()
  load_pr(true)
  with_git("src/existing.ts\n", 0, function(cmds)
    watch.check_local()
    h.assert_equal(1, #cmds)
    local cmd = table.concat(cmds[1], " ")
    h.assert_match("^git diff %-%-name%-only bbb222 %-%-", cmd)
    h.assert_match(":%(top%)src/new_file.ts", cmd)
  end)
  h.assert_equal("local", sync_of("src/existing.ts"))
  h.assert_equal("ok", sync_of("src/new_file.ts"))
end)

h.run_test("Watch: local check clears files that match again", function()
  load_pr(true)
  state.set_local_changed({ "src/existing.ts" })
  with_git("", 0, function() watch.check_local() end)
  h.assert_equal("ok", sync_of("src/existing.ts"))
end)

h.run_test("Watch: local check keeps the last answer when git fails", function()
  load_pr(true)
  state.set_local_changed({ "src/existing.ts" })
  with_git("", 128, function() watch.check_local() end)
  h.assert_equal("local", sync_of("src/existing.ts"))
end)

h.run_test("Watch: local check does nothing without a checkout", function()
  load_pr(false)
  with_git("src/existing.ts\n", 0, function(cmds)
    watch.check_local()
    h.assert_equal(0, #cmds)
  end)
  h.assert_equal("ok", sync_of("src/existing.ts"))
end)

h.run_test("Watch: a poll tick refreshes only while Neovim has focus", function()
  load_pr(false)
  local original = review.refresh
  local calls = 0
  review.refresh = function() calls = calls + 1 end
  local ok, err = pcall(function()
    watch.start()
    watch.tick()
    vim.api.nvim_exec_autocmds("FocusLost", {})
    watch.tick()
    vim.api.nvim_exec_autocmds("FocusGained", {})
    watch.tick()
    watch.stop()
  end)
  review.refresh = original
  if not ok then error(err, 0) end
  h.assert_equal(2, calls)
end)

h.run_test("Watch: start runs a timer only when polling is enabled", function()
  load_pr(false)
  watch.start()
  h.assert_true(watch.is_polling())
  watch.stop()
  h.assert_false(watch.is_polling())
  config.setup({ poll = false })
  watch.start()
  h.assert_false(watch.is_polling())
  watch.stop()
  config.reset()
end)

h.run_test("Watch: writing a buffer runs the local check", function()
  load_pr(true)
  with_git("", 0, function(cmds)
    watch.start()
    vim.api.nvim_exec_autocmds("BufWritePost", { pattern = "x" })
    watch.stop()
    vim.api.nvim_exec_autocmds("BufWritePost", { pattern = "x" })
    h.assert_equal(1, #cmds, "one check while watching, none after stop")
  end)
end)

h.write_results("/tmp/gh_review_test_watch.txt")
