-- PR state management.  Holds all data for the currently active review.

local url = require("gh_review.url")
local remotes = require("gh_review.remotes")

local M = {}

-- Namespace for extmarks (signs, virtual text)
M.ns = vim.api.nvim_create_namespace("gh_review")

-- Helper: get a value from a table, treating vim.NIL as nil.
local function get(t, key, default)
  if t == nil or t == vim.NIL then
    return default
  end
  local val = t[key]
  if val == nil or val == vim.NIL then
    return default
  end
  return val
end

M.get = get

-- PR metadata
local pr_id = ""
local pr_number = 0
local pr_title = ""
local pr_state = ""
local base_ref = ""
local base_oid = ""
local head_ref = ""
local head_oid = ""
local head_repo_owner = ""
local head_repo_name = ""
local merge_base_oid = ""

-- Repo info
local repo_owner = ""
local repo_name = ""
local repo_host = ""
-- The local remote that points at the repo, or "" if none does
local repo_remote = ""

-- Changed files: list of tables with path, additions, deletions, changeType
local changed_files = {}

-- GitHub's viewerViewedState by path: "VIEWED" or "DISMISSED"; absent is unviewed.
-- DISMISSED is a file marked viewed that a later push changed.
local viewed_states = {}

-- Paths whose working tree differs from the loaded head, and paths the server
-- head changed since the loaded head. Sets keyed by path.
local local_changed = {}
local remote_changed = {}

-- The PR head GitHub reports now. The loaded head (head_oid) only moves when
-- the user pulls, so the two differ while new commits wait to be pulled.
local server_head_oid = ""

-- Review threads indexed by id
local threads = {}

-- Pending review id (empty string if no active pending review)
local pending_review_id = ""

-- Buffer and window IDs
local files_bufnr = -1
local left_bufnr = -1
local right_bufnr = -1
local thread_bufnr = -1
local thread_winid = -1

-- Current diff file path
local diff_path = ""
local is_local_checkout = false

-- Window options (foldmethod/signcolumn/number) saved before a local-checkout
-- diff overrides them on the real file's window, so close_diff can restore them.
local saved_win_opts = nil

-- ------- Getters / Setters -------

function M.get_pr_id() return pr_id end
function M.get_pr_number() return pr_number end
function M.get_pr_title() return pr_title end
function M.get_pr_state() return pr_state end
function M.get_base_ref() return base_ref end
function M.get_base_oid() return base_oid end
function M.get_head_ref() return head_ref end
function M.get_head_oid() return head_oid end
function M.get_head_repo_owner() return head_repo_owner end
function M.get_head_repo_name() return head_repo_name end

function M.get_merge_base_oid() return merge_base_oid end
function M.set_merge_base_oid(oid) merge_base_oid = oid end

function M.get_owner() return repo_owner end
function M.get_name() return repo_name end
function M.get_host() return repo_host end
function M.get_remote() return repo_remote end

function M.get_changed_files() return changed_files end

function M.is_file_checked(path) return viewed_states[path] == "VIEWED" end
function M.set_file_checked(path, checked)
  viewed_states[path] = checked and "VIEWED" or nil
end

local VIEWED_TO_GITHUB = { viewed = "VIEWED", dismissed = "DISMISSED", unviewed = nil }

-- Set a file to "viewed", "dismissed", or "unviewed".
function M.set_viewed_state(path, viewed)
  viewed_states[path] = VIEWED_TO_GITHUB[viewed]
end

-- "viewed", "dismissed", or "unviewed".
function M.get_viewed_state(path)
  local v = viewed_states[path]
  if v == "VIEWED" then return "viewed" end
  if v == "DISMISSED" then return "dismissed" end
  return "unviewed"
end

local function to_set(paths)
  local set = {}
  for _, p in ipairs(paths) do set[p] = true end
  return set
end

function M.set_local_changed(paths) local_changed = to_set(paths) end
function M.set_remote_changed(paths) remote_changed = to_set(paths) end

-- "local" when the working tree differs, else "remote" when the server has
-- newer changes, else "ok". A local change is the one the user acts on first.
function M.get_sync_state(path)
  if local_changed[path] then return "local" end
  if remote_changed[path] then return "remote" end
  return "ok"
end

function M.get_server_head_oid() return server_head_oid end
function M.set_server_head_oid(oid) server_head_oid = oid end
function M.set_head_oid(oid) head_oid = oid end

function M.get_pending_review_id() return pending_review_id end
function M.set_pending_review_id(id) pending_review_id = id end
function M.is_review_active() return pending_review_id ~= "" end

-- Buffer/window accessors

function M.get_files_bufnr() return files_bufnr end
function M.set_files_bufnr(nr) files_bufnr = nr end

function M.get_left_bufnr() return left_bufnr end
function M.set_left_bufnr(nr) left_bufnr = nr end

function M.get_right_bufnr() return right_bufnr end
function M.set_right_bufnr(nr) right_bufnr = nr end

function M.get_thread_bufnr() return thread_bufnr end
function M.set_thread_bufnr(nr) thread_bufnr = nr end

function M.get_thread_winid() return thread_winid end
function M.set_thread_winid(id) thread_winid = id end

function M.get_diff_path() return diff_path end
function M.set_diff_path(path) diff_path = path end

function M.is_local_checkout() return is_local_checkout end
function M.set_local_checkout(val) is_local_checkout = val end

function M.get_saved_win_opts() return saved_win_opts end
function M.set_saved_win_opts(opts) saved_win_opts = opts end

-- ------- PR data loading -------

function M.set_pr(data)
  local pr = data.data.repository.pullRequest
  pr_id = pr.id
  pr_number = pr.number
  pr_title = pr.title
  pr_state = pr.state
  base_ref = pr.baseRefName
  base_oid = pr.baseRefOid
  head_ref = pr.headRefName
  head_oid = pr.headRefOid
  local head_repo = get(pr, "headRepository", nil)
  if head_repo then
    head_repo_owner = head_repo.owner.login
    head_repo_name = head_repo.name
  end

  server_head_oid = pr.headRefOid
  M.set_files(pr.files.nodes)

  M.sync_pending_review(pr)
end

-- Replace the changed files and their viewed states from GitHub.
function M.set_files(nodes)
  changed_files = nodes
  viewed_states = {}
  for _, f in ipairs(changed_files) do
    local v = get(f, "viewerViewedState", "")
    if v == "VIEWED" or v == "DISMISSED" then
      viewed_states[f.path] = v
    end
  end
end

-- Apply a refetched pullRequest node. Unlike set_pr, it keeps the loaded head
-- and refs: the diff stays on what the user pulled until they pull again.
function M.apply_server_pr(pr)
  server_head_oid = pr.headRefOid
  pr_title = pr.title
  pr_state = pr.state
  M.set_files(get(get(pr, "files", {}), "nodes", {}))
  M.set_threads(get(get(pr, "reviewThreads", {}), "nodes", {}))
  M.sync_pending_review(pr)
end

-- Track the viewer's pending review from a pullRequest node that selected
-- `reviews(states: PENDING)`. GitHub opens one implicitly for a new thread and
-- removes it once its last comment is deleted, so the plugin must follow the
-- server rather than its own start/submit/discard calls. A node without the
-- field leaves the current value alone.
function M.sync_pending_review(pr)
  local reviews = get(pr, "reviews", nil)
  if not reviews then return end
  pending_review_id = ""
  for _, review in ipairs(get(reviews, "nodes", {})) do
    if review.state == "PENDING" then
      pending_review_id = review.id
      break
    end
  end
end

function M.set_threads(thread_nodes)
  threads = {}
  for _, t in ipairs(thread_nodes) do
    threads[t.id] = t
  end
end

function M.get_threads() return threads end

function M.get_thread(id)
  return threads[id] or {}
end

function M.set_thread(id, data)
  threads[id] = data
end

function M.get_threads_for_file(path)
  local result = {}
  for _, t in pairs(threads) do
    if get(t, "path", "") == path then
      result[#result + 1] = t
    end
  end
  return result
end

-- ------- Repo detection -------

-- Set the repo from the clone's base remote (see remotes.pick_base()).
function M.get_repo_info()
  local base = remotes.pick_base(remotes.list())
  if not base then
    vim.notify("[gh-review] Not in a git repository or no remotes", vim.log.levels.ERROR)
    return false
  end

  local info = url.parse_remote(base.url)
  if info then
    repo_owner = info.owner
    repo_name = info.name
    repo_host = url.web_host(info)
    repo_remote = base.name
    return true
  end

  vim.notify("[gh-review] Could not parse Git remote URL: " .. base.url, vim.log.levels.ERROR)
  return false
end

function M.set_repo_info(owner, name, host, remote)
  repo_owner = owner
  repo_name = name
  repo_host = host or "github.com"
  repo_remote = remote or ""
end

-- ------- Participants -------

function M.get_participants()
  local seen = {}
  local result = {}
  for _, t in pairs(threads) do
    local comments_obj = get(t, "comments", {})
    local comments = get(comments_obj, "nodes", {})
    for _, c in ipairs(comments) do
      local author_obj = get(c, "author", {})
      local login = get(author_obj, "login", "")
      if login ~= "" and not seen[login] then
        seen[login] = true
        result[#result + 1] = login
      end
    end
  end
  table.sort(result)
  return result
end

-- ------- Reset -------

function M.reset()
  pr_id = ""
  pr_number = 0
  pr_title = ""
  pr_state = ""
  base_ref = ""
  base_oid = ""
  head_ref = ""
  head_oid = ""
  head_repo_owner = ""
  head_repo_name = ""
  merge_base_oid = ""
  repo_owner = ""
  repo_name = ""
  repo_host = ""
  repo_remote = ""
  changed_files = {}
  viewed_states = {}
  local_changed = {}
  remote_changed = {}
  server_head_oid = ""
  threads = {}
  pending_review_id = ""
  files_bufnr = -1
  left_bufnr = -1
  right_bufnr = -1
  thread_bufnr = -1
  thread_winid = -1
  diff_path = ""
  is_local_checkout = false
  saved_win_opts = nil
end

return M
