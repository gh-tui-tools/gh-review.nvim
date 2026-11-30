-- Glyphs the UI draws. A glyph the user configured wins; otherwise a Nerd Font
-- glyph when one is likely installed, else a plain Unicode one.

local config = require("gh_review.config")

local M = {}

local NERD = { behind = "\u{f071}" } -- nf-fa-warning
local PLAIN = { behind = "⚠" }

-- Neither mini.icons nor nvim-web-devicons has a warning icon, but both draw
-- from a Nerd Font, so either one being present means that font is installed.
function M.has_nerd_font()
  if vim.g.have_nerd_font ~= nil then return vim.g.have_nerd_font == true end
  if _G.MiniIcons then return true end
  return (pcall(require, "nvim-web-devicons"))
end

function M.get(name)
  local configured = config.options.icons[name]
  if configured then return configured end
  return (M.has_nerd_font() and NERD or PLAIN)[name]
end

return M
