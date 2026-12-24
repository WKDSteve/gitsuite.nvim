---@module 'gitsuite.util.copy'
--- Copy a text into the unnamed register and onto the clipboard, and learn whether the clipboard took it.
---
--- `lib.nvim.cross.copy_to_clipboard` does the clipboard part, in the form that never waits for a clipboard program:
--- the answer comes on a later tick, so a "copied" is only said in `on_done`. The unnamed register has the text at once,
--- with or without a clipboard.

local M = {}

---Why a copy failed, as the end of a message, from what lib.nvim answers: the programs that failed, or that there is
---none. Short on purpose: a message wider than the command line asks for a key press. An older lib.nvim gives no reason.
---@param err string|nil
---@return string
function M.reason(err)
  if err then
    local failed = err:match("failed: .+$")
    if failed then return failed end
    if not err:find("no clipboard program found", 1, true) then return err end
  end
  if vim.fn.has("clipboard") == 0 then return "no clipboard program" end
  return "it did not take the text"
end

---@param text string
---@param on_done fun(ok: boolean, failure: string|nil) `failure` says why, and that `p` has the text.
---@return nil
function M.copy(text, on_done)
  vim.fn.setreg('"', text)
  require("lib.nvim.cross.copy_to_clipboard")(text, function(ok, err)
    if ok then return on_done(true) end
    on_done(false, ("not on the clipboard (%s), p puts it"):format(M.reason(err)))
  end)
end

return M
