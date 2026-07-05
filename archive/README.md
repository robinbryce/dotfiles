# Archived legacy dotfiles (pre Option C layout).

Moved here during profile-based restructure. Safe to delete after migration
is verified. Do not symlink from `install.sh`.

- `dotbashrc_banks`, `dotbash_*` — replaced by `profiles/` + `home/.bashrc`
  (including `cursor-*` aliases → `profiles/common/agents.sh` functions)
- `tuskfiles/` — tusk discovery removed; use `task`/`devx`
- `nvim/` — legacy vim config; use neovim-configs repo
- `envrc/banks/` — project-specific envrc paths belong in project repos
