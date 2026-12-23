local options = {
  filters = {
    dotfiles = false,
  },
  disable_netrw = true,
  hijack_cursor = true,
  sync_root_with_cwd = true,
  update_focused_file = {
    enable = true,
    update_root = true,
  },
  view = {
    side = "left",
    width = 25,
  },
}

return options
