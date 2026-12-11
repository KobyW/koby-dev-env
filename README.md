# Koby's Dev Environment

An automated development environment setup using Ansible for Linux (Ubuntu/Debian) and macOS. This repository contains a playbook and configurations to quickly provision a consistent, feature-rich development environment across multiple machines.

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Prerequisites](#prerequisites)
- [Installation](#installation)
  - [Local Installation](#local-installation)
  - [Remote Installation](#remote-installation)
  - [Deploying Another Checkout (`repo_dir`)](#deploying-another-checkout-repo_dir)
- [Configuration Files](#configuration-files)
- [Installed Tools](#installed-tools)
- [Directory Structure](#directory-structure)
- [Tags System](#tags-system)
- [Customization](#customization)
- [Testing](#testing)
- [Troubleshooting](#troubleshooting)

## Overview

This repository provides an Ansible-based solution for setting up a complete development environment with modern terminal tools, text editors, and developer utilities. It's designed to be modular, allowing you to install only the components you need using Ansible tags.

Configs are symlinked from the checkout into your home directory, so `git pull` in the repo updates every machine's dotfiles without redeploying.

## Features

- **Automated Setup**: One-command installation using Ansible
- **Modular Installation**: Use tags to install only what you need
- **Modern Terminal Stack**: Zsh with Oh-My-Zsh, Powerlevel10k theme, and tmux (catppuccin)
- **Advanced Text Editing**: Neovim v0.12 with a lightweight hand-rolled config (lazy.nvim, LSP, treesitter, telescope)
- **Developer Tools**: Docker (+ Compose v2), npm, Rust/Cargo, and various CLI utilities
- **Version Control**: Lazygit for enhanced Git workflows
- **Claude Code**: Shared commands, scripts and statusline linked into `~/.claude`
- **Cross-Architecture Support**: Works on both x86_64 and ARM64 systems
- **Tested**: `test.sh` deploys the working tree into a fresh container, checks idempotence and asserts the result

## Prerequisites

- **Operating System**: Ubuntu/Debian (apt), or macOS with [Homebrew](https://brew.sh)
- **Ansible** on the machine you deploy from
- **sudo** on the target (you are prompted for the password; remote deploys can use a vault)

Everything else (git, curl, Python pip, build tools, ...) is installed by the playbook.

Ubuntu/Debian:
```bash
sudo apt-get update && sudo apt-get install ansible
```

macOS (the playbook stops early if Homebrew is missing):
```bash
brew install ansible
xcode-select --install   # recommended; the playbook warns if it is missing
```
`deploy-local.sh` installs the `community.general` collection from `requirements.yml` on macOS automatically. For a manual `ansible-playbook` run: `ansible-galaxy collection install -r requirements.yml`.

## Installation

### Local Installation

The easiest way to deploy on your local machine:

```bash
# Clone the repository (deploy-local.sh expects it at ~/koby-dev-env,
# see repo_dir below for other locations)
git clone https://github.com/KobyW/koby-dev-env ~/koby-dev-env
cd ~/koby-dev-env

# Run the deployment script (asks for your sudo password)
./deploy-local.sh
```

#### Local Installation Options

```bash
# Install everything
./deploy-local.sh

# Install only lightweight tools
./deploy-local.sh --tags light

# Install everything except heavy tools
./deploy-local.sh --skip-tags heavy

# Install specific tools only
./deploy-local.sh --tags "zsh,tmux,neovim"

# Skip the "press Enter to continue" prompt
./deploy-local.sh -y

# Dry run: show what would change
./deploy-local.sh -y --check --diff

# Verbose output for debugging
./deploy-local.sh -vv
```

`--tags`, `--skip-tags`, `-v`..`-vvvv`, `-y/--yes` and `-h/--help` are handled by the script; any other argument is passed straight to `ansible-playbook` (`--check`, `--diff`, `-e var=value`, `--list-tasks`, `--list-tags`, ...). The script always runs against `localhost` with `--ask-become-pass` and uses the repo's `ansible.cfg` from any working directory. `./deploy-local.sh --help` lists the tags.

### Remote Installation

1. Create an inventory file in `hosts/` (gitignored). `ansible_user` set here is honoured:
   ```ini
   [servers]
   myserver ansible_host=192.168.1.100 ansible_user=myuser
   ```

2. Optionally create a vault file in `creds/` (gitignored) from [`examples/creds.example.yml`](examples/creds.example.yml) and encrypt it:
   ```bash
   cp examples/creds.example.yml creds/myserver.yml   # set vault_ansible_user / vault_sudo_pass
   ansible-vault encrypt creds/myserver.yml
   ```
   - `vault_sudo_pass`: sudo password for become. Without it, pass `-K` (`--ask-become-pass`).
   - `vault_ansible_user`: login user when the inventory sets none. Order of precedence: `-e ansible_user=...` > inventory `ansible_user` > `vault_ansible_user` > your local `$USER`.

3. Deploy:
   ```bash
   ansible-playbook -i hosts/myserver.ini deploy.yml \
     --extra-vars "@creds/myserver.yml" \
     --ask-vault-pass \
     --private-key=<private-key-path>

   # Without a vault: prompt for the sudo password
   ansible-playbook -i hosts/myserver.ini deploy.yml -K --tags light
   ```

Notes:
- Set `ansible_user` / `ansible_connection` in the inventory or with `-e`, not with `-u` / `-c` (the playbook's defaults would override those flags).
- SSH host key checking is on. Connect once with `ssh` (or `ssh-keyscan`) first, or set `ANSIBLE_HOST_KEY_CHECKING=False` for throwaway hosts.
- Failures abort the run. Only best-effort network installers (pfetch, lazydocker, lazygit, cargo, Compose v2) are allowed to fail; they show as `ignored` in the recap.

### Deploying Another Checkout (`repo_dir`)

Every symlink, Claude asset and helper script comes from `repo_dir` on the target (default `~/koby-dev-env`). If `repo_dir` does not exist, the playbook clones `repo_url` (`https://github.com/KobyW/koby-dev-env`) at `repo_version` (`main`) into it; an existing directory is used as-is and never pulled.

```bash
# Link a worktree / branch checkout instead of ~/koby-dev-env
./deploy-local.sh -e repo_dir=$HOME/src/koby-dev-env-feature

# Pull the existing checkout (opt-in, never runs by default)
./deploy-local.sh --tags sync
```

The zshrc finds the checkout through its own `~/.zshrc` symlink, so the machine-specific file and helpers work from any `repo_dir`.

## Configuration Files

### Core Configurations

| File | Purpose |
|------|---------|
| `configs/zshrc` | Zsh shell configuration with plugins, aliases, and custom functions |
| `configs/p10k.zsh` | Powerlevel10k theme configuration for an enhanced prompt |
| `configs/tmux.conf` | Tmux configuration with custom keybindings and plugins |
| `configs/nvim/` | Neovim configuration (init.lua, plugin specs in `lua/plugins/`, custom modules in `lua/koby/`, LSP settings in `lsp/`) |
| `configs/claude/` | Claude Code assets (commands, scripts, statusline, `settings.fragment.json`, `templates/CLAUDE.md`) |

Existing real files at the link destinations are moved to `<file>.bak-<timestamp>` once; later runs just refresh the symlinks.

#### zshrc behaviour

- The pfetch + `HOST:` banner only shows in a top-level interactive terminal: not inside tmux, not in AI agent shells (`$CLAUDECODE`) and not for `zsh -c` / `zsh -i -c`. Startup is otherwise silent; `ZSHRC_VERBOSE=1 zsh` prints what is being loaded.
- `cd` is zoxide (`zoxide init --cmd cd`) for humans. In Claude Code shells (`$CLAUDECODE` set) `cd` stays the builtin (`z`/`zi` still work) and the zoxide doctor warning is off.
- `zshcat` prints `~/.zshrc` (renamed from `zcat`, which shadowed gzip's `zcat`).
- `EDITOR`/`VISUAL` are `nvim` (falling back to `vim`); `cat` is `bat`/`batcat` when installed; nvm is lazy-loaded.
- Machine-specific settings go in `env/zsh-machine-specific.zshrc` (gitignored, see [Customization](#customization)).

### Environment Files

| File | Purpose |
|------|---------|
| `env/zsh-machine-specific.zshrc` | Machine-specific Zsh configurations (gitignored) |
| `env/zsh-machine-specific.example` | Template for machine-specific settings |
| `examples/creds.example.yml` | Template for a remote-deploy vault file |

### Helper Scripts

| Script | Purpose |
|------|---------|
| `deploy-local.sh` | Simplified local deployment with colorful UI |
| `test.sh` | Test the playbook in a disposable Docker container (see [Testing](#testing)) |
| `capture-configs.sh` | Copy live machine configs back into the repo (skips already-symlinked ones) |
| `util/misc/claude-init.sh` | `claude-init`: create `./CLAUDE.md` from a template and offer common MCP servers (context7, Playwright, Task Master), skipping ones already configured |
| `util/misc/decommission-lunarvim.sh` | Back up (tarball in `~/.dotfile-backups`) and remove a legacy LunarVim install |
| `util/misc/setup-docker-permissions.sh` | Configure Docker group membership and `/docker_data` permissions |
| `util/misc/tmux-worktrees.sh` | tmux session with one window per subdirectory (worktrees) |
| `util/misc/upscale-image.sh` | GPU image upscaling with Real-ESRGAN |
| `util/ssh/zsh-ssh-util.zshrc` | SSH helpers for Zsh (`ssh-create-key` (ed25519), `ssa`, `sendsshkeys`, ...) |

`claude-init` uses `$CLAUDE_MD_TEMPLATE` if set, else `~/STD-CLAUDE.md` (legacy), else the repo's `configs/claude/templates/CLAUDE.md`, and asks before overwriting an existing `CLAUDE.md`.

## Installed Tools

### Core Tools (Always Installed)

- **Linux**: git, curl, build-essential, python3-pip, net-tools, nmap, unzip
- **macOS** (Homebrew): git, curl, python3, nmap, unzip

### Lightweight Tools (Tag: `light`)

- **Zsh & Oh-My-Zsh**: Modern shell with plugin framework, set as the login shell
  - Zsh-autosuggestions plugin for command completion
- **Powerlevel10k**: Feature-rich Zsh theme
- **Tmux**: Terminal multiplexer with TPM; catppuccin theme pinned to **v2.3.0** (v2 option names)
- **Neovim v0.12**: Official release tarball on Linux (x86_64/arm64), Homebrew on macOS
  - Hand-rolled config: lazy.nvim, LSP (mason), treesitter, telescope, nvim-tree, noice, lualine, neoscroll, modicator
  - Any legacy LunarVim install is backed up and removed automatically
- **tree-sitter CLI**: builds nvim-treesitter parsers (GitHub release binary in `~/.local/bin` on Linux, `tree-sitter-cli` via brew on macOS)
- **Ripgrep** and **fd**: Fast search used by telescope (Debian/Ubuntu's `fdfind` is linked to `~/.local/bin/fd`)
- **jq**: JSON processor (Claude statusline and settings merge)
- **xclip** (Linux): Clipboard for the `xc`/`xp` aliases (macOS uses pbcopy)
- **Bat**: Enhanced `cat` with syntax highlighting
- **Zoxide**: Smarter `cd` command with directory jumping
- **Fzf**: Fuzzy finder for command-line
- **Wget**: Network downloader
- **Pfetch**: System information display
- **Lazydocker**: Docker management TUI
- **Lazygit**: Git management TUI (Linux: pinned release, upgraded when the pinned version changes)
- **Claude Code assets**: `~/.claude/commands/*.md`, `~/.claude/scripts/*.sh`, `~/.claude/skills/*` and `~/.claude/statusline-command.sh` are symlinked to the repo (stale links into the repo are pruned). `configs/claude/settings.fragment.json` is merged into `~/.claude/settings.json` with jq: existing values always win, the file is created if missing, and the original is backed up once to `settings.json.pre-koby-dev-env`.

Pinned versions and per-arch SHA-256 checksums live in `deploy.yml`: `neovim_version`/`neovim_sha256`, `tree_sitter_version`/`tree_sitter_sha256`, `lazygit_version`/`lazygit_sha256`.

### Heavy Tools (Tag: `heavy`)

- **Docker** (Linux): `docker.io` (skipped when Docker CE is installed), Compose v2 via `docker-compose-v2` when `docker compose` is missing and apt has it, and your user is added to the `docker` group (log out/in or `newgrp docker`)
- **NPM** (Linux) / **Node** (macOS)
- **Rust/Cargo**: via rustup
- **macOS**: Docker Desktop or Colima guidance is printed

## Directory Structure

```
koby-dev-env/
├── deploy.yml              # Main playbook: play header, vars, task imports
├── tasks/                  # Tasks per area (statically imported by deploy.yml)
│   ├── preflight.yml      # Vault become password, Homebrew/Xcode checks
│   ├── base.yml           # apt cache, base packages, repo clone/sync
│   ├── light-packages.yml # Light packages, fd link, zoxide
│   ├── zsh.yml            # zsh, Oh My Zsh, autosuggestions, .zshrc, login shell
│   ├── p10k.yml           # Powerlevel10k
│   ├── neovim.yml         # Neovim, tree-sitter CLI, LunarVim migration, nvim config
│   ├── tmux.yml           # tmux, tpm, .tmux.conf
│   ├── claude.yml         # ~/.claude links and settings merge
│   ├── cli-tools.yml      # pfetch, lazydocker, lazygit
│   ├── heavy.yml          # cargo, docker/npm/node, compose v2, docker group
│   └── link-dotfile.yml   # Shared "back up and symlink one dotfile" tasks
├── roles/
│   └── connection_defaults/ # ansible_user/ansible_connection defaults (lowest precedence)
├── deploy-local.sh         # Local deployment script
├── test.sh                 # Docker-based playbook test
├── Dockerfile              # Test target image used by test.sh
├── ansible.cfg             # Ansible configuration
├── requirements.yml        # Ansible collections (community.general)
├── capture-configs.sh      # Copy live configs back into the repo
├── configs/                # Configuration files
│   ├── zshrc              # Zsh configuration
│   ├── p10k.zsh           # Powerlevel10k theme
│   ├── tmux.conf          # Tmux configuration
│   ├── nvim/              # Neovim configuration (init.lua, lua/, lsp/)
│   └── claude/            # Claude Code commands, scripts, statusline, settings fragment, templates
├── examples/
│   └── creds.example.yml  # Vault file template
├── creds/                  # Vault credentials (gitignored)
├── hosts/                  # Inventory files for remote hosts (gitignored)
├── env/                    # Machine-specific zsh config
├── util/                   # Utility scripts
│   ├── misc/              # Miscellaneous utilities
│   └── ssh/               # SSH-related utilities
└── README.md              # This file
```

## Tags System

The playbook uses Ansible tags to control which components are installed. With no tags, everything runs except `sync`.

### Available Tags

| Tag | Description | Tools Included |
|-----|-------------|----------------|
| `always` | Always run (prerequisites) | Pre-flight checks, base packages, repo clone if missing |
| `light` | Lightweight tools | Everything below except `heavy`, `docker`, `cargo` and `sync` |
| `heavy` | Resource-intensive tools | Docker, Compose v2, docker group, npm/node, Cargo |
| `zsh` | Zsh only | zsh, Oh-My-Zsh, autosuggestions, `.zshrc` link, login shell |
| `oh-my-zsh`, `zsh-autosuggestions`, `zshrc-copy`, `zsh-shell` | Single zsh steps | |
| `p10k` | Powerlevel10k theme | Theme clone and `.p10k.zsh` link |
| `neovim` | Neovim editor | Neovim install, tree-sitter CLI, LunarVim migration, config symlink |
| `nvim-config` | Neovim config only | Symlink `~/.config/nvim` to the repo config |
| `tree-sitter` | tree-sitter CLI only | CLI for nvim-treesitter parser builds |
| `lvim-migrate` | LunarVim removal only | Backup + decommission of a legacy LunarVim install |
| `tmux` | Tmux only | tmux, TPM, `.tmux.conf` link (`tpm`, `tmux-copy` individually) |
| `claude` | Claude Code assets | Links into `~/.claude` and settings merge |
| `claude-settings` | Claude settings only | Merge `settings.fragment.json` into `~/.claude/settings.json` |
| `zoxide`, `pfetch`, `lazygit`, `lazydocker` | Single light tools | |
| `docker` | Docker setup | docker group membership, Compose v2, macOS guidance (the engine itself comes from `heavy`) |
| `cargo` | Rust/Cargo only | Rust toolchain via rustup |
| `sync` | Opt-in only | `git pull` the existing checkout (never runs by default) |

### Tag Usage Examples

```bash
# Install everything
ansible-playbook deploy.yml -i localhost, --connection=local -K

# Install only lightweight tools
ansible-playbook deploy.yml -i localhost, --connection=local -K --tags "light"

# Install Zsh and Tmux only
ansible-playbook deploy.yml -i localhost, --connection=local -K --tags "zsh,tmux"

# Install everything except Docker and Cargo
ansible-playbook deploy.yml -i localhost, --connection=local -K --skip-tags "docker,cargo"

# Sync repository and update (normally skipped)
ansible-playbook deploy.yml -i localhost, --connection=local -K --tags "sync"
```

## Customization

### Adding Machine-Specific Configuration

1. Run `ezm` (alias for `edit-machine-specific`), or copy the template by hand:
   ```bash
   cp env/zsh-machine-specific.example env/zsh-machine-specific.zshrc
   ```

2. Edit `env/zsh-machine-specific.zshrc` with your custom settings (it is gitignored)

3. Every `*.zshrc` in `env/` and `util/ssh/` is sourced by the main zshrc

### Remote Host Setup

See [Remote Installation](#remote-installation): an inventory in `hosts/`, an optional vault in `creds/` from `examples/creds.example.yml`, then `ansible-playbook -i hosts/<inventory>.ini deploy.yml ...`.

## Testing

`test.sh` runs the playbook against a disposable Docker container and checks the result:

1. Builds a minimal SSH target (`Dockerfile`: sshd, sudo, python3 and nothing else) from the chosen base image.
2. Copies the **working tree**, uncommitted changes included and gitignored files (creds, hosts, machine-specific zshrc) excluded, to `~/koby-dev-env` in the container, so the GitHub clone is skipped and exactly what is on disk is tested.
3. Runs the playbook over SSH (random free localhost port, throwaway ed25519 key, inventory `ansible_user`). The run must succeed.
4. Runs it again: it must report `changed=0`; any task that changed is listed by name.
5. Runs it a third time with `--check --diff`: must report `failed=0` and `changed=0`.
6. Asserts the environment: dotfile and Claude links, zsh login shell, `zsh -i -c exit` prints nothing, tool presence and pinned versions (nvim, tree-sitter, lazygit), tmux loads its config (also with TPM plugins installed and catppuccin at v2.3.0), lazy.nvim installs the plugins, `nvim --headless +qa` is clean, nvim-treesitter builds parsers, and for heavy runs the docker group, Compose v2, npm and cargo.

It prints a PASS/FAIL summary and exits non-zero on failure. The container and image are removed afterwards.

```bash
./test.sh                                   # ubuntu:24.04, full run incl. heavy
./test.sh --image debian:trixie --light     # another base image, light tag only
./test.sh --tags zsh,tmux                   # custom tags (assertions need light)
./test.sh -i                                # offer a shell in the container, ask before cleanup
DOCKER="sudo docker" ./test.sh              # when your user can't reach the docker socket
./test.sh --help                            # all options (--skip-tags, --repo-dir, --keep, ...)
```

Requires Docker, Ansible, OpenSSH and git on the machine running the test. A full run downloads a few hundred MB and takes about 5-10 minutes (a light run about 3); `--no-nvim-plugins` skips the Neovim plugin and parser builds. macOS paths are not covered.

## Troubleshooting

### Common Issues

1. **Neovim Installation Fails**
   - The playbook automatically detects architecture (x86_64 vs arm64) and downloads the matching official tarball
   - The pinned version lives in the `neovim_version` var in `deploy.yml`
   - Check the output with `-vv` flag for detailed error messages

2. **Neovim Plugins or LSP Misbehaving**
   - Run `:checkhealth` and `:Lazy` in Neovim to diagnose issues
   - LSP servers are managed with `:Mason` (`ts_ls` is only installed when npm is available)
   - A LunarVim backup tarball (if one was migrated) is in `~/.dotfile-backups/`

3. **Treesitter Errors After Updating (one-time step on existing machines)**
   - nvim-treesitter now tracks its `main` branch (the old `master` breaks on Neovim 0.12). Parsers are built with the tree-sitter CLI (>= 0.26.1, installed by the `tree-sitter` tag) and a C compiler, and live in `~/.local/share/nvim/site/parser`
   - Remove the parsers the old branch left inside the plugin, then restart nvim:
     ```bash
     rm -rf ~/.local/share/nvim/lazy/nvim-treesitter/{parser,parser-info}
     ```

4. **Zsh Not Default Shell**
   - Log out and log back in after installation
   - Manually change shell: `chsh -s /bin/zsh`

5. **Tmux Plugins Not Loading or Theme Looks Wrong**
   - Open tmux and press `Prefix + I` (default: `Ctrl-b` then `I`) to install plugins
   - catppuccin is pinned to v2.3.0, and TPM never re-checks-out an installed plugin. On machines that still have catppuccin v1, run `tpm-install` once (it removes `~/.tmux/plugins/tmux` and reinstalls)

6. **Docker Permission Issues**
   - The `heavy`/`docker` tags add you to the `docker` group; log out and back in (or `newgrp docker`)
   - Or use the helper script: `util/misc/setup-docker-permissions.sh`

7. **Host Key Verification Failed (remote deploys)**
   - Host key checking is enabled: `ssh` to the host once to accept its key

### Debug Mode

For verbose output during installation:
```bash
# Increasing levels of verbosity
./deploy-local.sh -v    # Basic verbose
./deploy-local.sh -vv   # More verbose
./deploy-local.sh -vvv  # Debug level
./deploy-local.sh -vvvv # Maximum verbosity
```

## Post-Installation Steps

After successful installation:

1. **Restart your shell** or log out/in for Zsh to become default
2. **Configure Powerlevel10k**: Run `p10k configure` if prompted
3. **Install Tmux plugins**: Start tmux and press `Prefix + I`
4. **Open Neovim**: Run `nvim` — lazy.nvim bootstraps and installs plugins (and treesitter parsers) on first launch
5. **Docker** (if installed): Log out and back in (or run `newgrp docker`) to use docker without sudo

## Contributing

Feel free to submit issues and enhancement requests!

## Author

**Koby W**  
GitHub: [KobyW](https://github.com/KobyW)
