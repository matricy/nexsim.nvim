local M = {}

local SERVER_NAME = "nex_lsp"
local AUGROUP_NAME = "NexsimLsp"
local RELEASES_LATEST_DOWNLOAD_BASE =
  "https://github.com/matricy/nexsim-releases/releases/latest/download"

local uv = vim.uv or vim.loop

---@class NexsimConfig
---@field cmd string|string[] Command used to launch `nex-lsp` (default: `{ "nex-lsp" }`).
---@field filetypes string[] Filetypes that trigger `nex-lsp` (default: `{ "vhdl" }`).
---@field root_markers string[] Files/directories marking a workspace root (default: `{ "nex.toml", ".git" }`).
---@field autostart boolean Automatically attach `nex-lsp` to VHDL buffers (default: `true`).
---@field auto_download boolean Automatically download `nex-lsp` from GitHub Releases if not on PATH (default: `true`).
---@field single_file_support boolean Attach to standalone VHDL files outside a workspace root (default: `true`).
---@field capabilities table|nil Extra LSP client capabilities merged on top of Neovim defaults.
---@field on_attach fun(client: vim.lsp.Client, bufnr: integer)|nil Optional callback when `nex-lsp` attaches.

---@type NexsimConfig
M.defaults = {
  cmd = { "nex-lsp" },
  filetypes = { "vhdl" },
  root_markers = { "nex.toml", ".git" },
  autostart = true,
  auto_download = true,
  single_file_support = true,
  capabilities = nil,
  on_attach = nil,
}

---@type NexsimConfig
local active_config = vim.deepcopy(M.defaults)
local setup_done = false
local downloading = false
local pending_callbacks = {}

---@param cmd string|string[]
---@return string[]
local function normalize_cmd(cmd)
  if type(cmd) == "string" then
    return { cmd }
  end
  if type(cmd) == "table" and #cmd > 0 then
    return vim.deepcopy(cmd)
  end
  error("nexsim.setup: `cmd` must be a non-empty string or list of strings")
end

---@return boolean
local function has_native_lsp_config()
  return vim.fn.has("nvim-0.11") == 1
    and type(vim.lsp.config) == "table"
    and type(vim.lsp.enable) == "function"
end

---@return boolean
local function is_windows()
  return vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
end

---@return string
function M.managed_binary_path()
  local bin = is_windows() and "nex-lsp.exe" or "nex-lsp"
  return vim.fs.joinpath(vim.fn.stdpath("data"), "nexsim", "bin", bin)
end

---@return string|nil, string|nil
local function platform_asset_name()
  local uname = uv.os_uname()
  local sysname = (uname and uname.sysname or ""):lower()
  local machine = (uname and uname.machine or ""):lower()

  local is_arm64 = machine == "arm64" or machine == "aarch64"
  local is_x64 = machine == "x86_64" or machine == "amd64"

  if sysname == "darwin" and is_arm64 then
    return "nex-lsp-darwin-arm64", nil
  end
  if sysname == "darwin" and is_x64 then
    return "nex-lsp-darwin-x64", nil
  end
  if sysname == "linux" and is_x64 then
    return "nex-lsp-linux-x64", nil
  end
  if is_windows() and is_x64 then
    return "nex-lsp-windows-x64.exe", nil
  end

  return nil,
    string.format(
      "no prebuilt nex-lsp binary available for %s/%s; install nex-lsp on PATH or set `cmd`",
      sysname,
      machine
    )
end

---@param cmd string[]
---@return boolean
local function is_default_cmd(cmd)
  return cmd[1] == "nex-lsp" or cmd[1] == "nex-lsp.exe"
end

---@return string[]
local function effective_cmd()
  local cmd
  if not setup_done and has_native_lsp_config() then
    local native_cfg = vim.lsp.config[SERVER_NAME]
    if type(native_cfg) == "table" and native_cfg.cmd then
      cmd = normalize_cmd(native_cfg.cmd)
    end
  end
  if not cmd then
    cmd = normalize_cmd(active_config.cmd)
  end

  if is_default_cmd(cmd) and vim.fn.executable(cmd[1]) ~= 1 then
    local managed = M.managed_binary_path()
    if vim.fn.executable(managed) == 1 then
      cmd[1] = managed
    end
  end

  return cmd
end

---@param bufnr integer
---@return string|nil
local function resolve_root_dir(bufnr)
  local root = vim.fs.root(bufnr, active_config.root_markers)
  if root then
    return root
  end
  if not active_config.single_file_support then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name ~= "" then
    return vim.fs.dirname(name)
  end
  return vim.fn.getcwd()
end

---@return table
local function build_capabilities()
  local base = vim.lsp.protocol.make_client_capabilities()
  if active_config.capabilities then
    return vim.tbl_deep_extend("force", base, active_config.capabilities)
  end
  return base
end

---@param cmd string[]
local function configure_native_lsp(cmd)
  local lsp_cfg = {
    cmd = cmd,
    filetypes = active_config.filetypes,
    root_markers = active_config.root_markers,
    workspace_required = not active_config.single_file_support,
  }
  if active_config.capabilities then
    lsp_cfg.capabilities = active_config.capabilities
  end
  if active_config.on_attach then
    lsp_cfg.on_attach = active_config.on_attach
  end

  vim.lsp.config(SERVER_NAME, lsp_cfg)
end

--- Download or update the managed `nex-lsp` binary from GitHub Releases.
---@param on_complete? fun(binary_path: string|nil, err: string|nil)
function M.install(on_complete)
  if on_complete then
    table.insert(pending_callbacks, on_complete)
  end
  if downloading then
    return
  end

  local function finish(path, err)
    downloading = false
    local callbacks = pending_callbacks
    pending_callbacks = {}
    for _, cb in ipairs(callbacks) do
      cb(path, err)
    end
  end

  if vim.fn.executable("curl") ~= 1 then
    local err = "`curl` is required to auto-download nex-lsp"
    vim.notify(err, vim.log.levels.ERROR, { title = "Nexsim" })
    finish(nil, err)
    return
  end

  local asset_name, asset_err = platform_asset_name()
  if not asset_name then
    vim.notify(asset_err or "unsupported platform", vim.log.levels.ERROR, { title = "Nexsim" })
    finish(nil, asset_err)
    return
  end

  local target_path = M.managed_binary_path()
  local bin_dir = vim.fs.dirname(target_path)
  vim.fn.mkdir(bin_dir, "p")

  local temp_path = string.format("%s.download-%d", target_path, vim.fn.getpid())
  local url = string.format("%s/%s", RELEASES_LATEST_DOWNLOAD_BASE, asset_name)

  downloading = true
  vim.notify(
    string.format("Downloading nex-lsp (%s)...", asset_name),
    vim.log.levels.INFO,
    { title = "Nexsim" }
  )

  vim.system({ "curl", "-fsSL", "-o", temp_path, url }, { text = true }, function(result)
    vim.schedule(function()
      if result.code ~= 0 then
        pcall(uv.fs_unlink, temp_path)
        local err = string.format(
          "failed to download %s (curl exit %d): %s",
          asset_name,
          result.code,
          vim.trim(result.stderr or "")
        )
        vim.notify(err, vim.log.levels.ERROR, { title = "Nexsim" })
        finish(nil, err)
        return
      end

      if not is_windows() then
        -- 0755 in decimal = 493 (Lua 5.1 has no octal literals)
        uv.fs_chmod(temp_path, 493)
      end

      local ok, rename_err = uv.fs_rename(temp_path, target_path)
      if not ok then
        pcall(uv.fs_unlink, temp_path)
        local err = string.format("failed to install nex-lsp: %s", tostring(rename_err))
        vim.notify(err, vim.log.levels.ERROR, { title = "Nexsim" })
        finish(nil, err)
        return
      end

      vim.notify(
        string.format("Installed nex-lsp at %s", target_path),
        vim.log.levels.INFO,
        { title = "Nexsim" }
      )

      if has_native_lsp_config() then
        configure_native_lsp(effective_cmd())
      end

      finish(target_path, nil)
    end)
  end)
end

--- Configure `nex-lsp` for Neovim (0.11+ `vim.lsp.config` and 0.10 fallback).
---@param opts? table
function M.setup(opts)
  active_config = vim.tbl_deep_extend("force", {}, M.defaults, opts or {})
  active_config.cmd = normalize_cmd(active_config.cmd)
  setup_done = true

  local group = vim.api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
  local cmd = effective_cmd()

  if has_native_lsp_config() then
    configure_native_lsp(cmd)
    if active_config.autostart then
      if vim.fn.executable(cmd[1]) == 1 then
        vim.lsp.enable(SERVER_NAME, true)
      elseif active_config.auto_download and is_default_cmd(cmd) then
        vim.api.nvim_create_autocmd("FileType", {
          group = group,
          pattern = active_config.filetypes,
          once = true,
          callback = function()
            M.install(function(path)
              if path then
                configure_native_lsp(effective_cmd())
                vim.lsp.enable(SERVER_NAME, true)
              end
            end)
          end,
          desc = "Download nex-lsp on first VHDL file open",
        })
      else
        vim.lsp.enable(SERVER_NAME, true)
      end
    else
      vim.lsp.enable(SERVER_NAME, false)
    end
    return
  end

  if active_config.autostart then
    vim.api.nvim_create_autocmd("FileType", {
      group = group,
      pattern = active_config.filetypes,
      callback = function(args)
        M.start(args.buf)
      end,
      desc = "Attach nex-lsp to VHDL buffers",
    })
  end
end

--- Manually start and attach `nex-lsp` for the given buffer (defaults to current buffer).
---@param bufnr? integer
---@return integer|nil client_id
function M.start(bufnr)
  bufnr = bufnr or 0
  if bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end

  local cmd = effective_cmd()
  if vim.fn.executable(cmd[1]) ~= 1 then
    if active_config.auto_download and is_default_cmd(cmd) then
      M.install(function(path)
        if path and vim.api.nvim_buf_is_valid(bufnr) then
          M.start(bufnr)
        end
      end)
      return nil
    end

    vim.notify(
      string.format("nex-lsp executable not found: %s (run :NexsimInstall to download)", cmd[1]),
      vim.log.levels.WARN,
      { title = "Nexsim" }
    )
    return nil
  end

  local root_dir = resolve_root_dir(bufnr)
  if not root_dir then
    vim.notify(
      "nex-lsp: no workspace root found and single_file_support is disabled",
      vim.log.levels.WARN,
      { title = "Nexsim" }
    )
    return nil
  end

  return vim.lsp.start({
    name = SERVER_NAME,
    cmd = cmd,
    root_dir = root_dir,
    capabilities = build_capabilities(),
    on_attach = active_config.on_attach,
  }, {
    bufnr = bufnr,
  })
end

--- Return all active `nex-lsp` LSP clients.
---@return vim.lsp.Client[]
function M.get_clients()
  return vim.lsp.get_clients({ name = SERVER_NAME })
end

--- Restart all active `nex-lsp` clients and re-attach their buffers.
function M.restart()
  local clients = M.get_clients()
  local buffers = {}
  local seen = {}

  for _, client in ipairs(clients) do
    for bufnr in pairs(client.attached_buffers or {}) do
      if not seen[bufnr] and vim.api.nvim_buf_is_valid(bufnr) then
        seen[bufnr] = true
        table.insert(buffers, bufnr)
      end
    end
  end

  if has_native_lsp_config() and type(vim.lsp.is_enabled) == "function" and vim.lsp.is_enabled(SERVER_NAME) then
    configure_native_lsp(effective_cmd())
    vim.lsp.enable(SERVER_NAME, false)
    vim.defer_fn(function()
      vim.lsp.enable(SERVER_NAME, true)
    end, 150)
    vim.notify("Restarting nex-lsp...", vim.log.levels.INFO, { title = "Nexsim" })
    return
  end

  if #clients == 0 then
    M.start(0)
    return
  end

  for _, client in ipairs(clients) do
    client:stop()
  end

  vim.defer_fn(function()
    for _, bufnr in ipairs(buffers) do
      if vim.api.nvim_buf_is_valid(bufnr) then
        M.start(bufnr)
      end
    end
  end, 150)

  vim.notify("Restarting nex-lsp...", vim.log.levels.INFO, { title = "Nexsim" })
end

--- Display the current `nex-lsp` configuration and attached clients.
function M.info()
  local cmd = effective_cmd()
  local found = vim.fn.executable(cmd[1]) == 1
  local clients = M.get_clients()

  local lines = {
    string.format("setup(): %s", setup_done and "configured" or "using defaults"),
    string.format("cmd: %s (%s)", table.concat(cmd, " "), found and "found" or "not found"),
    string.format("managed path: %s", M.managed_binary_path()),
    string.format("active clients: %d", #clients),
  }

  for _, client in ipairs(clients) do
    local buf_count = 0
    for _ in pairs(client.attached_buffers or {}) do
      buf_count = buf_count + 1
    end
    table.insert(
      lines,
      string.format(
        "  - id=%d root=%s buffers=%d",
        client.id,
        client.config.root_dir or "<none>",
        buf_count
      )
    )
  end

  vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO, { title = "Nexsim" })
end

return M
