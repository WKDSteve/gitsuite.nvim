-- Feature gitsuite.plugins-fetch (TESTS/sheets/features.lua): --mode=pending says what the last fetch brought, with --fetch
-- what is there now; the clones stay where they are. Local remotes, no network.
return {
  id = "gitsuite.plugins-fetch",
  feature = "gitsuite.plugins-fetch",
  title = "gitsuite.nvim: the pending report fetches the clones only when asked",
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
require("gitsuite").setup({ plugins = { sources = { "clones" }, roots = { _G.root .. "/clones" } } })
_G.commit("alpha.nvim", "feat: brand new thing")
_G.head = _G.git(_G.root .. "/clones/alpha.nvim", "rev-parse", "HEAD")]],
      timeout = 60000,
      note = "two clones of local remotes, one remote gets a new commit",
    },
    {
      keys = [[:Git plugins report --mode=pending --out=buffer<CR>]],
      note = "what the next update brings, without a fetch",
    },
    {
      wait = [[_G.text():find("lugin", 1, true) ~= nil or #_G.notes > 0]],
      timeout = 30000,
      note = "the report or its message",
    },
    {
      expect = [[_G.text():find("brand new thing", 1, true) == nil]],
      note = "the clone does not know of it yet",
    },
    {
      keys = [[:silent! only | enew | Git plugins report --mode=pending --fetch --yes --out=buffer<CR>]],
      note = "the same with a fetch",
    },
    {
      wait = [[_G.text():find("brand new thing", 1, true) ~= nil]],
      timeout = 30000,
      note = "now the commit is in the report",
    },
    {
      expect = [[_G.text():find("alpha.nvim", 1, true) ~= nil and _G.git(_G.root .. "/clones/alpha.nvim", "rev-parse", "HEAD") == _G.head]],
      timeout = 20000,
      note = "of the right plugin, and its clone stands where it stood",
    },
  },
}
