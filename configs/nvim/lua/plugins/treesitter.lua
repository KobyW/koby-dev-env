-- nvim-treesitter `main` branch (the rewrite). `master` is frozen and its
-- queries break on nvim 0.12 (e.g. markdown highlighting errors with
-- "attempt to call method 'range'"), so we track main.
--
-- Requirements for installing parsers (highlighting itself is done by nvim):
--   * nvim >= 0.12
--   * `tree-sitter` CLI >= 0.26.1 on PATH (GitHub release binary, cargo or
--     brew -- upstream advises against the npm package)
--   * a C compiler, tar and curl
-- Without the CLI nothing is installed; nvim's bundled parsers (lua, vim,
-- vimdoc, markdown, c, query) still highlight.
local ensure_installed = {
  "lua", "vim", "vimdoc", "bash", "json", "yaml", "markdown", "markdown_inline",
  "javascript", "typescript", "tsx", "html", "css", "python",
}

-- Start treesitter highlighting (and indent, if the language has an indents
-- query) for a buffer. Returns false if no parser is available.
local function attach(buf, lang)
  if not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  if not pcall(vim.treesitter.start, buf, lang) then
    return false
  end
  if vim.treesitter.query.get(lang, "indents") then
    vim.bo[buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
  end
  return true
end

-- Retry every loaded buffer that is still waiting for its parser.
local function attach_pending()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and not vim.treesitter.highlighter.active[buf] then
      local lang = vim.treesitter.language.get_lang(vim.bo[buf].filetype)
      if lang then
        attach(buf, lang)
      end
    end
  end
end

return {
  {
    "nvim-treesitter/nvim-treesitter",
    branch = "main",
    lazy = false, -- main does not support lazy-loading
    build = ":TSUpdate",
    config = function()
      local ts = require("nvim-treesitter")
      local has_cli = vim.fn.executable("tree-sitter") == 1
      local available -- lazily computed list of installable languages
      local warned = false

      -- Parsers install to <data>/site. lazy.nvim drops that dir from the
      -- runtimepath when it doesn't exist yet (fresh machine), which would
      -- leave freshly installed parsers invisible until restart.
      local site = vim.fs.joinpath(vim.fn.stdpath("data"), "site")
      vim.fn.mkdir(site, "p")
      if not vim.list_contains(vim.opt.rtp:get(), site) then
        vim.opt.rtp:prepend(site)
      end

      if has_cli then
        -- no-op when everything is already installed
        ts.install(ensure_installed):await(function()
          vim.schedule(attach_pending)
        end)
      end

      vim.api.nvim_create_autocmd("FileType", {
        group = vim.api.nvim_create_augroup("koby_treesitter", { clear = true }),
        callback = function(ev)
          local lang = vim.treesitter.language.get_lang(ev.match)
          if not lang or attach(ev.buf, lang) then
            return
          end
          available = available or ts.get_available()
          if not vim.list_contains(available, lang) then
            return
          end
          if not has_cli then
            if not warned then
              warned = true
              vim.notify(
                "nvim-treesitter: `tree-sitter` CLI not found; can't install parsers (" .. lang .. ")",
                vim.log.levels.WARN
              )
            end
            return
          end
          if vim.list_contains(ensure_installed, lang) then
            return -- the startup install attaches it when done
          end
          -- auto_install: fetch parsers for languages outside ensure_installed
          ts.install(lang):await(function(err)
            if not err then
              vim.schedule(function()
                attach(ev.buf, lang)
              end)
            end
          end)
        end,
      })
    end,
  },
  {
    -- uses nvim's own treesitter API; works with nvim-treesitter main
    "windwp/nvim-ts-autotag",
    event = { "BufReadPost", "BufNewFile" },
    opts = {},
  },
}
