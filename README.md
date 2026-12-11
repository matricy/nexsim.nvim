# nexsim.nvim

Neovim integration for [`nex-lsp`](https://github.com/matricy/nexsim-releases/wiki/nex-lsp), the VHDL language server from [Nexsim](https://nexsim.dev).

Supports Neovim **0.11+** (native `vim.lsp.config`) and Neovim **0.10** (`vim.lsp.start` fallback), and automatically downloads `nex-lsp` from [matricy/nexsim-releases](https://github.com/matricy/nexsim-releases/releases/latest) if it is not already on your `PATH`.

## About Nexsim

**Nexsim** is a modern, unified EDA toolchain built for zero-friction hardware development — write HDL, simulate, verify, share, and iterate quickly from your editor, CLI, CI, web, or desktop, with workflows designed for both engineers and AI agents.

Full IEEE 1076-2008 coverage is not complete yet and is actively being expanded, so expect some unimplemented constructs to surface as informational diagnostics along the way. `nex-lsp` shares its VHDL front end with the Nexsim simulator, meaning every release brings new language features to both your editor and simulations at once. See [Supported VHDL Features](https://nexsim.dev/docs/reference/supported-features/) and [Known Limitations](https://nexsim.dev/docs/reference/limitations/).

## Install (`lazy.nvim`)

```lua
{
  "matricy/nexsim.nvim",
  ft = { "vhdl" },
  opts = {},
}
```

## Configuration

```lua
require("nexsim").setup({
  cmd = { "nex-lsp" },                 -- string or string[]
  filetypes = { "vhdl" },              -- filetypes that attach nex-lsp
  root_markers = { "nex.toml", ".git" },
  autostart = true,                    -- auto-attach on VHDL buffers
  auto_download = true,                -- download nex-lsp from GitHub Releases if missing
  single_file_support = true,          -- attach outside a workspace root
  capabilities = nil,                  -- optional extra LSP capabilities
  on_attach = nil,                     -- optional function(client, bufnr)
})
```

### File Watching on Linux

`nex-lsp` dynamically registers `workspace/didChangeWatchedFiles` for `**/*.vhd`, `**/*.vhdl`, and `**/nex.toml` whenever the client advertises `dynamicRegistration = true`. On Linux, Neovim disables recursive file watching by default — enable it per server if desired:

```lua
require("nexsim").setup({
  capabilities = {
    workspace = {
      didChangeWatchedFiles = {
        dynamicRegistration = true,
      },
    },
  },
})
```

## Commands

| Command | Description |
| --- | --- |
| `:NexsimInfo` | Show resolved `nex-lsp` path, availability, and attached workspace clients. |
| `:NexsimStart` | Start and attach `nex-lsp` to the current buffer. |
| `:NexsimRestart` | Restart all active `nex-lsp` clients and re-attach their buffers. |
| `:NexsimInstall` | Download or update the managed `nex-lsp` binary from GitHub Releases. |

## Links

- [nex-lsp Features & Wiki](https://github.com/matricy/nexsim-releases/wiki/nex-lsp)
- [Supported VHDL Features](https://nexsim.dev/docs/reference/supported-features/)
- [Documentation](https://nexsim.dev/docs/getting-started/introduction/)
