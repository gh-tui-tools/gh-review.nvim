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

h.write_results("/tmp/gh_review_test_review.txt")
