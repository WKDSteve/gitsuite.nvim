---@module 'gitsuite.features.plugins.report_ui.render'
--- The views of the report tab as text: a model in, `{ lines, marks, items }`
--- out. Pure -- no buffer, no window, no process -- so every view is tested
--- against a fixture report.
---
---   * `lines`  the buffer text; the first line is always a summary of the view
---              (two lines when the list is too narrow for it, `opts.width`);
---   * `marks`  highlights, `{ line, col, end_col, hl }` (0-based line, byte
---              columns), applied by the window as extmarks;
---   * `items`  what a line stands for, by key (`{ kind, name?, sha? }`), indexed
---              by 1-based line number. Built anew on every render: nothing may
---              hold on to a line number across renders.
---
--- A state is always a glyph AND a word ("! breaking"), never colour alone; the
--- glyphs have an ASCII fallback (`model.ascii`). Commit text comes from other
--- people's repositories and goes through `text` before it is printed.

local model = require("gitsuite.features.plugins.report_ui.model")
local text = require("gitsuite.features.plugins.text")

local M = {}

---Glyphs: `[1]` Unicode, `[2]` ASCII.
local GLYPH = {
  breaking = { "!", "!" },
  forward = { "↑", "^" },
  rollback = { "↓", "v" },
  diverged = { "⇅", "~" },
  new = { "+", "+" },
  pinned = { "·", "." },
  error = { "✗", "x" },
  other = { "?", "?" },
  moved = { "↻", "@" },
  unseen = { "•", "*" },
  seen = { " ", " " },
}

---@param m GitSuite.ReportUi.Model
---@param key string
---@return string
local function glyph(m, key)
  return GLYPH[key][m.ascii and 2 or 1]
end

---@class GitSuite.ReportUi.Item
---@field kind "summary"|"plugin"|"commit"|"group"|"unchanged"|"section"|"blank"
---@field name? string
---@field sha? string
---@field tier? "sure"|"probable"|"hints"  A commit line in a breaking section (for `]b`/`[b`).

---@class GitSuite.ReportUi.Mark
---@field line integer     0-based
---@field col integer      byte column, 0-based
---@field end_col integer  exclusive
---@field hl string

---@class GitSuite.ReportUi.RenderOpts
---@field width? integer  The list window's width: a summary wider than it takes two lines.

---@class GitSuite.ReportUi.Rendered
---@field lines string[]
---@field marks GitSuite.ReportUi.Mark[]
---@field items table<integer, GitSuite.ReportUi.Item>

---A builder: lines with their item and highlighted spans.
local function builder()
  local r = { lines = {}, marks = {}, items = {} }
  ---Append a line made of `parts` (`{ text, hl? }` or a plain string).
  ---@param item GitSuite.ReportUi.Item|nil
  ---@param parts (string|{ [1]: string, [2]: string|nil })[]
  function r.add(item, parts)
    local row = #r.lines
    local buf, col = {}, 0
    for _, p in ipairs(parts) do
      local s, hl = p, nil
      if type(p) == "table" then
        s, hl = p[1], p[2]
      end
      buf[#buf + 1] = s
      if hl and #s > 0 then
        r.marks[#r.marks + 1] = { line = row, col = col, end_col = col + #s, hl = hl }
      end
      col = col + #s
    end
    -- A part left empty (no count after a range) must not leave trailing blanks.
    r.lines[row + 1] = (table.concat(buf):gsub("%s+$", ""))
    r.items[row + 1] = item or { kind = "blank" }
  end
  function r.blank()
    r.add(nil, { "" })
  end
  return r
end

---@param s string
---@param width integer
---@return string
local function pad(s, width)
  local w = vim.fn.strdisplaywidth(s)
  if w >= width then return s end
  return s .. string.rep(" ", width - w)
end

---@param sha any
---@return string
local function short(sha)
  return type(sha) == "string" and sha:sub(1, 7) or "?"
end

---@param t any
---@return string
local function day(t)
  return type(t) == "number" and tostring(os.date("%Y-%m-%d", t)) or "?"
end

---@param n integer
---@param word string
---@return string
local function plural(n, word)
  return ("%d %s%s"):format(n, word, n == 1 and "" or "s")
end

---`from..to`, the target's tag or branch after it.
---@param entry GitSuite.Plugins.ReportEntry
---@return string
local function range(entry)
  if not entry.from and not entry.to then return "" end
  -- A fresh install has no "from": only where it landed.
  local s = entry.from and ("%s..%s"):format(short(entry.from), short(entry.to)) or short(entry.to)
  if type(entry.to_label) == "string" and entry.to_label ~= "" then
    s = s .. " (" .. text.one_line(entry.to_label) .. ")"
  end
  return s
end

---Glyph, word and highlight of an entry's state; breaking wins over the
---direction, an error over everything.
---@param m GitSuite.ReportUi.Model
---@param entry GitSuite.Plugins.ReportEntry
---@return string glyph
---@return string word
---@return string hl
local function state_of(m, entry)
  local st = entry.status
  if st == "error" or st == "no_git" then
    return glyph(m, "error"), st == "no_git" and "no clone" or "error", "GitSuitePluginsError"
  end
  local sure, probable = model.breaking(m, entry)
  if sure > 0 then return glyph(m, "breaking"), "breaking", "GitSuitePluginsBreaking" end
  if probable > 0 then return glyph(m, "breaking"), "maybe", "GitSuitePluginsProbable" end
  local pending = m.report.mode == "pending"
  if st == "forward" then
    return glyph(m, "forward"), pending and "available" or "updated", "GitSuitePluginsForward"
  end
  if st == "rollback" then return glyph(m, "rollback"), "rollback", "GitSuitePluginsRollback" end
  if st == "diverged" then return glyph(m, "diverged"), "diverged", "GitSuitePluginsRollback" end
  if st == "new" then return glyph(m, "new"), "new", "GitSuitePluginsForward" end
  if st == "pinned" then return glyph(m, "pinned"), "pinned", "GitSuitePluginsDim" end
  return glyph(m, "other"), text.one_line(st or "unknown"), "GitSuitePluginsDim"
end

---`s` cut to at most `width` display cells, marked with "…" when cut.
---@param s string
---@param width integer
---@return string
local function fit(s, width)
  if vim.fn.strdisplaywidth(s) <= width then return s end
  if width < 1 then return "" end
  local out = ""
  for i = 0, vim.fn.strchars(s) - 1 do
    local nxt = out .. vim.fn.strcharpart(s, i, 1)
    if vim.fn.strdisplaywidth(nxt) > width - 1 then break end
    out = nxt
  end
  return out .. "…"
end

---The first line of every view: what the report is (`plugins updated · <date>
---· <view>`) and its counts. When `width` (the list window's) is too narrow
---for both, the counts go onto a second summary line instead of being cut off
---(the list does not wrap); when even the head is too wide (a long plugin
---name in its detail), `<view>` gets a line of its own, cut with "…" only
---when it alone does not fit.
---@param m GitSuite.ReportUi.Model
---@param r table builder
---@param what string
---@param opts? GitSuite.ReportUi.RenderOpts
local function summary_line(m, r, what, opts)
  local rep = m.report
  local changed, commits, breaking, unseen = 0, 0, 0, 0
  for _, e in ipairs(model.entries(m)) do
    changed = changed + 1
    commits = commits + model.summary(m, e).count
    breaking = breaking + (model.breaking(m, e))
    unseen = unseen + model.unseen(m, e)
  end
  local prefix = ("plugins %s · %s"):format(
    rep.mode or "?",
    type(rep.at) == "number" and os.date("%Y-%m-%d %H:%M", rep.at) or "?"
  )
  local head = prefix .. " · " .. what
  local counts = { ("%s changed, %s"):format(changed, plural(commits, "commit")) }
  if breaking > 0 then counts[#counts + 1] = (", %d breaking"):format(breaking) end
  if unseen > 0 then counts[#counts + 1] = (", %d unseen"):format(unseen) end
  local tail = table.concat(counts)
  local one = head .. " · " .. tail
  local width = opts and opts.width
  if type(width) ~= "number" or vim.fn.strdisplaywidth(one) <= width then
    r.add({ kind = "summary" }, { { one, "GitSuitePluginsHeader" } })
    return
  end
  local out = { head, tail }
  if vim.fn.strdisplaywidth(head) > width then out = { prefix, what, tail } end
  for _, l in ipairs(out) do
    r.add({ kind = "summary" }, { { fit(l, width), "GitSuitePluginsHeader" } })
  end
end

---@param m GitSuite.ReportUi.Model
---@param opts? GitSuite.ReportUi.RenderOpts
---@return GitSuite.ReportUi.Rendered
function M.render_overview(m, opts)
  local r = builder()
  summary_line(m, r, "overview", opts)
  r.blank()

  local entries = model.entries(m)
  if #entries == 0 then
    r.add({ kind = "blank" }, { { "No plugin changed since the last sync", "GitSuitePluginsDim" } })
  end

  local width = 0
  for _, e in ipairs(entries) do
    width = math.max(width, vim.fn.strdisplaywidth(text.one_line(e.name)))
  end
  for _, e in ipairs(entries) do
    local g, word, hl = state_of(m, e)
    local s = model.summary(m, e)
    local parts = {
      { g .. " " .. pad(word, 9), hl },
      " ",
      { pad(text.one_line(e.name), width), "GitSuitePluginsName" },
      "  ",
    }
    if e.status == "error" or e.status == "no_git" then
      parts[#parts + 1] = { text.one_line(e.reason or "could not be read"), "GitSuitePluginsError" }
      parts[#parts + 1] = { "  (r reads it again)", "GitSuitePluginsDim" }
    else
      local rg = range(e)
      if rg ~= "" then
        parts[#parts + 1] = { rg, "GitSuitePluginsSha" }
        parts[#parts + 1] = "  "
      end
      local removed = #model.removed(m, e)
      if s.count > 0 then parts[#parts + 1] = plural(s.count, "commit") end
      if removed > 0 then
        parts[#parts + 1] = (s.count > 0 and ", " or "") .. ("%d removed"):format(removed)
      end
      local unseen = model.unseen(m, e)
      if unseen > 0 then
        parts[#parts + 1] = "  "
        parts[#parts + 1] =
          { ("%s %d unseen"):format(glyph(m, "unseen"), unseen), "GitSuitePluginsUnseen" }
      end
    end
    if model.moved(m, e) then
      parts[#parts + 1] = "  "
      parts[#parts + 1] = { glyph(m, "moved") .. " moved since the report", "GitSuitePluginsStale" }
    end
    r.add({ kind = "plugin", name = e.name }, parts)
  end

  local unchanged = model.unchanged(m)
  if #unchanged > 0 then
    r.blank()
    if m.show_all then
      r.add(
        { kind = "section" },
        { { ("%d unchanged"):format(#unchanged), "GitSuitePluginsSection" } }
      )
      for _, name in ipairs(unchanged) do
        r.add(
          { kind = "unchanged", name = name },
          { "  ", { text.one_line(name), "GitSuitePluginsDim" } }
        )
      end
    else
      r.add(
        { kind = "unchanged" },
        { { ("%d unchanged (A lists them)"):format(#unchanged), "GitSuitePluginsDim" } }
      )
    end
  end
  return r
end

---How wide the list must be to show every plugin row of the overview whole,
---whatever view `m` is in. A row that says why a clone could not be read is
---left out: its reason may be a sentence of git's.
---@param m GitSuite.ReportUi.Model
---@return integer
function M.overview_width(m)
  local status = {}
  for _, e in ipairs(model.entries(m)) do
    status[e.name] = e.status
  end
  local rendered = M.render(model.show(m, { kind = "overview" }))
  local width = 0
  for i, line in ipairs(rendered.lines) do
    local it = rendered.items[i]
    if it.kind == "plugin" and status[it.name] ~= "error" and status[it.name] ~= "no_git" then
      width = math.max(width, vim.fn.strdisplaywidth(line))
    end
  end
  return width
end

---One commit row: seen glyph, short SHA, subject; `with_name` puts the
---plugin's name in front (the digest is flat over all plugins).
---@param m GitSuite.ReportUi.Model
---@param r table builder
---@param name string
---@param c table commit
---@param opts { indent?: string, name_width?: integer, tag?: string, removed?: boolean, tier?: string }
local function commit_row(m, r, name, c, opts)
  -- A removed commit is not something new to read: it carries no seen state.
  local seen = opts.removed or model.is_seen(m, name, c.sha)
  ---@type (string|table)[]
  local parts = { opts.indent or "  " }
  parts[#parts + 1] = seen and glyph(m, "seen") or { glyph(m, "unseen"), "GitSuitePluginsUnseen" }
  parts[#parts + 1] = " "
  if opts.name_width then
    parts[#parts + 1] = { pad(text.one_line(name), opts.name_width), "GitSuitePluginsName" }
    parts[#parts + 1] = "  "
  end
  parts[#parts + 1] = { short(c.sha), "GitSuitePluginsSha" }
  parts[#parts + 1] = " "
  if opts.tag then
    parts[#parts + 1] = { opts.tag, "GitSuitePluginsBreaking" }
    parts[#parts + 1] = " "
  end
  parts[#parts + 1] = text.one_line(c.subject or "")
  r.add({ kind = "commit", name = name, sha = c.sha, tier = opts.tier }, parts)
end

---@param m GitSuite.ReportUi.Model
---@param opts? GitSuite.ReportUi.RenderOpts
---@return GitSuite.ReportUi.Rendered
function M.render_digest(m, opts)
  local r = builder()
  summary_line(m, r, "breaking digest", opts)

  local tiers = {
    { key = "sure", title = "BREAKING" },
    { key = "probable", title = "PROBABLY BREAKING" },
    { key = "hints", title = "HINTS" },
  }
  local rows = { sure = {}, probable = {}, hints = {} }
  local width = 0
  for _, e in ipairs(model.entries(m)) do
    local s = model.summary(m, e)
    for _, t in ipairs(tiers) do
      for _, i in ipairs(s.digest[t.key]) do
        rows[t.key][#rows[t.key] + 1] = { name = e.name, commit = s.commits[i] }
        width = math.max(width, vim.fn.strdisplaywidth(text.one_line(e.name)))
      end
    end
  end

  local any = false
  for _, t in ipairs(tiers) do
    local list = rows[t.key]
    if #list > 0 then
      any = true
      r.blank()
      r.add(
        { kind = "section" },
        { { ("%s (%d)"):format(t.title, #list), "GitSuitePluginsSection" } }
      )
      for _, row in ipairs(list) do
        commit_row(m, r, row.name, row.commit, { name_width = width, tier = t.key })
      end
    end
  end
  if not any then
    r.blank()
    r.add(
      { kind = "blank" },
      { { "No commit of this report looks breaking", "GitSuitePluginsDim" } }
    )
  end
  return r
end

---@param m GitSuite.ReportUi.Model
---@param opts? GitSuite.ReportUi.RenderOpts
---@return GitSuite.ReportUi.Rendered
function M.render_detail(m, opts)
  local r = builder()
  local entry = m.view.kind == "detail" and model.entry(m, m.view.name) or nil
  if not entry then
    summary_line(m, r, "detail", opts)
    r.blank()
    r.add({ kind = "blank" }, { { "This plugin is not in the report", "GitSuitePluginsDim" } })
    return r
  end
  local name = text.one_line(entry.name)
  summary_line(m, r, name, opts)
  r.blank()

  local g, word, hl = state_of(m, entry)
  local head = {
    { g .. " " .. word, hl },
    "  ",
    { name, "GitSuitePluginsName" },
  }
  local rg = range(entry)
  if rg ~= "" then
    head[#head + 1] = "  "
    head[#head + 1] = { rg, "GitSuitePluginsSha" }
  end
  if model.moved(m, entry) then
    head[#head + 1] = "  "
    head[#head + 1] = { glyph(m, "moved") .. " moved since the report", "GitSuitePluginsStale" }
  end
  r.add({ kind = "plugin", name = entry.name }, head)
  if entry.reason then
    r.add(
      { kind = "plugin", name = entry.name },
      { "  ", { text.one_line(entry.reason), "GitSuitePluginsDim" } }
    )
  end

  local s = model.summary(m, entry)
  local d = s.digest
  local shown = {}

  local function section(title, n)
    r.blank()
    r.add(
      { kind = "section", name = entry.name },
      { { ("%s (%d)"):format(title, n), "GitSuitePluginsSection" } }
    )
  end

  -- An AI summary asked for earlier (`plugins.summarize`), labelled as what it
  -- is, the same way the Markdown report labels it.
  local ai = entry.ai_summary
  if type(ai) == "table" and type(ai.text) == "string" and ai.text ~= "" then
    r.blank()
    local item = { kind = "plugin", name = entry.name }
    r.add(item, {
      {
        ("AI SUMMARY (%s, %s) -- generated from commit messages, not verified"):format(
          text.one_line(ai.provider or "unknown"),
          day(ai.at)
        ),
        "GitSuitePluginsSection",
      },
    })
    for _, l in ipairs((text.lines(ai.text, 200))) do
      r.add(item, { "  ", l })
    end
  end

  local breaking = {}
  for _, i in ipairs(d.sure) do
    breaking[#breaking + 1] = { i = i, tag = "[sure]", tier = "sure" }
  end
  for _, i in ipairs(d.probable) do
    breaking[#breaking + 1] = { i = i, tag = "[probable]", tier = "probable" }
  end
  if #breaking > 0 then
    section("BREAKING", #breaking)
    for _, b in ipairs(breaking) do
      shown[b.i] = true
      commit_row(m, r, entry.name, s.commits[b.i], { tag = b.tag, tier = b.tier })
    end
  end

  if #d.groups > 0 then
    local n = 0
    for _, grp in ipairs(d.groups) do
      n = n + #grp.members
    end
    section("GROUPED", n)
    for gi, grp in ipairs(d.groups) do
      local label = grp.kind == "parsers" and "parser updates"
        or text.one_line(grp.label or grp.key)
      r.add(
        { kind = "group", name = entry.name, sha = s.commits[grp.members[1]].sha },
        { "  ", { ("%s ×%d"):format(label, #grp.members), "GitSuitePluginsGroup" } }
      )
      for _, i in ipairs(grp.members) do
        if d.grouped[i] == gi and not shown[i] then
          shown[i] = true
          commit_row(m, r, entry.name, s.commits[i], { indent = "    " })
        end
      end
    end
  end

  local other = {}
  for i = 1, #s.commits do
    if not shown[i] then other[#other + 1] = i end
  end
  if #other > 0 then
    section("OTHER", #other)
    for _, i in ipairs(other) do
      local v = d.verdicts[i]
      commit_row(
        m,
        r,
        entry.name,
        s.commits[i],
        { tag = v and v.tier == "hint" and "[hint]" or nil }
      )
    end
  end

  local removed = model.removed(m, entry)
  if #removed > 0 then
    section(entry.status == "diverged" and "ONLY ON THE OLD SIDE" or "REMOVED", #removed)
    for _, c in ipairs(removed) do
      commit_row(m, r, entry.name, c, { removed = true })
    end
  end
  return r
end

---The preview of one commit. `files` is what the file list knows so far:
---nil (not asked yet) or `"loading"`, a `GitSuite.ReportUi.Files` (`preview.lua`:
---the files, with line counts when the clone has the contents, or an `error`),
---or false for no file section at all.
---@param m GitSuite.ReportUi.Model
---@param name string
---@param sha string
---@param files? false|"loading"|GitSuite.ReportUi.Files
---@return GitSuite.ReportUi.Rendered
function M.render_preview(m, name, sha, files)
  local r = builder()
  local entry = model.entry(m, name)
  local commit, verdict
  if entry then
    local s = model.summary(m, entry)
    for i, c in ipairs(s.commits) do
      if c.sha == sha then
        commit, verdict = c, s.digest.verdicts[i]
      end
    end
    if not commit then
      for _, c in ipairs(entry.commits or {}) do
        if c.sha == sha then commit = c end
      end
    end
  end
  if not commit then
    r.add({ kind = "blank" }, { { "No commit under the cursor", "GitSuitePluginsDim" } })
    return r
  end

  local item = { kind = "commit", name = name, sha = sha }
  r.add(item, { { text.one_line(commit.subject or ""), "GitSuitePluginsHeader" } })
  r.add(item, {
    { text.one_line(commit.author or "?"), "GitSuitePluginsName" },
    " · ",
    day(commit.time),
    " · ",
    { sha, "GitSuitePluginsSha" },
  })
  if verdict and verdict.tier then
    r.add(item, {
      { ("%s %s"):format(glyph(m, "breaking"), verdict.tier), "GitSuitePluginsBreaking" },
      #verdict.rules > 0 and ("  (%s)"):format(table.concat(verdict.rules, ", ")) or "",
    })
  end
  if model.is_seen(m, name, sha) then r.add(item, { { "seen", "GitSuitePluginsDim" } }) end

  local body = type(commit.body) == "string" and vim.trim(commit.body) or ""
  if body ~= "" then
    r.blank()
    for _, l in ipairs((text.lines(body, 200))) do
      r.add(item, { l })
    end
  end

  if files == false then return r end
  r.blank()
  if files == nil or files == "loading" then
    r.add(item, { { "Files: loading...", "GitSuitePluginsDim" } })
  elseif type(files) == "table" and files.error then
    r.add(item, { { "Files: " .. text.one_line(files.error), "GitSuitePluginsDim" } })
  elseif type(files) == "table" and type(files.files) == "table" then
    local list = files.files --[[@as GitSuite.ReportUi.File[] ]]
    if #list == 0 then
      r.add(item, { { "No file changes (an empty commit, or a merge)", "GitSuitePluginsDim" } })
      return r
    end
    local adds, dels, width = 0, 0, 0
    for _, f in ipairs(list) do
      adds, dels = adds + (f.adds or 0), dels + (f.dels or 0)
    end
    local function count(f)
      if f.binary then return "bin" end
      if f.adds then return ("+%d -%d"):format(f.adds, f.dels or 0) end
      return ""
    end
    for _, f in ipairs(list) do
      width = math.max(width, #count(f))
    end
    local total = #list + (files.more or 0)
    local head = ("Files (%d)"):format(total)
    if files.counts then head = head .. ("  +%d -%d"):format(adds, dels) end
    r.add(item, { { head, "GitSuitePluginsSection" } })
    for _, f in ipairs(list) do
      local parts = { "  ", { text.one_line(f.status), "GitSuitePluginsSha" }, " " }
      if files.counts then
        parts[#parts + 1] = { pad(count(f), width), "GitSuitePluginsDim" }
        parts[#parts + 1] = "  "
      end
      parts[#parts + 1] = text.one_line(f.path)
      r.add(item, parts)
    end
    if files.more then
      r.add(item, { { ("  ... and %d more"):format(files.more), "GitSuitePluginsDim" } })
    end
    if files.partial then
      r.add(item, {
        {
          "No line counts: this clone is blobless and keeps no file contents of past commits",
          "GitSuitePluginsDim",
        },
      })
    end
  end
  return r
end

---The view the model shows.
---@param m GitSuite.ReportUi.Model
---@param opts? GitSuite.ReportUi.RenderOpts
---@return GitSuite.ReportUi.Rendered
function M.render(m, opts)
  if m.view.kind == "digest" then return M.render_digest(m, opts) end
  if m.view.kind == "detail" then return M.render_detail(m, opts) end
  return M.render_overview(m, opts)
end

---Where the commit `sha` of plugin `name` stands in its update: `i` of `n`,
---1 the oldest (what the analysis sketched as `c i/n` in the plugin's detail,
---and what the Markdown report prints as "17/86"). Only when that is known for
---sure -- the commit list is the whole update in topological order; otherwise
---nil rather than a guess.
---@param m GitSuite.ReportUi.Model
---@param name string
---@param sha string
---@return integer|nil i
---@return integer|nil n
function M.position(m, name, sha)
  local entry = model.entry(m, name)
  if not entry then return nil, nil end
  local s = model.summary(m, entry)
  local positions = s.digest.positions
  if not positions then return nil, nil end
  for i, c in ipairs(s.commits) do
    if c.sha == sha then return positions[i], s.digest.total end
  end
  return nil, nil
end

---The line of `key` in `rendered` (`{ name, sha? }`): the commit line when
---`sha` is given, else the first line of that plugin. For the cursor restore
---after a render.
---@param rendered GitSuite.ReportUi.Rendered
---@param key { name?: string, sha?: string }
---@return integer|nil line 1-based
function M.find(rendered, key)
  for i = 1, #rendered.lines do
    local it = rendered.items[i]
    if key.sha then
      if it.kind == "commit" and it.sha == key.sha and it.name == key.name then return i end
    elseif key.name and it.name == key.name and (it.kind == "plugin" or it.kind == "unchanged") then
      return i
    end
  end
end

return M
