-- Keeps the review's sync state current while it is open: a git check of the
-- working tree on local events, and a timer that polls GitHub.

local state = require("gh_review.state")
local config = require("gh_review.config")

local M = {}

local GROUP = "gh_review_watch"

local timer = nil
local focused = true

local function same_set(a, b)
  if #a ~= #b then return false end
  local set = {}
  for _, v in ipairs(a) do set[v] = true end
  for _, v in ipairs(b) do
    if not set[v] then return false end
  end
  return true
end

local function locally_changed()
  local ret = {}
  for _, f in ipairs(require("gh_review.review").files()) do
    if f.sync == "local" then ret[#ret + 1] = f.path end
  end
  return ret
end

-- Compare the working tree with the loaded head. Checkout mode only: without
-- a checkout there is no working tree of the PR to compare.
function M.check_local()
  if state.get_pr_id() == "" or not state.is_local_checkout() then return end
  local pr_id = state.get_pr_id()
  -- :(top) makes the repo-root-relative PR paths work from any cwd.
  local cmd = { "git", "diff", "--name-only", state.get_head_oid(), "--" }
  for _, f in ipairs(state.get_changed_files()) do
    cmd[#cmd + 1] = ":(top)" .. f.path
  end
  require("gh_review.api").run_cmd_async(cmd, function(stdout, _, code)
    if code ~= 0 or state.get_pr_id() ~= pr_id then return end
    local before = locally_changed()
    state.set_local_changed(vim.split(stdout, "\n", { trimempty = true }))
    if not same_set(before, locally_changed()) then
      require("gh_review.explorer").refresh()
    end
  end)
end

-- One poll: refetch from GitHub unless Neovim is in the background.
function M.tick()
  if focused then require("gh_review.review").refresh() end
end

function M.is_polling()
  return timer ~= nil
end

function M.start()
  M.stop()
  focused = true
  local group = vim.api.nvim_create_augroup(GROUP, { clear = true })
  -- A pull in another terminal shows up as FocusGained, one in lazygit or
  -- :terminal as TermClose.
  vim.api.nvim_create_autocmd({ "BufWritePost", "TermClose" }, {
    group = group,
    callback = function() M.check_local() end,
  })
  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      focused = true
      M.check_local()
    end,
  })
  vim.api.nvim_create_autocmd("FocusLost", {
    group = group,
    callback = function() focused = false end,
  })

  local poll = config.options.poll
  if poll.enabled then
    local ms = poll.interval * 1000
    timer = vim.uv.new_timer()
    timer:start(ms, ms, vim.schedule_wrap(M.tick))
  end
end

function M.stop()
  pcall(vim.api.nvim_del_augroup_by_name, GROUP)
  if timer then
    timer:stop()
    timer:close()
    timer = nil
  end
end

return M
