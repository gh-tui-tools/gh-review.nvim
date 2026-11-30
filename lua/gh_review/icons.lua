-- Glyphs the UI draws, from a built-in set or a map the user configured.

local M = {}

M.SETS = {
  ascii = {
    behind = "!",
  },
  nerdicons = {
    behind = "\u{f071}", -- nf-fa-warning
  },
}

-- Neither mini.icons nor nvim-web-devicons has a warning icon, but both draw
-- from a Nerd Font, so either one being present means that font is installed.
function M.has_nerd_font()
  if vim.g.have_nerd_font ~= nil then return vim.g.have_nerd_font == true end
  if _G.MiniIcons then return true end
  return (pcall(require, "nvim-web-devicons"))
end

-- Required here, not at load, because config requires this module for SETS.
function M.get(name)
  local option = require("gh_review.config").options.icons
  if type(option) == "table" then return option[name] end
  local set = option or (M.has_nerd_font() and "nerdicons" or "ascii")
  return M.SETS[set][name]
end

return M
