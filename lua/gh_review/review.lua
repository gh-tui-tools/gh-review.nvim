-- The review API: what a file explorer adapter may read and do.
--
-- Adapters reach the review only through this module, never through
-- gh_review.state, so they cannot leave it half-changed. Every function is a
-- no-op (returning nil or {}) while no review is loaded.

local state = require("gh_review.state")

---@class gh_review.ReviewFile
---@field path string
---@field change_type "ADDED"|"MODIFIED"|"DELETED"|"RENAMED"|"COPIED"
---@field additions integer
---@field deletions integer
---@field viewed "unviewed"|"viewed"|"dismissed"
---@field sync "ok"|"remote"|"local"
---@field threads { total: integer, unresolved: integer }

---@class gh_review.ReviewPR
---@field number integer
---@field title string
---@field url string
---@field owner string
---@field name string

---@class gh_review.Review
local M = {}

local function loaded()
  return state.get_pr_id() ~= ""
end

local function thread_counts(path)
  local total, unresolved = 0, 0
  for _, t in ipairs(state.get_threads_for_file(path)) do
    total = total + 1
    if not state.get(t, "isResolved", false) then
      unresolved = unresolved + 1
    end
  end
  return { total = total, unresolved = unresolved }
end

---@return gh_review.ReviewFile[]
function M.files()
  if not loaded() then return {} end
  local ret = {}
  for _, f in ipairs(state.get_changed_files()) do
    local path = state.get(f, "path", "")
    ret[#ret + 1] = {
      path = path,
      change_type = state.get(f, "changeType", "MODIFIED"),
      additions = state.get(f, "additions", 0),
      deletions = state.get(f, "deletions", 0),
      viewed = state.get_viewed_state(path),
      sync = state.get_sync_state(path),
      threads = thread_counts(path),
    }
  end
  return ret
end

---@return string?
function M.current_file()
  if not loaded() then return nil end
  local path = state.get_diff_path()
  if path == "" then return nil end
  return path
end

---@return gh_review.ReviewPR?
function M.pr()
  if not loaded() then return nil end
  return {
    number = state.get_pr_number(),
    title = state.get_pr_title(),
    url = string.format("https://%s/%s/%s/pull/%d",
      state.get_host(), state.get_owner(), state.get_name(), state.get_pr_number()),
    owner = state.get_owner(),
    name = state.get_name(),
  }
end

---@param path string
---@param opts? { win?: integer }
function M.open_file(path, opts)
  if not loaded() then return end
  opts = opts or {}
  if opts.win and vim.api.nvim_win_is_valid(opts.win) then
    vim.api.nvim_set_current_win(opts.win)
  end
  require("gh_review.diff").open(path)
end

---@param from? string
---@return string?
function M.next_file_with_thread(from)
  if not loaded() then return nil end
end

---@param from? string
---@return string?
function M.prev_file_with_thread(from)
  if not loaded() then return nil end
end

---@param paths string[]
---@param viewed boolean
function M.set_viewed(paths, viewed)
  if not loaded() then return end
end

-- Refetch the PR from GitHub without touching the working tree.
function M.refresh()
  if not loaded() then return end
end

-- Pull the PR's new commits (checkout mode), then refetch.
function M.update()
  if not loaded() then return end
end

return M
