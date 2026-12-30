-- TESTS/gitsuite/lazygit_float_spec.lua -- the own lazygit float (no terminal.nvim) goes through
-- lib.nvim.terminal.spawn: argv and options, the terminal-mode keymaps from on_open, and the error
-- message when the process does not start. spawn itself is stubbed: no lazygit is needed.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
describe("gitsuite.features.ui.lazygit own float", function()
  local lazygit, libterm, notify_mod
  local real = {}
  local calls, errors

  before_each(function()
    calls, errors = {}, {}
    libterm = require("lib.nvim.terminal")
    notify_mod = require("gitsuite.util.notify")
    real.spawn, real.executable, real.error = libterm.spawn, vim.fn.executable, notify_mod.error
    real.terminal = package.loaded["terminal"]
    package.loaded["terminal"] = nil
    package.preload["terminal"] = function()
      error("terminal.nvim is not installed in this spec")
    end
    vim.fn.executable = function(name)
      if name == "lazygit" then return 1 end
      return real.executable(name)
    end
    notify_mod.error = function(msg)
      errors[#errors + 1] = msg
    end
    package.loaded["gitsuite.features.ui.lazygit"] = nil
    lazygit = require("gitsuite.features.ui.lazygit")
  end)

  after_each(function()
    libterm.spawn, vim.fn.executable, notify_mod.error = real.spawn, real.executable, real.error
    package.preload["terminal"] = nil
    package.loaded["terminal"] = real.terminal
  end)

  it("starts lazygit in a float that closes on exit and maps the terminal keys", function()
    libterm.spawn = function(opts)
      calls[#calls + 1] = opts
      local bufnr = vim.api.nvim_create_buf(false, true)
      calls.bufnr = bufnr
      opts.on_open(bufnr, 0, 1)
      return { bufnr = bufnr, winid = 0, job = 1 }
    end
    lazygit.open()
    assert(vim.wait(10000, require("gitsuite.util.gitq").idle), "git did not answer")

    assert.equals(1, #calls)
    local opts = calls[1]
    assert.equals("lazygit", vim.fn.fnamemodify(opts.argv[1], ":t:r"))
    assert.equals("float", opts.layout)
    assert.equals("always", opts.close_on_exit)
    assert.equals(" lazygit ", opts.title)
    assert.is_truthy(opts.cwd and opts.cwd ~= "")
    assert.is_true(
      #vim.api.nvim_buf_get_keymap(calls.bufnr, "t") > 0,
      "on_open put the terminal-mode keymaps on the buffer"
    )
    -- The nvr bridge (badd/replace) resolves lazygit's paths below this root instead of asking git.
    assert.equals(
      opts.cwd,
      vim.b[calls.bufnr].gitsuite_lazygit_root,
      "on_open marked the buffer with the root"
    )
    assert.equals(opts.cwd, lazygit.root(), "the root of the lazygit opened last is known")
    assert.same({}, errors)
    vim.api.nvim_buf_delete(calls.bufnr, { force = true })
  end)

  it(
    "gives <Esc> to lazygit, past a global terminal-mode map, unless map_esc asks for it",
    function()
      local config = require("gitsuite.config")
      local esc = {}
      libterm.spawn = function(opts)
        local bufnr = vim.api.nvim_create_buf(false, true)
        opts.on_open(bufnr, 0, 1)
        esc[#esc + 1] = vim.api.nvim_buf_call(bufnr, function()
          return vim.fn.maparg("<Esc>", "t", false, true)
        end)
        vim.api.nvim_buf_delete(bufnr, { force = true })
        return { bufnr = bufnr, winid = 0, job = 1 }
      end
      vim.keymap.set("t", "<Esc>", [[<C-\><C-n>]])
      local ok, err = pcall(function()
        for _, opts in ipairs({ {}, { lazygit = { map_esc = true } } }) do
          config.setup(opts)
          lazygit.open()
          assert(vim.wait(10000, require("gitsuite.util.gitq").idle), "git did not answer")
        end
      end)
      vim.keymap.del("t", "<Esc>")
      config.setup({})
      assert(ok, err)

      assert.equals(2, #esc)
      for _, map in ipairs(esc) do
        assert.equals(1, map.buffer)
        assert.equals(1, map.noremap)
      end
      assert.equals("<Esc>", esc[1].rhs)
      assert.equals([[<C-\><C-N>]], (esc[2].rhs:upper()))
    end
  )

  it("starts lazygit without the variables of the git command that started Neovim", function()
    -- What the editor of `git commit -a` inherits (lib.nvim.git.session_env lists them).
    local session = {
      GIT_PREFIX = "sub/",
      GIT_INDEX_FILE = vim.fn.tempname() .. "index.lock",
      GIT_AUTHOR_NAME = "Frozen Author",
    }
    local before = {}
    for name, value in pairs(session) do
      before[name] = vim.env[name]
      vim.env[name] = value
    end
    local infos = {}
    local real_info = notify_mod.info
    notify_mod.info = function(msg)
      infos[#infos + 1] = msg
    end
    -- A real child started where spawn starts lazygit: it reports what it inherited.
    local probe = vim.fn.tempname() .. "_probe.lua"
    vim.fn.writefile({
      'for _, n in ipairs({ "GIT_PREFIX", "GIT_INDEX_FILE", "GIT_AUTHOR_NAME", "PATH" }) do',
      '  io.write(n, "=", os.getenv(n) and "set" or "unset", ";")',
      "end",
    }, probe)
    local seen
    libterm.spawn = function(opts)
      calls[#calls + 1] = opts
      seen = vim.fn.system({
        vim.v.progpath,
        "-n",
        "-i",
        "NONE",
        "--headless",
        "-u",
        "NONE",
        "-l",
        probe,
      })
      return { bufnr = 0, winid = 0, job = 1 }
    end
    local ok, err = pcall(function()
      lazygit.open()
      assert(vim.wait(10000, require("gitsuite.util.gitq").idle), "git did not answer")
    end)
    local after = {}
    for name in pairs(session) do
      after[name] = vim.env[name]
      vim.env[name] = before[name]
    end
    notify_mod.info = real_info
    assert(ok, err)

    assert.equals(1, #calls)
    assert.equals(
      "GIT_PREFIX=unset;GIT_INDEX_FILE=unset;GIT_AUTHOR_NAME=unset;PATH=set;",
      vim.trim(seen or "")
    )
    assert.same(session, after, "Neovim's own environment is back")
    assert.same({
      "Neovim was started by git: lazygit runs without GIT_AUTHOR_NAME, GIT_INDEX_FILE, GIT_PREFIX",
    }, infos)
    assert.same({}, errors)
  end)

  it("names an outdated lib.nvim instead of calling a missing spawn", function()
    libterm.spawn = nil
    local ok = pcall(lazygit.open)
    assert(vim.wait(10000, require("gitsuite.util.gitq").idle), "git did not answer")
    assert.is_true(ok, "no 'attempt to call a nil value'")
    assert.equals(1, #errors)
    assert.is_truthy(errors[1]:find("lib.nvim is too old", 1, true), errors[1])
  end)

  it("names the failure when the process does not start", function()
    libterm.spawn = function(opts)
      calls[#calls + 1] = opts
      return nil, "failed to start lazygit"
    end
    lazygit.open()
    assert(vim.wait(10000, require("gitsuite.util.gitq").idle), "git did not answer")
    assert.equals(1, #calls)
    assert.same({ "ui lazygit: failed to start lazygit" }, errors)
  end)
end)
