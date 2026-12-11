if vim.g.loaded_nexsim then
  return
end
vim.g.loaded_nexsim = true

vim.api.nvim_create_user_command("NexsimInfo", function()
  require("nexsim").info()
end, { desc = "Show nex-lsp status and attached workspaces" })

vim.api.nvim_create_user_command("NexsimStart", function()
  require("nexsim").start(0)
end, { desc = "Start and attach nex-lsp to the current buffer" })

vim.api.nvim_create_user_command("NexsimRestart", function()
  require("nexsim").restart()
end, { desc = "Restart active nex-lsp language server instances" })

vim.api.nvim_create_user_command("NexsimInstall", function()
  local nexsim = require("nexsim")
  nexsim.install(function(path)
    if path then
      nexsim.restart()
    end
  end)
end, { desc = "Download or update the managed nex-lsp binary from GitHub Releases" })
