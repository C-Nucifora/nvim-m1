--- nvim-m1: m1-lsp language-server wiring.
---
--- Prefers Neovim's native `vim.lsp.config`/`vim.lsp.enable` (0.11+) and falls
--- back to nvim-lspconfig on 0.10. Both paths configure the same command,
--- filetypes, root markers and capabilities.
local M = {}

--- Canonical LSP client name this plugin registers m1-lsp under. Exposed so
--- companion plugins (telescope-m1.nvim) can find the client without hardcoding
--- the name — keeping the Neovim integration in sync from one place.
M.client_name = "m1lsp"

--- Disable semantic-token range requests when the server also supports
--- full/delta. Neovim can process a refresh's range response first, replace its
--- full-token base with that viewport-sized slice, then apply the full/delta
--- response to the wrong base and permanently stop highlighting at the initial
--- overscan boundary. Full/delta remains enabled and supplies the whole file.
---@param client vim.lsp.Client
function M.on_init(client)
  local capabilities = client.server_capabilities
  local provider = capabilities and capabilities.semanticTokensProvider
  if
    type(provider) == "table"
    and provider.range
    and type(provider.full) == "table"
    and provider.full.delta
  then
    provider.range = false
  end
end

--- Resolve the m1-lsp executable: explicit override, then $PATH, then the
--- bundled binary (installed by `:M1Install` / the lazy `build` hook).
---@param cfg NvimM1Config
---@return string? bin  Absolute/relative command, or nil if nothing is executable.
function M.resolve_cmd(cfg)
  return require("nvim-m1.install").resolve("m1-lsp", cfg.server_path)
end

--- Default client capabilities, enriched with blink.cmp's if it is installed.
---@param cfg NvimM1Config
---@return table
local function capabilities(cfg)
  if cfg.capabilities then
    return cfg.capabilities
  end
  local ok, blink = pcall(require, "blink.cmp")
  if ok and type(blink.get_lsp_capabilities) == "function" then
    return blink.get_lsp_capabilities()
  end
  return vim.lsp.protocol.make_client_capabilities()
end

--- Whether the running Neovim exposes the native lsp config API (0.11+).
--- Note: `vim.lsp.config` is a *callable table* (not a function), so test for
--- presence rather than type; `vim.lsp.enable` is a plain function.
---@return boolean
local function has_native_api()
  return vim.lsp.config ~= nil and type(vim.lsp.enable) == "function"
end

--- Register and enable m1-lsp.
---@param cfg NvimM1Config
---@return boolean ok, string? reason
function M.setup(cfg)
  if not cfg.lsp then
    return false, "disabled"
  end

  local bin = M.resolve_cmd(cfg)
  if not bin then
    -- Don't error: the rest of the plugin (highlighting, lint, format via
    -- m1-fmt) still works. :checkhealth surfaces the missing binary.
    return false, "m1-lsp not found on $PATH (set opts.server_path)"
  end

  -- Forward user settings (lint/format/diagnostics) to the server at `initialize`
  -- too, not just via didChangeConfiguration — so they apply before the first
  -- diagnostics publish. A workspace `m1-tools.toml`, which the server discovers
  -- itself, overrides these (matching the m1-vscode precedence).
  local init_options = cfg.settings and { settings = cfg.settings } or nil
  local defaults = require("nvim-m1.config").defaults
  local default_roots = vim.deep_equal(cfg.root_markers, defaults.root_markers)
  local function project_root(filename)
    if default_roots and filename ~= "" then
      local file = require("nvim-m1.project").find_project(vim.fs.dirname(filename))
      return file and vim.fs.dirname(file)
    end
  end

  if has_native_api() then
    vim.lsp.config(M.client_name, {
      cmd = { bin },
      filetypes = cfg.lsp_filetypes,
      root_markers = cfg.root_markers,
      root_dir = default_roots and function(bufnr, on_dir)
        local root = project_root(vim.api.nvim_buf_get_name(bufnr))
        on_dir(root or vim.fs.root(bufnr, cfg.root_markers))
      end or nil,
      capabilities = capabilities(cfg),
      on_init = M.on_init,
      on_attach = cfg.on_attach,
      settings = cfg.settings,
      init_options = init_options,
    })
    vim.lsp.enable(M.client_name)
    return true
  end

  -- Fallback: nvim-lspconfig (Neovim 0.10).
  local ok_lsp, lspconfig = pcall(require, "lspconfig")
  local ok_cfg, configs = pcall(require, "lspconfig.configs")
  if not ok_lsp or not ok_cfg then
    return false, "neither vim.lsp.config (0.11+) nor nvim-lspconfig is available"
  end

  if not configs.m1lsp then
    local fallback = lspconfig.util.root_pattern(unpack(cfg.root_markers))
    configs.m1lsp = {
      default_config = {
        cmd = { bin },
        filetypes = cfg.lsp_filetypes,
        root_dir = function(filename)
          return project_root(filename) or fallback(filename)
        end,
        single_file_support = true,
      },
    }
  end
  lspconfig.m1lsp.setup({
    capabilities = capabilities(cfg),
    on_init = M.on_init,
    on_attach = cfg.on_attach,
    settings = cfg.settings,
    init_options = init_options,
  })
  return true
end

--- Restart the running m1-lsp server: stop every client this plugin started,
--- then re-enable so it re-attaches to the open M1 buffers. This is the cycle a
--- *stale* server needs after `:M1Update` swaps the bundled binary — re-running
--- setup() alone (as the install self-heal does) re-enables without stopping,
--- leaving the already-running old process in place. Drives the native (0.11+)
--- `vim.lsp.enable` path and the nvim-lspconfig fallback alike, so it works on
--- every supported Neovim (unlike `:LspRestart`, which only exists when
--- nvim-lspconfig is installed).
---@param cfg NvimM1Config
---@return boolean ok, string? reason
function M.restart(cfg)
  local ids = {}
  for _, c in ipairs(vim.lsp.get_clients({ name = M.client_name })) do
    ids[#ids + 1] = c.id
  end

  -- Force-stop the live clients so a hung/old binary can't block the restart.
  if #ids > 0 then
    vim.lsp.stop_client(ids, true)
    -- Re-enable only once the old clients have fully exited: neither
    -- vim.lsp.enable nor lspconfig will spawn a second server while the old one
    -- is still around. A single (non-nested) vim.wait pumps the loop here.
    local stopped = vim.wait(5000, function()
      return #vim.lsp.get_clients({ name = M.client_name }) == 0
    end, 50)
    if not stopped then
      return false, "m1-lsp did not stop within 5s"
    end
  end

  if has_native_api() then
    -- Toggle off→on so the autocmd that attaches the config to matching buffers
    -- re-fires against the already-open M1 buffers.
    vim.lsp.enable(M.client_name, false)
    vim.lsp.enable(M.client_name)
    return true
  end

  -- lspconfig fallback: m1lsp is already configured; re-run its (idempotent)
  -- setup and replay FileType so lspconfig re-attaches to the open M1 buffers.
  M.setup(cfg)
  vim.cmd("silent! doautoall FileType")
  return true
end

return M
