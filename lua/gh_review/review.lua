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

local function explorer()
  return require("gh_review.explorer")
end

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

-- Open the diff for `path`. The diff replaces the window `opts.win` (default:
-- the current one). The contents load asynchronously, so `opts.on_open` runs
-- once the diff is on screen, e.g. to move focus back to the explorer.
---@param path string
---@param opts? { win?: integer, on_open?: fun() }
function M.open_file(path, opts)
  if not loaded() then return end
  opts = opts or {}
  if opts.win and vim.api.nvim_win_is_valid(opts.win) then
    vim.api.nvim_set_current_win(opts.win)
  end
  require("gh_review.diff").open(path, opts.on_open or function() end)
end

-- Walk the files from `from` in `step` direction, wrapping around, and return
-- the first other file with an unresolved thread.
local function file_with_thread(from, step)
  if not loaded() then return nil end
  local files = M.files()
  local n = #files
  if n == 0 then return nil end
  from = from or M.current_file()
  local start = step > 0 and 0 or n + 1
  for i, f in ipairs(files) do
    if f.path == from then start = i break end
  end
  for k = 1, n do
    local f = files[((start - 1 + k * step) % n) + 1]
    if f.path ~= from and f.threads.unresolved > 0 then
      return f.path
    end
  end
  return nil
end

---@param from? string defaults to the current diff file
---@return string?
function M.next_file_with_thread(from)
  return file_with_thread(from, 1)
end

---@param from? string defaults to the current diff file
---@return string?
function M.prev_file_with_thread(from)
  return file_with_thread(from, -1)
end

-- Mark `paths` viewed (or not) on GitHub in one request. The explorer shows
-- the change at once; if the request fails, each file goes back to its
-- previous state and the PR is refetched, because GitHub may have applied
-- some of the aliased mutations before the one that failed.
---@param paths string[]
---@param viewed boolean
function M.set_viewed(paths, viewed)
  if not loaded() then return end
  local target = viewed and "viewed" or "unviewed"
  local changed, previous = {}, {}
  for _, path in ipairs(paths) do
    local before = state.get_viewed_state(path)
    if before ~= target and not previous[path] then
      changed[#changed + 1] = path
      previous[path] = before
    end
  end
  if #changed == 0 then return end

  for _, path in ipairs(changed) do state.set_viewed_state(path, target) end
  explorer().refresh()

  local graphql = require("gh_review.graphql")
  local vars = { pullRequestId = state.get_pr_id() }
  for i, path in ipairs(changed) do vars["path" .. (i - 1)] = path end
  require("gh_review.api").graphql(graphql.mutation_set_viewed(#changed, viewed), vars, function(_, err)
    if not err then return end
    for _, path in ipairs(changed) do
      -- Leave alone a file the user toggled again while the request ran.
      if state.get_viewed_state(path) == target then
        state.set_viewed_state(path, previous[path])
      end
    end
    explorer().refresh()
    M.refresh()
  end)
end

local refreshing = false
-- on_done callbacks of refreshes requested while one ran; the running one serves them.
local waiting = {}
-- The server head we last told the user about, so each new head is announced once.
local announced_head = ""

-- Set sync = remote on the files the server head changed since the loaded
-- head, then call `done`. A failed compare keeps the previous flags.
local function update_remote_changes(done)
  local loaded_head, server_head = state.get_head_oid(), state.get_server_head_oid()
  if server_head == "" or server_head == loaded_head then
    state.set_remote_changed({})
    return done()
  end
  local endpoint = string.format("repos/%s/%s/compare/%s...%s",
    state.get_owner(), state.get_name(), loaded_head, server_head)
  require("gh_review.api").run_async({ "api", endpoint }, function(stdout, stderr)
    if stderr == "" then
      local ok, parsed = pcall(vim.json.decode, stdout)
      if ok and type(parsed) == "table" then
        state.set_remote_changed(vim.tbl_map(function(f) return f.filename end, parsed.files or {}))
      end
    end
    if announced_head ~= server_head then
      announced_head = server_head
      vim.notify(string.format("[gh-review] PR has new commits (%s); press R to pull", server_head:sub(1, 7)))
    end
    done()
  end)
end

-- Refetch the PR from GitHub: files, viewed states, threads, and the server
-- head. The working tree and the loaded head stay as they are. `on_done`, if
-- given, runs after a successful refresh. A call while one runs sends no
-- second request; its on_done runs when the running one finishes.
---@param on_done? fun()
function M.refresh(on_done)
  if not loaded() then return end
  if on_done then waiting[#waiting + 1] = on_done end
  if refreshing then return end
  local pr_id = state.get_pr_id()
  local graphql = require("gh_review.graphql")
  local vars = { owner = state.get_owner(), name = state.get_name(), number = state.get_pr_number() }
  refreshing = true
  local ok, err = pcall(require("gh_review.api").graphql, graphql.QUERY_PR_DETAILS, vars, function(result, gql_err)
    refreshing = false
    local callbacks = waiting
    waiting = {}
    -- Drop a response for a review that closed or changed while it ran.
    if gql_err or state.get_pr_id() ~= pr_id then return end
    local pr = (((result or {}).data or {}).repository or {}).pullRequest
    if not pr then return end
    state.apply_server_pr(pr)
    update_remote_changes(function()
      require("gh_review.diff").refresh_signs()
      explorer().refresh()
      for _, fn in ipairs(callbacks) do fn() end
    end)
  end)
  if not ok then
    refreshing = false
    waiting = {}
    error(err, 0)
  end
end

-- Move the loaded head to the server head, then reload what depends on it.
local function adopt_server_head()
  state.set_head_oid(state.get_server_head_oid())
  state.set_remote_changed({})
  require("gh_review").fetch_merge_base(function()
    local path = M.current_file()
    if path then require("gh_review.diff").open(path) end
    require("gh_review.watch").check_local()
    explorer().refresh()
  end)
end

-- What to pull: the head branch from the remote of the head repo, or else the
-- PR's pull/N/head ref from the base remote, which also covers a deleted fork.
local function pull_source()
  local remotes = require("gh_review.remotes")
  local remote = remotes.find(remotes.list(), state.get_host(),
    state.get_head_repo_owner(), state.get_head_repo_name())
  if remote then return remote, state.get_head_ref() end
  return state.get_remote(), string.format("pull/%d/head", state.get_pr_number())
end

-- Pull the PR's new commits into the working tree (checkout mode), then
-- refetch and move the loaded head to the server head. If git fails, the
-- review stays on the old head.
function M.update()
  if not loaded() then return end
  local pr_id = state.get_pr_id()
  local function refetch()
    M.refresh(function()
      if state.get_pr_id() == pr_id then adopt_server_head() end
    end)
  end
  if not state.is_local_checkout() then return refetch() end

  print("Pulling new commits...")
  local remote, ref = pull_source()
  require("gh_review.api").run_cmd_async({ "git", "pull", "--rebase", "--autostash", remote, ref }, function(_, stderr, code)
    if code ~= 0 then
      vim.notify("[gh-review] git pull failed: " .. vim.trim(stderr), vim.log.levels.ERROR)
      return
    end
    refetch()
  end)
end

return M
