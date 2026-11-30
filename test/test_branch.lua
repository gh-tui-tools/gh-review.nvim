-- Tests for comparing the local checkout with the PR's head.

local h = require("test.helpers")
local fixtures = require("test.fixtures")
local state = require("gh_review.state")
local files = require("gh_review.files")
local branch = require("gh_review.branch")
local config = require("gh_review.config")

h.run_test("Branch status: describe each case", function()
  h.assert_equal(nil, branch.describe(nil))
  h.assert_equal("up to date", branch.describe({ ahead = 0, behind = 0 }))
  h.assert_equal("1 ahead", branch.describe({ ahead = 1, behind = 0 }))
  h.assert_equal("! 2 behind", branch.describe({ ahead = 0, behind = 2 }))
  h.assert_equal("! 2 behind, 1 ahead", branch.describe({ ahead = 1, behind = 2 }))
end)

h.run_test("Branch status: the icons option picks the warning", function()
  config.reset()
  config.setup({ icons = "nerdicons" })
  h.assert_equal("\u{f071} 2 behind", branch.describe({ ahead = 0, behind = 2 }))
  vim.g.have_nerd_font = true
  config.setup({ icons = "ascii" })
  h.assert_equal("! 2 behind", branch.describe({ ahead = 0, behind = 2 }))
  vim.g.have_nerd_font = nil
  config.setup({ icons = { behind = "⚠" } })
  h.assert_equal("⚠ 2 behind", branch.describe({ ahead = 0, behind = 2 }))
  config.setup({ icons = { behind = "" } })
  h.assert_equal("2 behind", branch.describe({ ahead = 0, behind = 2 }))
  config.reset()
end)

h.run_test("Branch status: a Nerd Font glyph when an icon plugin is loaded", function()
  config.reset()
  _G.MiniIcons = {}
  local with_icons = branch.describe({ ahead = 0, behind = 2 })
  _G.MiniIcons = nil
  vim.g.have_nerd_font = true
  local with_flag = branch.describe({ ahead = 0, behind = 2 })
  vim.g.have_nerd_font = nil
  h.assert_equal("\u{f071} 2 behind", with_icons)
  h.assert_equal("\u{f071} 2 behind", with_flag)
end)

-- Run git in `dir` with the user's config kept out.
local function git(dir, args)
  local env = { GIT_CONFIG_GLOBAL = "/dev/null", GIT_CONFIG_NOSYSTEM = "1",
    GIT_AUTHOR_NAME = "t", GIT_AUTHOR_EMAIL = "t@t", GIT_COMMITTER_NAME = "t", GIT_COMMITTER_EMAIL = "t@t" }
  local obj = vim.system(vim.list_extend({ "git" }, args), { cwd = dir, env = env, text = true }):wait()
  assert(obj.code == 0, table.concat(args, " ") .. ": " .. (obj.stderr or ""))
  return vim.trim(obj.stdout or "")
end

local function compare_sync(oid)
  local result, done = nil, false
  branch.compare(oid, "", 1, function(status) result, done = status, true end)
  vim.wait(5000, function() return done end)
  return result
end

h.run_test("Branch status: count commits against the PR head", function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local prev = vim.fn.getcwd()
  git(dir, { "init", "-q" })
  git(dir, { "commit", "-q", "--allow-empty", "-m", "a" })
  local a = git(dir, { "rev-parse", "HEAD" })
  git(dir, { "commit", "-q", "--allow-empty", "-m", "b" })
  git(dir, { "commit", "-q", "--allow-empty", "-m", "c" })
  local c = git(dir, { "rev-parse", "HEAD" })
  git(dir, { "checkout", "-q", "--detach", a })
  git(dir, { "commit", "-q", "--allow-empty", "-m", "local" })

  vim.fn.chdir(dir)
  local behind = compare_sync(c)
  local same = compare_sync(git(dir, { "rev-parse", "HEAD" }))
  local unknown = compare_sync(string.rep("0", 40))
  vim.fn.chdir(prev)
  vim.fn.delete(dir, "rf")

  h.assert_equal(1, behind.ahead)
  h.assert_equal(2, behind.behind)
  h.assert_equal(0, same.ahead)
  h.assert_equal(0, same.behind)
  h.assert_equal(nil, unknown)
end)

h.run_test("Files list: shows the branch status", function()
  state.reset()
  state.set_pr(fixtures.mock_pr_data())
  state.set_repo_info("test-owner", "test-repo")
  state.set_branch_status({ ahead = 1, behind = 2 })

  files.open()
  local lines = vim.api.nvim_buf_get_lines(state.get_files_bufnr(), 0, -1, false)
  h.assert_equal("Files changed (3) · Local branch: ! 2 behind, 1 ahead", lines[2])
  files.close()
end)

h.run_test("Statusline: shows a branch that differs, omits one in sync", function()
  state.reset()
  state.set_pr(fixtures.mock_pr_data())
  local gh = require("gh_review")
  state.set_branch_status({ ahead = 0, behind = 3 })
  h.assert_match("PR #42 · ! 3 behind", gh.statusline())
  state.set_branch_status({ ahead = 0, behind = 0 })
  h.assert_false(gh.statusline():find("up to date"), "in sync adds nothing")
end)

h.write_results("/tmp/gh_review_test_branch.txt")
