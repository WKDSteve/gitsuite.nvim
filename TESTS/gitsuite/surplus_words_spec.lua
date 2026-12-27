-- TESTS/gitsuite/surplus_words_spec.lua -- a word too many after a `:Git` command is refused and nothing runs.
--
-- `:Git hunk reset foo` must not reset the hunk, `:Git hooks uninstall <path>` must not uninstall the hooks of the
-- current repository. Every registered route gets a recorder as its handler, so no feature, git or file is touched.

describe("gitsuite.bindings.usrcmds surplus words", function()
  local composer = require("lib.nvim.bindings.usercmd.composer")

  ---Register `:Git` with recording handlers, run `body`, and remove it again.
  ---@param body fun(routes: table[], run: fun(cmd: string): table[])
  local function with_recorded_routes(body)
    require("gitsuite.config").setup({ commands = { git = "Git" } })
    require("gitsuite.bindings.usrcmds").register(require("gitsuite.config").get())
    local routes = composer.registry().Git:spec().routes
    local calls = {}
    for _, route in ipairs(routes) do
      local name = table.concat(route.path, " ")
      route.run = function(ctx)
        calls[#calls + 1] = { name = name, dir = ctx.args.dir }
      end
    end
    local notify = vim.notify
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.notify = function() end
    local ok, err = pcall(body, routes, function(cmd)
      calls = {}
      -- A refusal may surface as an error of the command; the recorded calls are the verdict.
      pcall(vim.cmd, cmd)
      return calls
    end)
    vim.notify = notify
    pcall(vim.api.nvim_del_user_command, "Git")
    assert(ok, err)
  end

  it("runs nothing for any route that gets more words than it takes", function()
    with_recorded_routes(function(routes, run)
      local ran = {}
      for _, route in ipairs(routes) do
        local words = {}
        for i = 1, #(route.args or {}) + 1 do
          words[i] = "surplus" .. i
        end
        local cmd = "Git " .. table.concat(route.path, " ") .. " " .. table.concat(words, " ")
        if #run(cmd) > 0 then ran[#ran + 1] = cmd end
      end
      assert(#ran == 0, "ran in spite of surplus words:\n  " .. table.concat(ran, "\n  "))
    end)
  end)

  it("still runs the commands without the surplus words", function()
    with_recorded_routes(function(_, run)
      for _, name in ipairs({
        "hunk reset",
        "hunk reset-buffer",
        "dashboard update",
        "hooks uninstall",
      }) do
        local calls = run("Git " .. name)
        assert(#calls == 1 and calls[1].name == name, "did not run: " .. name)
      end
    end)
  end)

  it("takes a directory with blanks whole", function()
    local dir = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(dir .. "/my  repos", "p")
    local cwd = vim.fn.getcwd()
    vim.cmd("cd " .. vim.fn.fnameescape(dir))
    local ok, err = pcall(with_recorded_routes, function(_, run)
      for _, name in ipairs({ "dashboard", "dashboard update", "ui lazygit", "ui panel", "ui log" }) do
        local calls = run("Git " .. name .. " my  repos")
        assert(
          #calls == 1 and calls[1].dir and calls[1].dir:find("my  repos", 1, true),
          "not whole: " .. name
        )
      end
    end)
    vim.cmd("cd " .. vim.fn.fnameescape(cwd))
    vim.fn.delete(dir, "rf")
    assert(ok, err)
  end)
end)
