local M = {}

-- Copy the diagnostics on the cursor line, plus the line itself, to the
-- clipboard in a paste-ready "help me fix this" format. With several
-- diagnostics on the line, their messages are listed one per line
-- (most severe first).
function M.copy_diagnostics()
  local bufnr = vim.api.nvim_get_current_buf()
  local line_nr = vim.api.nvim_win_get_cursor(0)[1]
  local line_content = vim.api.nvim_get_current_line()
  local filename = vim.fn.expand("%:t")

  local diagnostics = vim.diagnostic.get(bufnr, { lnum = line_nr - 1 })
  table.sort(diagnostics, function(a, b)
    if a.severity ~= b.severity then
      return a.severity < b.severity -- ERROR (1) first
    end
    return a.col < b.col
  end)

  local messages = {}
  for _, d in ipairs(diagnostics) do
    table.insert(messages, d.message)
  end
  local diagnostic_message = #messages > 0 and table.concat(messages, "\n") or "No diagnostics found"

  local formatted_message = string.format(
    "In %s\nI'm getting error/warning:\n%s\nFor line:\n%s",
    filename, diagnostic_message, line_content
  )

  vim.fn.setreg("+", formatted_message)
  print("Copied to clipboard: " .. formatted_message)
end

return M
