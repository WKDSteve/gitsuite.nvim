-- Feature gitsuite.plugins-summary (TESTS/sheets/features.lua): the key of the report hands one plugin's update to the hook of
-- the user, without a path of the machine, and its answer stands in the report as text. The hook is a stand-in.
return {
  id = "gitsuite.plugins-summary",
  feature = "gitsuite.plugins-summary",
  title = "gitsuite.nvim: the summary of one plugin comes from the hook, on a key",
  engine = "rpc",
  sizes = { { rows = 40, cols = 120 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
_G.root = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(_G.root .. "/clones", "p")
_G.commit = function(name, subject)
  _G.write(_G.root .. "/" .. name .. "-work/file.txt", { subject })
  _G.git(_G.root .. "/" .. name .. "-work", "add", ".")
  _G.git(_G.root .. "/" .. name .. "-work", "commit", "-q", "-m", subject)
  _G.git(_G.root .. "/" .. name .. "-work", "push", "-q", "origin", "main")
end
for _, name in ipairs({ "alpha.nvim", "beta.nvim" }) do
  local remote, work = _G.root .. "/" .. name .. ".git", _G.root .. "/" .. name .. "-work"
  _G.git(_G.root, "init", "-q", "--bare", "-b", "main", remote)
  _G.git(_G.root, "init", "-q", "-b", "main", work)
  _G.git(work, "remote", "add", "origin", remote)
  _G.commit(name, "feat: first")
  _G.git(_G.root, "clone", "-q", remote, _G.root .. "/clones/" .. name)
end
_G.text = function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n") end
_G.asked = {}
require("gitsuite").setup({ plugins = { sources = { "clones" }, roots = { _G.root .. "/clones" },
  summarize = function(input, done)
    _G.asked[#_G.asked + 1] = input
    _G.done = done
  end } })
_G.commit("alpha.nvim", "feat: brand new thing")
_G.git(_G.root .. "/clones/alpha.nvim", "fetch", "-q")]],
      timeout = 60000,
      note = "two clones, one with an update, a hook that waits",
    },
    { keys = [[:Git plugins report --mode=pending --out=buffer<CR>]] },
    {
      wait = [[_G.text():find("brand new thing", 1, true) ~= nil]],
      timeout = 30000,
      note = "the report",
    },
    { expect = [[#_G.asked == 0]], note = "nothing is asked by itself" },
    { keys = [[gg/^## .*alpha<CR>gS]], note = "the key in the section of the plugin" },
    { wait = [[#_G.asked == 1]], timeout = 5000, note = "the hook is asked" },
    {
      expect = [[_G.asked[1].untrusted == true and vim.inspect(_G.asked[1]):find("alpha.nvim", 1, true) ~= nil]],
      note = "for this plugin, the data marked as not trusted",
    },
    {
      expect = [[vim.inspect(_G.asked[1]):find(_G.root, 1, true) == nil]],
      note = "no path of the machine in it",
    },
    {
      lua = [[_G.done("It adds [one](https://example.test) `thing`.", nil, { provider = "sheet" })]],
      note = "the answer",
    },
    {
      wait = [[_G.text():find("AI text** (sheet, ", 1, true) ~= nil]],
      timeout = 5000,
      note = "it stands in the report, with its source",
    },
    {
      expect = [[_G.text():find("[one](https", 1, true) == nil and _G.text():find("`thing`", 1, true) == nil and _G.text():find("It adds", 1, true) ~= nil]],
      note = "as text: neither a link nor code",
    },
  },
}
