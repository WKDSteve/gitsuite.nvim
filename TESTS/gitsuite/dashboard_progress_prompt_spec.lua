-- TESTS/gitsuite/dashboard_progress_prompt_spec.lua -- the scan of `:Git dashboard` raises no hit-enter prompt.
--
-- In a Neovim with its stock `vim.notify` and without fidget, "auto" reports the scan in the echo line. A message that
-- needs a second line stops the editor at a "Press ENTER": one per repository did, and so did the announcement of the
-- scan with a long directory in it. The last case shows that the watch used here sees such a prompt.

local rpc = require("testing.rpc")

local REPOS = 8

---@param root string
local function make_repos(root)
  for i = 1, REPOS do
    local dir = ("%s/repo%d"):format(root, i)
    vim.fn.mkdir(dir, "p")
    local res = vim.system({ "git", "init", "-q", dir }, { text = true }):wait(20000)
    assert.equals(0, res.code, res.stderr)
  end
end

---Opens the dashboard on `root` in a child with the stock notifier and watches it until the scan is over.
---@param root string
---@param style string
---@return string|nil prompt the screen of the hit-enter prompt, nil without one
---@return string messages
local function scan(root, style)
  local child = assert(rpc.spawn({
    minit = "TESTS/minimal_init.lua",
    size = { rows = 24, cols = 100 },
    watch_prompts = true,
  }))
  child.screen() -- attaches the screen: without one there is no prompt
  child.lua(
    [[
      local root, style = unpack(...)
      -- the child records `vim.notify`; this is the one Neovim ships, by its chunk name and by what it does
      vim.notify = load("return function(msg) vim.api.nvim_echo({ { msg } }, true, {}) end", "@vim/_core/editor.lua")()
      -- lib.nvim shows no progress for what is over within 150 ms, and eight empty repositories can be
      local progress = require("lib.nvim.progress")
      local create = progress.create
      progress.create = function(opts)
        return create(vim.tbl_extend("force", opts, { delay_ms = 0 }))
      end
      require("gitsuite").setup({ progress_style = style, dashboard = { fetch_on_open = false } })
      vim.schedule(function() vim.cmd("Git dashboard " .. vim.fn.fnameescape(root)) end)
    ]],
    { root, style }
  )
  local prompt, messages = nil, ""
  vim.wait(20000, function()
    local mode = child.request("nvim_get_mode")
    if mode.mode == "r" then -- Neovim 0.13 calls it not blocking
      prompt = table.concat(child.screen().lines, "\n")
      return true
    end
    -- a prompt that comes up between the two calls is refused here and seen in the next round
    local ok, text = pcall(child.lua_get, "vim.fn.execute('messages')")
    messages = ok and text or messages
    return messages:find(("read %d of %d"):format(REPOS, REPOS), 1, true) ~= nil
  end, 20)
  child.kill()
  return prompt, messages
end

describe(":Git dashboard with the stock vim.notify", function()
  local root

  before_each(function()
    root = vim.fs.normalize(vim.fn.tempname()) .. "/" .. ("long-"):rep(20)
    make_repos(root)
  end)

  after_each(function()
    vim.fn.delete(root, "rf")
  end)

  it("scans many repositories without a hit-enter prompt", function()
    local prompt, messages = scan(root, "auto")
    assert.is_nil(prompt)
    assert.is_truthy(messages:find(("read %d of %d"):format(REPOS, REPOS), 1, true), messages)
  end)

  it("would stop at one with the style that announces the directory", function()
    local prompt = scan(root, "notify")
    assert.is_truthy(prompt and prompt:find("%[gitsuite%] .*Press ENTER"), prompt)
  end)
end)
