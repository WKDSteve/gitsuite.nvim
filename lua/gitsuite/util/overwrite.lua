---@module 'gitsuite.util.overwrite'
--- Asks before a file the user named is replaced (`--to=<file>`, the path typed after `E`).
---
--- For targets the user chose only: the plugin's own files (its state, the default report files in the cache
--- directory) are replaced without a question.

local dialog = require("lib.nvim.ui.dialog")
local notify = require("gitsuite.util.notify")

local M = {}

---@class GitSuite.OverwriteOpts
---@field what string         Who asks, the start of every message ("dashboard", "plugins report").
---@field force? boolean      Replace without asking.
---@field how? string         How to force it, for the refusal without a UI ("use :Git! dashboard ...").
---@field unprompted? boolean The question comes later than the user's key press (after a scan): it waits behind an open dialog.

---Run `write(path)`: at once when there is no file at `path` yet or with `force`, else after the user agreed.
---The path is made absolute before the question, so a `:cd` meanwhile does not move the target; `write` must
---hold its content already. Without a UI an existing file is never replaced.
---@param path string
---@param opts GitSuite.OverwriteOpts
---@param write fun(path: string)
---@return "written"|"asked"|"refused" outcome  "written": `write` ran (it reports its own errors).
function M.guard(path, opts, write)
  local stat = not opts.force and vim.uv.fs_stat(path) or nil
  if not stat or stat.type ~= "file" then
    write(path)
    return "written"
  end
  local target = vim.fn.fnamemodify(path, ":p")
  if #vim.api.nvim_list_uis() == 0 then
    notify.error(
      ("%s: %s already exists, nothing was written%s"):format(
        opts.what,
        target,
        opts.how and (" (" .. opts.how .. " to overwrite it)") or ""
      )
    )
    return "refused"
  end
  local ask = opts.unprompted and dialog.ask or dialog.confirm
  ask({
    question = ("%s already exists.\nOverwrite it?"):format(target),
    choices = { "Cancel", "Overwrite" },
    default = 1,
    kind = "warn",
    on_answer = function(choice)
      if choice == "Overwrite" then
        write(target)
      else
        notify.info(("%s: %s was left as it is"):format(opts.what, target))
      end
    end,
  })
  return "asked"
end

return M
