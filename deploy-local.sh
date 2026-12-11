#!/bin/bash

# Deploy script for localhost installation
# This script runs the ansible playbook against localhost without requiring
# inventory files or vault credentials

set -e

# Color definitions
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
MAGENTA='\033[0;35m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

echo ""
echo -e "${BOLD}${YELLOW}██╗  ██╗ ██████╗ ██████╗ ██╗   ██╗${NC}"
echo -e "${BOLD}${YELLOW}██║ ██╔╝██╔═══██╗██╔══██╗╚██╗ ██╔╝${NC}"
echo -e "${BOLD}${YELLOW}█████╔╝ ██║   ██║██████╔╝ ╚████╔╝${NC}"
echo -e "${BOLD}${YELLOW}██╔═██╗ ██║   ██║██╔══██╗  ╚██╔╝${NC}"
echo -e "${BOLD}${YELLOW}██║  ██╗╚██████╔╝██████╔╝   ██║${NC}"
echo -e "${BOLD}${YELLOW}╚═╝  ╚═╝ ╚═════╝ ╚═════╝    ╚═╝ ${NC}"
echo -e "${CYAN}=========================================${NC}"
echo -e "${BOLD}${GREEN}Koby Dev Environment - Local Deployment${NC}"

echo -e "${CYAN}=========================================${NC}"
echo ""
echo -e "${YELLOW}This will install the development environment on localhost.${NC}"
if [[ "$(uname -s)" == "Darwin" ]]; then
    echo -e "${YELLOW}macOS detected. Sudo password is only needed for a few system tasks.${NC}"
    echo -e "${YELLOW}Most packages will be installed via Homebrew (no sudo required).${NC}"
else
    echo -e "${YELLOW}You will be prompted for your sudo password if needed.${NC}"
fi
echo ""

# Detect OS
OS="$(uname -s)"

# Check if ansible-playbook is installed
if ! command -v ansible-playbook &> /dev/null; then
    echo -e "${RED}Error: ansible-playbook is not installed.${NC}"
    echo -e "${YELLOW}Please install ansible first:${NC}"
    if [[ "$OS" == "Darwin" ]]; then
        echo -e "${GREEN}  brew install ansible${NC}"
    else
        echo -e "${GREEN}  sudo apt-get update && sudo apt-get install ansible${NC}"
    fi
    exit 1
fi

# Get the directory where this script is located
SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"

# Use the repo's ansible.cfg even when invoked from another directory
# (Ansible only reads ./ansible.cfg from the current working directory).
export ANSIBLE_CONFIG="${ANSIBLE_CONFIG:-$SCRIPT_DIR/ansible.cfg}"

# On macOS, ensure the collections from requirements.yml are installed
# (community.general provides the homebrew module)
if [[ "$OS" == "Darwin" ]]; then
    if ! ansible-galaxy collection list 2>/dev/null | grep -q "community.general"; then
        echo -e "${YELLOW}Installing required Ansible collections from requirements.yml${NC}"
        ansible-galaxy collection install -r "$SCRIPT_DIR/requirements.yml"
    fi
fi

show_help() {
    echo -e "${BOLD}Usage:${NC} $0 [OPTIONS] [ANSIBLE-PLAYBOOK OPTIONS...]"
    echo ""
    echo -e "${BOLD}Options:${NC}"
    echo -e "  ${CYAN}--tags TAGS${NC}        Only run tasks with specific tags (e.g., 'light' or 'zsh,tmux')"
    echo -e "  ${CYAN}--skip-tags TAGS${NC}   Skip tasks with specific tags (e.g., 'heavy')"
    echo -e "  ${CYAN}-v, -vv, -vvv, -vvvv${NC}  Increase verbosity of ansible output"
    echo -e "  ${CYAN}-y, --yes${NC}          Do not wait for Enter before running"
    echo -e "  ${CYAN}--help, -h${NC}         Show this help message"
    echo ""
    echo -e "  Any other option is passed straight to ansible-playbook, e.g."
    echo -e "  ${CYAN}--check${NC}, ${CYAN}--diff${NC}, ${CYAN}-e repo_dir=/path${NC}, ${CYAN}--list-tasks${NC}, ${CYAN}--list-tags${NC}"
    echo ""
    echo -e "${BOLD}Available tags:${NC}"
    echo -e "  ${GREEN}light${NC}               - Lightweight tools and configs (everything below except heavy ones)"
    echo -e "  ${GREEN}heavy${NC}               - Resource-intensive tools (docker, npm/node, cargo)"
    echo -e "  ${GREEN}zsh${NC}                 - Oh My Zsh, zsh-autosuggestions, .zshrc link, default shell"
    echo -e "  ${GREEN}oh-my-zsh${NC}, ${GREEN}zsh-autosuggestions${NC}, ${GREEN}zshrc-copy${NC}, ${GREEN}zsh-shell${NC} - individual zsh steps"
    echo -e "  ${GREEN}p10k${NC}                - Powerlevel10k theme and .p10k.zsh link"
    echo -e "  ${GREEN}neovim${NC}              - Neovim, LunarVim migration and config link"
    echo -e "  ${GREEN}nvim-config${NC}         - Only link ~/.config/nvim"
    echo -e "  ${GREEN}lvim-migrate${NC}        - Only back up and remove an old LunarVim install"
    echo -e "  ${GREEN}tree-sitter${NC}         - Only install the tree-sitter CLI (nvim-treesitter parsers)"
    echo -e "  ${GREEN}tmux${NC}                - tpm and .tmux.conf link (${GREEN}tpm${NC}, ${GREEN}tmux-copy${NC} individually)"
    echo -e "  ${GREEN}claude${NC}              - Claude Code commands/scripts/skills links and settings"
    echo -e "  ${GREEN}claude-settings${NC}     - Only merge the settings.json fragment"
    echo -e "  ${GREEN}zoxide${NC}, ${GREEN}pfetch${NC}, ${GREEN}lazygit${NC}, ${GREEN}lazydocker${NC} - individual light tools"
    echo -e "  ${GREEN}docker${NC}              - docker group membership, compose v2, macOS guidance"
    echo -e "  ${GREEN}cargo${NC}               - Rust toolchain via rustup"
    echo -e "  ${GREEN}sync${NC}                - Opt-in: git pull the koby-dev-env checkout (never runs by default)"
    echo ""
    echo -e "${BOLD}Examples:${NC}"
    echo -e "  ${BLUE}$0${NC}                       # Install everything"
    echo -e "  ${BLUE}$0 --tags light${NC}          # Install only lightweight tools"
    echo -e "  ${BLUE}$0 --skip-tags heavy${NC}     # Install everything except heavy tools"
    echo -e "  ${BLUE}$0 --tags zsh,tmux${NC}       # Install only zsh and tmux"
    echo -e "  ${BLUE}$0 -vv${NC}                    # Install everything with verbose output"
    echo -e "  ${BLUE}$0 --tags neovim -vvv${NC}    # Debug the Neovim installation"
    echo -e "  ${BLUE}$0 -y --check --diff${NC}     # Dry run without the confirmation prompt"
}

TAGS=()
SKIP_TAGS=()
VERBOSITY=()
PASSTHROUGH=()
ASSUME_YES=0
LIST_ONLY=0

need_arg() {
    [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || {
        echo -e "${RED}Error: option $1 requires an argument (see --help)${NC}" >&2
        exit 2
    }
}

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --tags)
            need_arg "$@"
            TAGS=(--tags "$2")
            shift 2
            ;;
        --skip-tags)
            need_arg "$@"
            SKIP_TAGS=(--skip-tags "$2")
            shift 2
            ;;
        -v|-vv|-vvv|-vvvv)
            VERBOSITY=("$1")
            shift
            ;;
        -y|--yes)
            ASSUME_YES=1
            shift
            ;;
        --help|-h)
            show_help
            exit 0
            ;;
        *)
            # Everything else goes to ansible-playbook untouched
            case $1 in
                --list-tasks|--list-tags|--list-hosts|--syntax-check)
                    LIST_ONLY=1
                    ;;
            esac
            PASSTHROUGH+=("$1")
            shift
            ;;
    esac
done

# Build the ansible-playbook command
CMD=(
    ansible-playbook
    -i localhost,
    --connection=local
    --ask-become-pass
    "${VERBOSITY[@]}"
    "${TAGS[@]}"
    "${SKIP_TAGS[@]}"
    "${PASSTHROUGH[@]}"
    "$SCRIPT_DIR/deploy.yml"
)

echo -e "${CYAN}Running:${NC} ${BOLD}$(printf '%q ' "${CMD[@]}")${NC}"
echo ""
if [[ $ASSUME_YES -eq 0 && $LIST_ONLY -eq 0 ]]; then
    echo -e "${YELLOW}Press Ctrl+C to cancel, or Enter to continue...${NC}"
    if ! read -r; then
        echo -e "${RED}No input available; re-run with -y/--yes to skip the prompt.${NC}"
        exit 1
    fi
fi

# Execute the playbook
"${CMD[@]}"

if [[ $LIST_ONLY -eq 1 ]]; then
    exit 0
fi

echo ""
echo -e "${CYAN}=========================================${NC}"
echo -e "${BOLD}${GREEN}Deployment complete!${NC}"
echo -e "${CYAN}=========================================${NC}"
echo ""
echo -e "${BOLD}You may need to:${NC}"
echo -e "${YELLOW}1.${NC} Log out and log back in for shell changes to take effect"
echo -e "${YELLOW}2.${NC} Open a new terminal to use zsh as your default shell"
echo -e "${YELLOW}3.${NC} Run ${GREEN}'tmux'${NC} and press ${GREEN}Prefix+I${NC} to install tmux plugins"
echo -e "${YELLOW}4.${NC} Run ${GREEN}'vim'${NC} to open NeoVim and let it install plugins"
echo -e "${YELLOW}5.${NC} Log out and back in (or run ${GREEN}'newgrp docker'${NC}) to use docker without sudo"
