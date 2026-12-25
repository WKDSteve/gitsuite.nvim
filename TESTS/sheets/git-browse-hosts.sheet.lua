-- Live check: the URLs `:Git browse` builds for GitLab and Codeberg on a real throwaway repository: line anchors, a
-- branch with a slash, a detached HEAD, and which remote counts when there is no `origin`. open.nvim's browser dispatch
-- is a recorder: the URL is what counts, nothing is opened and no host is asked.
return {
  id = "gitsuite.browse-hosts",
  feature = "gitsuite.browse",
  title = ":Git browse on GitLab and Codeberg: line anchors, a branch with a slash, a detached HEAD, a remote that is not origin",
  minit = "TESTS/sheets/minit-extra.lua",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    { lua = [[vim.fn.executable("git") == 1]], reason = "git is not installed" },
    { lua = [[pcall(require, "open.registry")]], reason = "open.nvim is not on the runtimepath" },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()
      require("open.registry").dispatch = function(_, ctx)
        _G.opened[#_G.opened + 1] = ctx.text
        return true
      end
      _G.git(_G.repo, "remote", "set-url", "origin", "git@gitlab.com:group/sub/proj.git")]],
      note = "a repository whose origin is on GitLab, in a subgroup",
    },
    { keys = "Vj<Esc>", note = "select two lines" },
    { keys = ":Git browse selection<CR>", note = "browse them" },
    {
      wait = [[_G.opened[1] == "https://gitlab.com/group/sub/proj/-/blob/main/notes.txt#L1-L2"]],
      note = "the GitLab URL with both lines",
    },
    {
      lua = [[_G.forget(); _G.git(_G.repo, "switch", "-q", "-c", "feature/one#two")]],
      note = "a branch with a slash and a # in its name",
    },
    { keys = ":Git browse file<CR>", note = "browse the file" },
    {
      wait = [[_G.opened[1] == "https://gitlab.com/group/sub/proj/-/blob/feature/one%23two/notes.txt"]],
      note = "the slash stays, the # is encoded",
    },
    {
      lua = [[_G.forget(); _G.git(_G.repo, "remote", "set-url", "origin", "https://codeberg.org/me/proj.git")]],
      note = "the origin is on Codeberg now",
    },
    { keys = "GV<Esc>", note = "select one line" },
    { keys = ":Git browse selection<CR>", note = "browse it" },
    {
      wait = [[_G.opened[1] == "https://codeberg.org/me/proj/src/branch/feature/one%23two/notes.txt#L3"]],
      note = "the Codeberg URL of the branch with the line",
    },
    {
      lua = [[_G.forget(); _G.git(_G.repo, "checkout", "-q", "--detach")]],
      note = "a detached HEAD",
    },
    { keys = ":Git browse file<CR>", note = "browse the file" },
    {
      wait = [[_G.opened[1] == "https://codeberg.org/me/proj/src/commit/"
        .. vim.trim(_G.git(_G.repo, "rev-parse", "--short", "HEAD")) .. "/notes.txt"]],
      note = "the URL names the commit",
    },
    {
      lua = [[_G.forget(); _G.git(_G.repo, "switch", "-q", "main"); _G.git(_G.repo, "remote", "rename", "origin", "upstream")]],
      note = "a repository without an origin",
    },
    { keys = ":Git browse file<CR>", note = "browse the file" },
    {
      wait = [[_G.opened[1] == "https://codeberg.org/me/proj/src/branch/main/notes.txt"]],
      note = "its only remote is used",
    },
    {
      lua = [[_G.forget(); _G.git(_G.repo, "remote", "add", "fork", "https://github.com/you/proj.git")]],
      note = "a second remote, the branch tracks neither",
    },
    { keys = ":Git browse file<CR>", note = "browse the file" },
    { wait = [[_G.noted("fork, upstream")]], note = "both are named" },
    { expect = "#_G.opened == 0", note = "and nothing is opened" },
    {
      lua = [[_G.forget(); _G.git(_G.repo, "config", "branch.main.remote", "fork")
      _G.git(_G.repo, "config", "branch.main.merge", "refs/heads/main")]],
      note = "the branch tracks the fork",
    },
    { keys = ":Git browse file<CR>", note = "browse the file" },
    {
      wait = [[_G.opened[1] == "https://github.com/you/proj/blob/main/notes.txt"]],
      note = "the remote of the upstream is used",
    },
  },
}
