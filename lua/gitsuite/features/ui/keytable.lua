---@module 'gitsuite.features.ui.keytable'
--- The key table of a panel (`:Git ui panel`, `:Git ui log`): one list per
--- panel from which its mappings, its footer legend and its `?` list are all
--- built, so the three cannot drift apart.

local api = vim.api

local M = {}

---@class Gitsuite.Ui.Key
---@field id? string action name, what `setup()` overrides the keys by
---@field keys string[] left-hand sides (the defaults, until `resolve`)
---@field label? string footer text, `"<key> <words>"`; no label: only in `?`
---@field when? fun(): boolean the footer shows the label only while it holds
---@field desc string
---@field run fun()
---@field visual? fun() the same key in Visual mode

---@type table<string, { keys: Gitsuite.Ui.Key[], user: any, out: Gitsuite.Ui.Key[] }>
local resolved = {}

--- Say two actions that ended on one key, and an action on a key in `reserved`:
--- only one of them can work.
---@param keys Gitsuite.Ui.Key[] resolved
---@param surface string
---@param reserved table<string, string> lhs -> what it does already
local function report_conflicts(keys, surface, reserved)
  local order, by_key = {}, {}
  for lhs, what in pairs(reserved) do
    by_key[vim.keycode(lhs)] = { key = lhs, actions = {}, reserved = what }
  end
  for _, k in ipairs(keys) do
    for _, lhs in ipairs(k.keys) do
      -- `<C-l>` and `<C-L>` are one key
      local code = vim.keycode(lhs)
      local at = by_key[code]
      if not at then
        at = { key = lhs, actions = {} }
        by_key[code] = at
      end
      if at.actions[#at.actions] ~= k.id then
        at.actions[#at.actions + 1] = k.id
        if #at.actions == (at.reserved and 1 or 2) then order[#order + 1] = at end
      end
    end
  end
  for _, at in ipairs(order) do
    local who = table.concat(at.actions, ", ")
    local text = at.reserved
        and ("%s.keymaps: %s takes the key %s, which %s"):format(surface, who, at.key, at.reserved)
      or ("%s.keymaps: %s share the key %s; only the one bound last works"):format(
        surface,
        who,
        at.key
      )
    require("gitsuite.util.notify").warn(text .. " -- give it another key, or false")
  end
end

--- The table with the keys `setup()` gave its actions: `user[id]` is a key, a
--- list of keys or `false` (no key), `user == false` unbinds every action. The
--- reading of those values, and the report of a name that is no action, are
--- those of `lib.nvim.bindings.keymap`. A footer label follows its key.
---@param keys Gitsuite.Ui.Key[] every entry with an `id`
---@param surface "panel"|"dashboard"
---@param user table|false|nil `<surface>.keymaps`
---@param reserved? table<string, string> keys the window uses itself
---@return Gitsuite.Ui.Key[]
function M.resolve(keys, surface, user, reserved)
  local hit = resolved[surface]
  if hit and hit.keys == keys and vim.deep_equal(hit.user, user) then return hit.out end

  local actions, order = {}, {}
  for _, k in ipairs(keys) do
    actions[k.id] = { default = k.keys, rhs = k.run, desc = k.desc }
    order[#order + 1] = k.id
  end
  local records = require("lib.nvim.bindings.keymap").register(
    "gitsuite",
    { actions = actions, order = order },
    user or nil,
    { surface = surface, bind = false }
  )
  local off = user == false
    or (type(user) == "table" and (user.preset == false or user.enable == false))
  local lhs = {}
  for _, record in ipairs(records) do
    lhs[record.name] = lhs[record.name] or {}
    if record.lhs and not off then table.insert(lhs[record.name], record.lhs) end
  end

  local out = {}
  for i, k in ipairs(keys) do
    local entry = vim.tbl_extend("force", {}, k)
    entry.keys = lhs[k.id] or {}
    if k.label and not vim.deep_equal(entry.keys, k.keys) then
      -- footer and legend split a label at its first blank: a blank in the key itself is written out
      local first = entry.keys[1] and entry.keys[1]:gsub(" ", "<Space>"):gsub("\t", "<Tab>")
      entry.label = first and (first .. " " .. k.label:match("^%S+%s+(.*)$")) or nil
    end
    out[i] = entry
  end
  resolved[surface] =
    { keys = keys, user = type(user) == "table" and vim.deepcopy(user) or user, out = out }
  report_conflicts(out, surface, reserved or {})
  return out
end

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
    -- an action whose key was switched off is not one of the keys
    if lhs ~= "" then
      rows[#rows + 1] = { lhs, k.desc .. (k.visual and " (also Visual)" or "") }
      widest = math.max(widest, vim.fn.strdisplaywidth(lhs))
    end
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

--- Mark the whole row the cursor is on in a `?` list, in the colour the kit's
--- own menus mark theirs with.
---@param surf Lib.UI.Kit.Surface|nil the list's float
function M.mark_row(surf)
  if not surf then return end
  vim.wo[surf.winid].cursorline = true
  require("lib.nvim.ui.winhighlight").update(surf.winid, {
    CursorLine = require("lib.nvim.ui.kit.theme").scoped_group(surf.winid, "KitSelection"),
  })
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
  M.mark_row(require("ui.kit").viewer({
    lines = lines,
    title = title,
    filetype = "gitsuite-help",
    width = math.min(width + 2, math.floor(vim.o.columns * 0.9)),
    height = math.min(#lines, math.floor(vim.o.lines * 0.8)),
  }))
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
