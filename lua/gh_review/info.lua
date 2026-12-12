-- Pull request details buffer.

local state = require("gh_review.state")
local win = require("gh_review.win")
local config = require("gh_review.config")

local M = {}

local BUF_NAME = "gh-review://info"

local function render(bufnr)
  local files = state.get_changed_files()
  local additions, deletions = 0, 0
  for _, file in ipairs(files) do
    additions = additions + state.get(file, "additions", 0)
    deletions = deletions + state.get(file, "deletions", 0)
  end

  local head_owner = state.get_head_repo_owner()
  local head_name = state.get_head_repo_name()
  if head_owner == "" then head_owner = state.get_owner() end
  if head_name == "" then head_name = state.get_name() end

  local url = state.get_pr_url()
  if url == "" then
    url = string.format("https://%s/%s/%s/pull/%d",
      state.get_host(), state.get_owner(), state.get_name(), state.get_pr_number())
  end

  local status = state.get_pr_state()
  if state.get_pr_is_draft() then status = status .. " (draft)" end

  local lines = {
    state.get_pr_title(),
    string.format("PR #%d · %s", state.get_pr_number(), status),
    url,
    "",
    "Author: " .. (state.get_pr_author() ~= "" and state.get_pr_author() or "Unknown"),
    string.format("Base: %s/%s:%s", state.get_owner(), state.get_name(), state.get_base_ref()),
    string.format("Head: %s/%s:%s", head_owner, head_name, state.get_head_ref()),
    string.format("Changes: %d files, +%d / -%d", #files, additions, deletions),
    "",
    "Description",
  }

  local body = state.get_pr_body()
  if body == "" then
    lines[#lines + 1] = "(No description)"
  else
    body = body:gsub("\r\n", "\n"):gsub("\r", "\n")
    vim.list_extend(lines, vim.split(body, "\n", { plain = true }))
  end

  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
end

function M.open()
  if state.get_pr_id() == "" then
    vim.notify("[gh-review] No PR loaded. Use :GHReview {number|url} first.", vim.log.levels.ERROR)
    return
  end

  local bufnr = vim.fn.bufnr(BUF_NAME)
  if bufnr ~= -1 and vim.fn.bufexists(bufnr) == 1 then
    local winid = vim.fn.bufwinid(bufnr)
    if winid ~= -1 then
      vim.fn.win_gotoid(winid)
      render(bufnr)
      return
    end
  else
    bufnr = vim.fn.bufnr(BUF_NAME, true)
  end

  vim.cmd("botright split")
  vim.cmd("resize 15")
  vim.cmd("buffer " .. bufnr)

  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].filetype = "gh-review-info"
  vim.wo.wrap = true
  vim.wo.number = false
  vim.wo.relativenumber = false
  vim.wo.signcolumn = "no"
  vim.keymap.set("n", "q", function()
    win.close_current()
  end, { buffer = bufnr, silent = true, desc = "Close PR info" })

  local toggle_key = config.options.keymaps.diff.info
  if type(toggle_key) == "string" then
    vim.keymap.set("n", toggle_key, function()
      M.toggle()
    end, { buffer = bufnr, silent = true, desc = "Toggle PR info" })
  end

  render(bufnr)
end

function M.toggle()
  local bufnr = vim.fn.bufnr(BUF_NAME)
  if bufnr ~= -1 and vim.fn.bufexists(bufnr) == 1 then
    local winid = vim.fn.bufwinid(bufnr)
    if winid ~= -1 then
      vim.fn.win_gotoid(winid)
      win.close_current()
      return
    end
  end

  M.open()
end

return M
