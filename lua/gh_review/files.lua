-- Changed files list buffer.

local state = require("gh_review.state")
local config = require("gh_review.config")
local win = require("gh_review.win")

local M = {}

local BUF_NAME = "gh-review://files"

local function change_type_to_flag(change_type)
  if change_type == "ADDED" then return "A"
  elseif change_type == "DELETED" then return "D"
  elseif change_type == "RENAMED" then return "R"
  elseif change_type == "COPIED" then return "C"
  end
  return "M"
end

local function render()
  local files = state.get_changed_files()
  local lines = {}
  local pr_title = state.get_pr_title()
  local pr_number = state.get_pr_number()
  local pr_url = string.format("https://%s/%s/%s/pull/%d",
    state.get_host(), state.get_owner(), state.get_name(), pr_number)
  lines[#lines + 1] = string.format("%s: %s", pr_url, pr_title)
  lines[#lines + 1] = string.format("Files changed (%d)", #files)
  lines[#lines + 1] = ""

  for _, f in ipairs(files) do
    local flag = change_type_to_flag(state.get(f, "changeType", "MODIFIED"))
    local additions = state.get(f, "additions", 0)
    local deletions = state.get(f, "deletions", 0)
    local path = state.get(f, "path", "")

    local file_threads = state.get_threads_for_file(path)
    local thread_count = #file_threads
    local thread_info = ""
    if thread_count > 0 then
      thread_info = string.format("  [%d thread%s]", thread_count, thread_count > 1 and "s" or "")
    end

    local checkbox = state.is_file_checked(path) and "[x]" or "[ ]"
    lines[#lines + 1] = string.format("%s +%-4d -%-4d %s  %s%s", checkbox, additions, deletions, flag, path, thread_info)
  end

  local bufnr = state.get_files_bufnr()
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false

  local winid = vim.fn.bufwinid(bufnr)
  if winid ~= -1 then
    local cursor = vim.api.nvim_win_get_cursor(winid)
    local line_count = vim.api.nvim_buf_line_count(bufnr)
    local row = math.max(4, math.min(cursor[1], line_count))
    vim.api.nvim_win_set_cursor(winid, { row, cursor[2] })
  end
end

local function path_under_cursor()
  local lnum = vim.fn.line(".")
  -- First 3 lines are header
  if lnum <= 3 then return nil end
  local file_idx = lnum - 3 -- 1-indexed: line 4 = file 1
  local files = state.get_changed_files()
  if file_idx < 1 or file_idx > #files then return nil end
  return files[file_idx].path
end

-- Flip a file's reviewed state and sync it to GitHub as "Viewed". Shared by
-- the files list and the diff view.
function M.toggle_viewed(path)
  -- Optimistically flip locally (M.rerender keeps the cursor in place), then
  -- sync the "Viewed" state to GitHub.
  local checked = not state.is_file_checked(path)
  state.set_file_checked(path, checked)
  M.rerender()

  local api = require("gh_review.api")
  local graphql = require("gh_review.graphql")
  local mutation = checked and graphql.MUTATION_MARK_FILE_VIEWED or graphql.MUTATION_UNMARK_FILE_VIEWED
  local vars = { pullRequestId = state.get_pr_id(), path = path }
  api.graphql(mutation, vars, function(result, err)
    local data = ((result or {}).data) or {}
    local ok = not err and (data.markFileAsViewed or data.unmarkFileAsViewed)
    if not ok then
      -- Revert, unless the user re-toggled this file while the request was in
      -- flight (which would make this a stale response we'd be clobbering).
      if state.is_file_checked(path) == checked then
        state.set_file_checked(path, not checked)
        M.rerender()
      end
    end
  end)
  return checked
end

local function toggle_checked_under_cursor()
  local path = path_under_cursor()
  if path then M.toggle_viewed(path) end
end

local function open_file_under_cursor()
  local path = path_under_cursor()
  if path then require("gh_review.diff").open(path) end
end

local function refresh_and_render()
  require("gh_review").refresh_threads()
end

-- Action declaration for the files list. Drives both keymap application and
-- the README/help mapping tables. M.close is referenced through a closure
-- because it is defined further down the module.
local ACTIONS = {
  open          = { { "n", open_file_under_cursor,      "Open diff" } },
  toggle_viewed = { { "n", toggle_checked_under_cursor, "Toggle file reviewed" } },
  refresh       = { { "n", refresh_and_render,          "Refresh threads" } },
  toggle_files  = { { "n", function() M.close() end,    "Close files list" } },
  close         = { { "n", function() M.close() end,    "Close files list" } },
}

local function setup_buffer()
  local bufnr = state.get_files_bufnr()
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].modifiable = false

  local winid = vim.fn.bufwinid(bufnr)
  if winid ~= -1 then
    vim.wo[winid].wrap = false
    vim.wo[winid].number = false
    vim.wo[winid].relativenumber = false
    vim.wo[winid].signcolumn = "no"
    vim.wo[winid].list = false
    vim.wo[winid].winfixheight = true
  end

  vim.bo[bufnr].filetype = "gh-review-files"

  -- Keymaps
  config.apply_keymaps(bufnr, "files", ACTIONS)
end

function M.open()
  -- Reuse existing buffer if it exists
  local bufnr = state.get_files_bufnr()
  if bufnr ~= -1 and vim.fn.bufexists(bufnr) == 1 then
    local winid = vim.fn.bufwinid(bufnr)
    if winid ~= -1 then
      vim.fn.win_gotoid(winid)
      render()
      return
    end
  end

  -- Create a new split at the bottom. :split rather than :new, because
  -- :new would open a throwaway empty buffer that is orphaned the moment
  -- the window is pointed at the files buffer below.
  vim.cmd("botright split")
  vim.cmd("resize 12")
  local new_bufnr = vim.fn.bufnr(BUF_NAME, true)
  vim.cmd("buffer " .. new_bufnr)
  state.set_files_bufnr(new_bufnr)

  setup_buffer()
  render()
end

-- Open (or jump to) the files list with the cursor on `path`'s line.
function M.focus(path)
  M.open()
  for idx, f in ipairs(state.get_changed_files()) do
    if f.path == path then
      vim.api.nvim_win_set_cursor(0, { idx + 3, 0 })
      return
    end
  end
end

function M.close()
  local bufnr = state.get_files_bufnr()
  if bufnr ~= -1 and vim.fn.bufexists(bufnr) == 1 then
    local winid = vim.fn.bufwinid(bufnr)
    if winid ~= -1 then
      vim.fn.win_gotoid(winid)
      win.close_current()
      -- Let diff windows expand into the freed space and redraw.
      vim.cmd("wincmd =")
      local left_winid = vim.fn.bufwinid(state.get_left_bufnr())
      if left_winid ~= -1 then
        vim.fn.win_gotoid(left_winid)
        vim.cmd([[execute "normal! \<C-e>\<C-y>"]])
      end
      local right_winid = vim.fn.bufwinid(state.get_right_bufnr())
      if right_winid ~= -1 then
        vim.fn.win_gotoid(right_winid)
        vim.cmd([[execute "normal! \<C-e>\<C-y>"]])
      end
    end
  end
end

function M.toggle()
  local bufnr = state.get_files_bufnr()
  if bufnr ~= -1 and vim.fn.bufexists(bufnr) == 1 and vim.fn.bufwinid(bufnr) ~= -1 then
    M.close()
  else
    M.open()
  end
end

function M.rerender()
  local bufnr = state.get_files_bufnr()
  if bufnr ~= -1 and vim.fn.bufexists(bufnr) == 1 then
    local winid = vim.fn.bufwinid(bufnr)
    if winid ~= -1 then
      local save_winid = vim.fn.win_getid()
      vim.fn.win_gotoid(winid)
      render()
      vim.fn.win_gotoid(save_winid)
    end
  end
end

return M
