---@module 'gitsuite.features.ui.keytable'
--- The key table of a panel (`:Git ui panel`, `:Git ui log`): one list per
--- panel from which its mappings, its footer legend and its `?` list are all
--- built, so the three cannot drift apart.

local api = vim.api

local M = {}

---@class Gitsuite.Ui.Key
---@field keys string[] left-hand sides
---@field label? string footer text, `"<key> <words>"`; no label: only in `?`
---@field when? fun(): boolean the footer shows the label only while it holds
---@field desc string
---@field run fun()
---@field visual? fun() the same key in Visual mode

--- The footer chunks: the labels whose `when` holds, key and words in two
--- highlight groups.
---@param keys Gitsuite.Ui.Key[]
---@param key_hl string
---@param muted_hl string
---@return { [1]: string, [2]: string }[]
function M.footer(keys, key_hl, muted_hl)
  local chunks = {}
  for _, k in ipairs(keys) do
    if k.label and (not k.when or k.when()) then
      local key, text = k.label:match("^(%S+)%s+(.*)$")
      if #chunks > 0 then chunks[#chunks + 1] = { "  ", muted_hl } end
      chunks[#chunks + 1] = { key, key_hl }
      chunks[#chunks + 1] = { " " .. text, muted_hl }
    end
  end
  return chunks
end

--- The lines of the `?` list: one row per entry, the keys in one column.
---@param keys Gitsuite.Ui.Key[]
---@param heading string
---@return string[]
function M.help_lines(keys, heading)
  local rows, widest = {}, 0
  for _, k in ipairs(keys) do
    local lhs = table.concat(k.keys, " ")
    rows[#rows + 1] = { lhs, k.desc .. (k.visual and " (also Visual)" or "") }
    widest = math.max(widest, vim.fn.strdisplaywidth(lhs))
  end
  local lines = { "", " " .. heading, "" }
  for _, r in ipairs(rows) do
    lines[#lines + 1] = ("  %s%s   %s"):format(
      r[1],
      (" "):rep(widest - vim.fn.strdisplaywidth(r[1])),
      r[2]
    )
  end
  lines[#lines + 1] = ""
  return lines
end

--- Show the `?` list in a viewer float.
---@param keys Gitsuite.Ui.Key[]
---@param heading string first line of the list
---@param title string window title
function M.help(keys, heading, title)
  local lines = M.help_lines(keys, heading)
  local width = 40
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  require("ui.kit").viewer({
    lines = lines,
    title = title,
    filetype = "gitsuite-help",
    width = math.min(width + 2, math.floor(vim.o.columns * 0.9)),
    height = math.min(#lines, math.floor(vim.o.lines * 0.8)),
  })
end

--- Map every key of the table on `bufnr` (Normal mode, and Visual where the
--- entry has `visual`).
---@param keys Gitsuite.Ui.Key[]
---@param bufnr integer
function M.attach(keys, bufnr)
  for _, k in ipairs(keys) do
    local opts = { buffer = bufnr, nowait = true, desc = "[gitsuite] " .. k.desc }
    for _, lhs in ipairs(k.keys) do
      vim.keymap.set("n", lhs, k.run, opts)
      if k.visual then vim.keymap.set("x", lhs, k.visual, opts) end
    end
  end
end

--- The table without its functions, for the docs and the tests.
---@param keys Gitsuite.Ui.Key[]
---@return { keys: string[], label?: string, desc: string, visual: boolean }[]
function M.list(keys)
  local out = {}
  for i, k in ipairs(keys) do
    out[i] = { keys = k.keys, label = k.label, desc = k.desc, visual = k.visual ~= nil }
  end
  return out
end

--- Set a float's footer to the table's legend (a window gone meanwhile is skipped).
---@param winid integer
---@param chunks { [1]: string, [2]: string }[]
function M.set_footer(winid, chunks)
  pcall(api.nvim_win_set_config, winid, { footer = chunks, footer_pos = "center" })
end

return M
