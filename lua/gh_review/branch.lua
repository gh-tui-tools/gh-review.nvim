-- How the local checkout compares with the PR's head on GitHub.

local icons = require("gh_review.icons")

local M = {}

local function git(args, callback)
  vim.system(vim.list_extend({ "git" }, args), { text = true }, function(obj)
    vim.schedule(function() callback(obj.stdout or "", obj.code) end)
  end)
end

local function count(oid, callback)
  git({ "rev-list", "--left-right", "--count", "HEAD..." .. oid }, function(stdout, code)
    local ahead, behind = stdout:match("^(%d+)%s+(%d+)")
    if code ~= 0 or not ahead then return callback(nil) end
    callback({ ahead = tonumber(ahead), behind = tonumber(behind) })
  end)
end

-- Count the commits HEAD has that `oid` lacks (ahead) and the reverse (behind).
-- A clone that is behind has never seen the PR's newest commits, so fetch
-- pull/<number>/head first; the fetch only moves FETCH_HEAD, never a branch.
-- Calls back with { ahead, behind }, or nil when the count is impossible.
function M.compare(oid, remote, pr_number, callback)
  git({ "cat-file", "-e", oid .. "^{commit}" }, function(_, code)
    if code == 0 or remote == "" then return count(oid, callback) end
    git({ "fetch", "--quiet", "--no-tags", remote, string.format("pull/%d/head", pr_number) }, function()
      count(oid, callback)
    end)
  end)
end

-- Text for a status: "up to date", "1 ahead", or "! 2 behind, 1 ahead".
-- Being behind gets the warning icon, since the review then reads stale code;
-- an icon configured as "" drops it.
function M.describe(status)
  if not status then return nil end
  if status.ahead == 0 and status.behind == 0 then return "up to date" end
  local parts = {}
  if status.behind > 0 then parts[#parts + 1] = string.format("%d behind", status.behind) end
  if status.ahead > 0 then parts[#parts + 1] = string.format("%d ahead", status.ahead) end
  local text = table.concat(parts, ", ")
  local icon = icons.get("behind")
  if status.behind > 0 and icon ~= "" then return icon .. " " .. text end
  return text
end

return M
