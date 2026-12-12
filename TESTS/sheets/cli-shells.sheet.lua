-- The command line from a real shell and a real hook (task
-- gitsuite.nvim/abnahme-dashboard-fetch-on-open-und-cli-mit-echten-repos-che, checklist section 9). gitsuite.cli
-- calls the CLI's function in the child editor; this sheet starts `nvim --headless -u NONE -l scripts/gitsuite.lua`
-- the way a person or a script does:
--   * from Windows PowerShell 5.1 (Windows only): `status --dir` prints one JSON line that ConvertFrom-Json reads,
--     exit 0;
--   * from a real `pre-push` hook (sh, Git for Windows brings it): `breaking --from=@{u}` lists the commits about to be
--     pushed, the `feat!:` one with tier `sure`;
--   * `log --files` and `blame` in a repository with a non-ASCII author name and path give valid JSON that keeps them.
-- A throwaway repository and a local bare remote in a temp folder; no network.
return {
  id = "gitsuite.cli-shells",
  feature = "gitsuite.cli",
  title = "scripts/gitsuite.lua from PowerShell and a pre-push hook, with non-ASCII names and paths",
  task = "gitsuite.nvim/abnahme-dashboard-fetch-on-open-und-cli-mit-echten-repos-che",
  sizes = { { rows = 30, cols = 120 } },
  steps = {
    {
      lua = [==[
      local root = vim.fs.normalize(vim.fn.tempname()) .. "-cli-shells"
      _G.root = root
      _G.repo = root .. "/repos/proj"
      _G.remote = root .. "/remote.git"
      _G.script = vim.fn.getcwd() .. "/scripts/gitsuite.lua"
      vim.fn.mkdir(_G.repo, "p")
      local function git(args, env)
        local r = vim.system(vim.list_extend({ "git", "-C", _G.repo }, args), { text = true, env = env }):wait()
        assert(r.code == 0, table.concat(args, " ") .. ": " .. (r.stderr or ""))
        return vim.trim(r.stdout or "")
      end
      _G.git = git
      local who = { GIT_AUTHOR_NAME = "Jürgen Müßig", GIT_AUTHOR_EMAIL = "j@invalid", GIT_COMMITTER_NAME = "Jürgen Müßig", GIT_COMMITTER_EMAIL = "j@invalid" }
      git({ "init", "-q", "-b", "main" })
      git({ "config", "core.quotepath", "false" })
      vim.fn.mkdir(_G.repo .. "/Übersicht", "p")
      vim.fn.writefile({ "eins", "zwei" }, _G.repo .. "/Übersicht/ärger.txt")
      git({ "add", "-A" })
      git({ "commit", "-q", "-m", "erste Fassung" }, who)
      vim.system({ "git", "init", "-q", "--bare", "-b", "main", _G.remote }):wait()
      git({ "remote", "add", "origin", _G.remote })
      git({ "push", "-q", "-u", "origin", "main" })
      -- the hook: the commits about to be pushed, through the command line, into a file
      _G.hook_out = root .. "/hook-out.json"
      local hook = {
        "#!/bin/sh",
        "nvim --headless -u NONE -l '" .. _G.script .. "' breaking --from=@{u} > '" .. _G.hook_out .. "'",
      }
      vim.fn.writefile(hook, _G.repo .. "/.git/hooks/pre-push")
      vim.fn.setfperm(_G.repo .. "/.git/hooks/pre-push", "rwxr-xr-x")
      vim.fn.writefile({ "eins", "zwei", "drei" }, _G.repo .. "/Übersicht/ärger.txt")
      git({ "commit", "-q", "-am", "feat!: drop the old reader" }, who)
      -- the command line as a process: exit code and stdout
      function _G.nvim_cli(args)
        local r = vim.system(vim.list_extend({ vim.v.progpath, "--headless", "-u", "NONE", "-l", _G.script }, args), { text = true, cwd = _G.repo }):wait()
        return r.code, r.stdout or "", r.stderr or ""
      end
      ]==],
      note = "a repository with a non-ASCII author and path, a bare remote, a pre-push hook that calls the CLI",
    },
    {
      lua = [[_G.push = vim.system({ "git", "-C", _G.repo, "push", "-q", "origin", "main" }, { text = true }):wait()]],
      timeout = 60000,
      note = "git push runs the hook",
    },
    { expect = [[_G.push.code == 0 or error(_G.push.stderr)]], note = "the push went through" },
    {
      expect = [[(function()
        local doc = vim.json.decode(table.concat(vim.fn.readfile(_G.hook_out), "\n"))
        return doc.ok and #doc.result.commits == 1 and doc.result.commits[1].subject == "feat!: drop the old reader"
          and doc.result.commits[1].tier == "sure"
      end)()]],
      note = "the hook saw the one commit about to be pushed, tier sure",
    },
    {
      expect = [[(function()
        local code, out = _G.nvim_cli({ "log", _G.repo, "--count=5", "--files" })
        local doc = vim.json.decode(out)
        local c = doc.result.commits[1]
        return code == 0 and c.author == "Jürgen Müßig" and c.files[1].path == "Übersicht/ärger.txt"
      end)()]],
      note = "log --files keeps the author and the path",
    },
    {
      expect = [[(function()
        local code, out = _G.nvim_cli({ "blame", _G.repo .. "/Übersicht/ärger.txt", "--line=3" })
        local doc = vim.json.decode(out)
        return code == 0 and doc.ok and vim.inspect(doc.result):find("Jürgen Müßig", 1, true) ~= nil
      end)()]],
      note = "blame of the non-ASCII path names the author",
    },
    {
      lua = [==[if vim.fn.has("win32") == 1 then
        -- data through the environment only (no quoting of paths inside the script)
        local ps = table.concat({
          "$o = & $env:GS_NVIM --headless -u NONE -l $env:GS_SCRIPT status --dir=$env:GS_DIR",
          "$code = $LASTEXITCODE",
          "$j = $o | ConvertFrom-Json",
          "Write-Output ('lines=' + @($o).Count + ' schema=' + $j.schema + ' repos=' + @($j.result.repos).Count + ' branch=' + $j.result.repos[0].branch)",
          "exit $code",
        }, "; ")
        _G.ps = vim.system({ "powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps }, {
          text = true,
          env = { GS_NVIM = vim.v.progpath, GS_SCRIPT = _G.script, GS_DIR = _G.root .. "/repos" },
        }):wait()
      end]==],
      timeout = 60000,
      note = "Windows PowerShell: status --dir, read by ConvertFrom-Json",
    },
    {
      expect = [[vim.fn.has("win32") == 0 or (_G.ps.code == 0 and vim.trim(_G.ps.stdout) == "lines=1 schema=gitsuite.cli/1 repos=1 branch=main") or error(_G.ps.stdout .. _G.ps.stderr)]],
      note = "one JSON line, read as an object, exit 0 (not on Windows: nothing to check)",
    },
  },
}
