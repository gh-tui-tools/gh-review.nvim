-- Owns the file explorer adapter of the open review and routes every
-- changed-files call through it.

local config = require("gh_review.config")

---A file explorer adapter: the changed-files view of a review. The plugin
---calls these; the adapter reads and acts on the review through the
---gh_review.Review API its builder received.
---@class gh_review.FileExplorerAdapter
---@field open fun()
---@field close fun()
---@field toggle fun()
---@field refresh fun() redraw after files, viewed state, sync state, or threads change
---@field reveal? fun(path: string) point at the file now in the diff, without taking focus
---@field is_open? fun(): boolean

local M = {}

local REQUIRED = { "open", "close", "toggle", "refresh" }

---@type gh_review.FileExplorerAdapter?
local adapter = nil

local function warn(msg)
  vim.notify("[gh-review] " .. msg, vim.log.levels.WARN)
end

local function builtin()
  return require("gh_review.files")
end

local function build()
  local builder = config.options.file_explorer
  if type(builder) ~= "function" then return builtin() end

  local ok, result = pcall(builder, require("gh_review.review"))
  if not ok then
    warn("file_explorer builder failed; using the built-in files list: " .. tostring(result))
    return builtin()
  end
  if type(result) ~= "table" then
    warn("file_explorer builder must return a table; using the built-in files list")
    return builtin()
  end
  for _, name in ipairs(REQUIRED) do
    if type(result[name]) ~= "function" then
      warn(string.format("file explorer adapter has no %s(); using the built-in files list", name))
      return builtin()
    end
  end
  return result
end

-- Build the adapter for a review that just loaded.
function M.start()
  M.stop()
  adapter = build()
end

-- Close the adapter of the review that is closing, and drop it.
function M.stop()
  if not adapter then return end
  local a = adapter
  adapter = nil
  a.close()
end

function M.open() if adapter then adapter.open() end end
function M.close() if adapter then adapter.close() end end
function M.toggle() if adapter then adapter.toggle() end end
function M.refresh() if adapter then adapter.refresh() end end

function M.reveal(path)
  if adapter and adapter.reveal then adapter.reveal(path) end
end

function M.is_open()
  if adapter and adapter.is_open then return adapter.is_open() == true end
  return false
end

return M
