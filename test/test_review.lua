-- Tests for the review API that file explorer adapters call.

local h = require("test.helpers")
local fixtures = require("test.fixtures")
local state = require("gh_review.state")
local review = require("gh_review.review")

local function load_pr(mutate)
  state.reset()
  local data = fixtures.mock_pr_data()
  if mutate then mutate(data.data.repository.pullRequest) end
  state.set_repo_info("test-owner", "test-repo")
  state.set_pr(data)
  state.set_threads(data.data.repository.pullRequest.reviewThreads.nodes)
end

local function by_path(list)
  local ret = {}
  for _, f in ipairs(list) do ret[f.path] = f end
  return ret
end

h.run_test("Review: every function is a safe no-op without a review", function()
  state.reset()
  h.assert_equal(0, #review.files())
  h.assert_equal(nil, review.current_file())
  h.assert_equal(nil, review.pr())
  h.assert_equal(nil, review.next_file_with_thread())
  h.assert_equal(nil, review.prev_file_with_thread())
  review.open_file("src/x.ts")
  review.set_viewed({ "src/x.ts" }, true)
  review.refresh()
  review.update()
end)

h.run_test("Review: files() lists files in PR order with change data", function()
  load_pr()
  local list = review.files()
  h.assert_equal(3, #list)
  h.assert_equal("src/new_file.ts", list[1].path)
  h.assert_equal("src/existing.ts", list[2].path)
  h.assert_equal("src/old_file.ts", list[3].path)
  h.assert_equal("ADDED", list[1].change_type)
  h.assert_equal(50, list[1].additions)
  h.assert_equal(30, list[3].deletions)
end)

h.run_test("Review: files() counts total and unresolved threads", function()
  load_pr()
  local files = by_path(review.files())
  h.assert_equal(2, files["src/new_file.ts"].threads.total)
  h.assert_equal(1, files["src/new_file.ts"].threads.unresolved)
  h.assert_equal(2, files["src/existing.ts"].threads.unresolved)
  h.assert_equal(0, files["src/old_file.ts"].threads.total)
end)

h.run_test("Review: files() maps GitHub viewed states", function()
  load_pr(function(pr)
    pr.files.nodes[1].viewerViewedState = "VIEWED"
    pr.files.nodes[2].viewerViewedState = "DISMISSED"
    pr.files.nodes[3].viewerViewedState = "UNVIEWED"
  end)
  local files = by_path(review.files())
  h.assert_equal("viewed", files["src/new_file.ts"].viewed)
  h.assert_equal("dismissed", files["src/existing.ts"].viewed)
  h.assert_equal("unviewed", files["src/old_file.ts"].viewed)
end)

h.run_test("Review: sync is ok, remote, or local, and local wins", function()
  load_pr()
  state.set_remote_changed({ "src/new_file.ts", "src/existing.ts" })
  state.set_local_changed({ "src/existing.ts" })
  local files = by_path(review.files())
  h.assert_equal("remote", files["src/new_file.ts"].sync)
  h.assert_equal("local", files["src/existing.ts"].sync)
  h.assert_equal("ok", files["src/old_file.ts"].sync)
end)

h.run_test("Review: pr() describes the loaded PR", function()
  load_pr()
  local pr = review.pr()
  h.assert_equal(42, pr.number)
  h.assert_equal("Add feature X", pr.title)
  h.assert_equal("https://github.com/test-owner/test-repo/pull/42", pr.url)
  h.assert_equal("test-owner", pr.owner)
  h.assert_equal("test-repo", pr.name)
end)

h.run_test("Review: current_file() is the path in the diff", function()
  load_pr()
  h.assert_equal(nil, review.current_file())
  state.set_diff_path("src/existing.ts")
  h.assert_equal("src/existing.ts", review.current_file())
end)

h.run_test("Review: next file with thread skips files with only resolved threads", function()
  load_pr(function(pr)
    -- Resolve every thread on new_file.ts, so only existing.ts qualifies.
    pr.reviewThreads.nodes[1].isResolved = true
  end)
  h.assert_equal("src/existing.ts", review.next_file_with_thread("src/old_file.ts"))
  h.assert_equal("src/existing.ts", review.next_file_with_thread("src/new_file.ts"))
end)

h.run_test("Review: next file with thread follows PR order and wraps", function()
  load_pr()
  h.assert_equal("src/existing.ts", review.next_file_with_thread("src/new_file.ts"))
  h.assert_equal("src/new_file.ts", review.next_file_with_thread("src/existing.ts"))
  h.assert_equal("src/new_file.ts", review.next_file_with_thread("src/old_file.ts"))
end)

h.run_test("Review: prev file with thread follows PR order backwards and wraps", function()
  load_pr()
  h.assert_equal("src/existing.ts", review.prev_file_with_thread("src/new_file.ts"))
  h.assert_equal("src/new_file.ts", review.prev_file_with_thread("src/existing.ts"))
  h.assert_equal("src/existing.ts", review.prev_file_with_thread("src/old_file.ts"))
end)

h.run_test("Review: file with thread starts from the current diff file", function()
  load_pr()
  h.assert_equal("src/new_file.ts", review.next_file_with_thread())
  state.set_diff_path("src/new_file.ts")
  h.assert_equal("src/existing.ts", review.next_file_with_thread())
end)

h.run_test("Review: file with thread is nil when only the current file qualifies", function()
  load_pr(function(pr) pr.reviewThreads.nodes[3].isResolved = true; pr.reviewThreads.nodes[4].isResolved = true end)
  h.assert_equal(nil, review.next_file_with_thread("src/new_file.ts"))
  h.assert_equal(nil, review.prev_file_with_thread("src/new_file.ts"))
end)

-- Replace api.graphql for the length of fn. `respond(query, vars)` returns
-- what the callback receives: (result) or (nil, err).
local function with_graphql(respond, fn)
  local api = require("gh_review.api")
  local original = api.graphql
  local calls = {}
  api.graphql = function(query, vars, cb)
    calls[#calls + 1] = { query = query, vars = vars }
    cb(respond(query, vars))
    return true
  end
  local ok, err = pcall(fn, calls)
  api.graphql = original
  if not ok then error(err, 0) end
end

local function quiet(fn)
  local original = vim.notify
  vim.notify = function() end
  local ok, err = pcall(fn)
  vim.notify = original
  if not ok then error(err, 0) end
end

h.run_test("Review: set_viewed marks many files in one request", function()
  load_pr()
  with_graphql(function() return { data = {} } end, function(calls)
    review.set_viewed({ "src/new_file.ts", "src/existing.ts" }, true)
    h.assert_equal(1, #calls)
    local _, marks = calls[1].query:gsub("markFileAsViewed", "")
    h.assert_equal(2, marks)
    h.assert_equal("PR_abc123", calls[1].vars.pullRequestId)
  end)
  local files = by_path(review.files())
  h.assert_equal("viewed", files["src/new_file.ts"].viewed)
  h.assert_equal("viewed", files["src/existing.ts"].viewed)
  h.assert_equal("unviewed", files["src/old_file.ts"].viewed)
end)

h.run_test("Review: set_viewed skips files already in that state", function()
  load_pr(function(pr) pr.files.nodes[1].viewerViewedState = "VIEWED" end)
  with_graphql(function() return { data = {} } end, function(calls)
    review.set_viewed({ "src/new_file.ts" }, true)
    h.assert_equal(0, #calls)
    review.set_viewed({ "src/new_file.ts", "src/old_file.ts" }, false)
    h.assert_equal(1, #calls)
    h.assert_match("unmarkFileAsViewed", calls[1].query)
    h.assert_false(calls[1].query:find("old_file") ~= nil or calls[1].vars.path1 ~= nil,
      "only new_file.ts is sent")
  end)
  h.assert_equal("unviewed", by_path(review.files())["src/new_file.ts"].viewed)
end)

h.run_test("Review: set_viewed marks a dismissed file viewed", function()
  load_pr(function(pr) pr.files.nodes[2].viewerViewedState = "DISMISSED" end)
  with_graphql(function() return { data = {} } end, function(calls)
    review.set_viewed({ "src/existing.ts" }, true)
    h.assert_equal(1, #calls)
  end)
  h.assert_equal("viewed", by_path(review.files())["src/existing.ts"].viewed)
end)

h.run_test("Review: set_viewed restores the previous state when the request fails", function()
  load_pr(function(pr) pr.files.nodes[2].viewerViewedState = "DISMISSED" end)
  quiet(function()
    with_graphql(function(query)
      if query:find("mutation") then return nil, "GraphQL error: boom" end
      return nil, "offline"
    end, function()
      review.set_viewed({ "src/new_file.ts", "src/existing.ts" }, true)
    end)
  end)
  local files = by_path(review.files())
  h.assert_equal("unviewed", files["src/new_file.ts"].viewed)
  h.assert_equal("dismissed", files["src/existing.ts"].viewed)
end)

-- Stub api.graphql with a PR whose head is `head` and api.run_async with a
-- compare response listing `changed`. Returns the notifications sent.
local function with_server(head, changed, fn)
  local api = require("gh_review.api")
  local orig_graphql, orig_async, orig_notify = api.graphql, api.run_async, vim.notify
  local notes, compares = {}, {}
  api.graphql = function(_, _, cb)
    local data = fixtures.mock_pr_data()
    local pr = data.data.repository.pullRequest
    pr.headRefOid = head
    pr.files.nodes[1].viewerViewedState = "DISMISSED"
    pr.reviewThreads.nodes[1].isResolved = true
    cb(data)
    return true
  end
  api.run_async = function(cmd, cb)
    compares[#compares + 1] = cmd
    local files = vim.tbl_map(function(p) return { filename = p } end, changed)
    cb(vim.json.encode({ files = files }), "")
    return true
  end
  vim.notify = function(msg) notes[#notes + 1] = msg end
  local ok, err = pcall(fn, compares)
  api.graphql, api.run_async, vim.notify = orig_graphql, orig_async, orig_notify
  if not ok then error(err, 0) end
  return notes
end

h.run_test("Review: refresh applies viewed states and threads from GitHub", function()
  load_pr()
  with_server("bbb222", {}, function(compares)
    review.refresh()
    h.assert_equal(0, #compares, "same head needs no compare")
  end)
  local files = by_path(review.files())
  h.assert_equal("dismissed", files["src/new_file.ts"].viewed)
  h.assert_equal(0, files["src/new_file.ts"].threads.unresolved)
  h.assert_equal("ok", files["src/existing.ts"].sync)
end)

h.run_test("Review: refresh flags files a new server head changed, once", function()
  load_pr()
  local notes = with_server("ccc333", { "src/existing.ts" }, function(compares)
    review.refresh()
    h.assert_equal(1, #compares)
    h.assert_match("compare/bbb222%.%.%.ccc333", table.concat(compares[1], " "))
    review.refresh()
  end)
  local files = by_path(review.files())
  h.assert_equal("remote", files["src/existing.ts"].sync)
  h.assert_equal("ok", files["src/new_file.ts"].sync)
  h.assert_equal("bbb222", state.get_head_oid(), "the loaded head moves only on update")
  h.assert_equal(1, #notes, "one notice per new head")
  h.assert_match("R", notes[1])
end)

-- Stub git (run_cmd_async) with `git_code`, the server with head "ccc333",
-- and diff.open, for the length of fn.
local function with_update_env(git_code, fn)
  local api = require("gh_review.api")
  local diff = require("gh_review.diff")
  local init = require("gh_review")
  local orig = { api.run_cmd_async, diff.open, init.fetch_merge_base }
  local log = { git = {}, opened = {} }
  api.run_cmd_async = function(cmd, cb)
    log.git[#log.git + 1] = table.concat(cmd, " ")
    if cmd[2] == "pull" then cb("", git_code == 0 and "" or "CONFLICT", git_code) else cb("", "", 0) end
  end
  diff.open = function(path) log.opened[#log.opened + 1] = path end
  init.fetch_merge_base = function(cb) cb() end
  local ok, err = pcall(function()
    with_server("ccc333", { "src/existing.ts" }, function() fn(log) end)
  end)
  api.run_cmd_async, diff.open, init.fetch_merge_base = orig[1], orig[2], orig[3]
  if not ok then error(err, 0) end
end

h.run_test("Review: update pulls, then moves the loaded head and reloads the diff", function()
  load_pr()
  state.set_local_checkout(true)
  state.set_diff_path("src/existing.ts")
  with_update_env(0, function(log)
    review.update()
    h.assert_match("^git pull %-%-rebase %-%-autostash", log.git[1])
    h.assert_equal("src/existing.ts", log.opened[1], "open diff reloaded")
  end)
  h.assert_equal("ccc333", state.get_head_oid())
  h.assert_equal("ok", by_path(review.files())["src/existing.ts"].sync)
end)

h.run_test("Review: a failed pull leaves the review on the old head", function()
  load_pr()
  state.set_local_checkout(true)
  local notes
  with_update_env(1, function(log)
    local original = vim.notify
    notes = {}
    vim.notify = function(msg) notes[#notes + 1] = msg end
    review.update()
    vim.notify = original
    h.assert_equal(1, #log.git)
  end)
  h.assert_equal("bbb222", state.get_head_oid())
  h.assert_match("CONFLICT", notes[1])
end)

h.run_test("Review: update without a checkout only refetches and moves the head", function()
  load_pr()
  state.set_local_checkout(false)
  with_update_env(0, function(log)
    review.update()
    h.assert_equal(0, #log.git)
  end)
  h.assert_equal("ccc333", state.get_head_oid())
end)

h.run_test("Review: open_file opens in the given window and reports when shown", function()
  load_pr()
  local diff = require("gh_review.diff")
  local original = diff.open
  local got = {}
  diff.open = function(path, on_shown)
    got.path, got.win = path, vim.api.nvim_get_current_win()
    on_shown()
  end
  vim.cmd("vsplit")
  local target = vim.api.nvim_get_current_win()
  vim.cmd("wincmd p")
  local shown = false
  local ok, err = pcall(review.open_file, "src/existing.ts", { win = target, on_open = function() shown = true end })
  diff.open = original
  vim.api.nvim_win_close(target, true)
  if not ok then error(err, 0) end
  h.assert_equal("src/existing.ts", got.path)
  h.assert_equal(target, got.win)
  h.assert_true(shown, "on_open runs once the diff is shown")
end)

h.run_test("Review: on_open runs after the real diff is shown", function()
  load_pr()
  state.set_local_checkout(true)
  local shown = false
  review.open_file("src/new_file.ts", { on_open = function() shown = true end })
  vim.wait(1000, function() return shown end)
  require("gh_review.diff").close_diff()
  h.assert_true(shown, "on_open runs once show_diff finishes")
end)

h.run_test("Review: a refresh requested while one runs still gets its callback", function()
  load_pr()
  local api = require("gh_review.api")
  local original = api.graphql
  local pending = {}
  api.graphql = function(_, _, cb) pending[#pending + 1] = cb; return true end
  local done = 0
  local ok, err = pcall(function()
    review.refresh()
    review.refresh(function() done = done + 1 end)
    h.assert_equal(1, #pending, "no second request while one runs")
    pending[1](fixtures.mock_pr_data())
  end)
  api.graphql = original
  if not ok then error(err, 0) end
  h.assert_equal(1, done)
end)

h.run_test("Review: update pulls the head branch from the remote of the head repo", function()
  local remotes = require("gh_review.remotes")
  local original = remotes.list
  local ok, err = pcall(function()
    load_pr()
    state.set_repo_info("test-owner", "test-repo", "github.com", "upstream")
    state.set_local_checkout(true)
    remotes.list = function()
      return { { name = "mine", url = "git@github.com:testowner/testrepo.git", resolved = "" } }
    end
    with_update_env(0, function(log)
      review.update()
      h.assert_equal("git pull --rebase --autostash mine feature-x", log.git[1])
    end)

    load_pr()
    state.set_repo_info("test-owner", "test-repo", "github.com", "upstream")
    state.set_local_checkout(true)
    remotes.list = function() return {} end
    with_update_env(0, function(log)
      review.update()
      h.assert_equal("git pull --rebase --autostash upstream pull/42/head", log.git[1])
    end)
  end)
  remotes.list = original
  if not ok then error(err, 0) end
end)

h.write_results("/tmp/gh_review_test_review.txt")
