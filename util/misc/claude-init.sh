#!/bin/bash

# Claude Init Script
# Creates a CLAUDE.md in the current directory from a template and offers to
# add commonly used MCP servers to the project.
#
# Template: $CLAUDE_MD_TEMPLATE, else ~/STD-CLAUDE.md if it exists (legacy),
# else configs/claude/templates/CLAUDE.md from this repo.

# Color definitions
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Resolve the repo from this script's real location (it's usually run via an alias)
SCRIPT_PATH="${BASH_SOURCE[0]}"
while [ -L "$SCRIPT_PATH" ]; do
    link="$(readlink "$SCRIPT_PATH")"
    case "$link" in
        /*) SCRIPT_PATH="$link" ;;
        *) SCRIPT_PATH="$(dirname "$SCRIPT_PATH")/$link" ;;
    esac
done
REPO_DIR="$(cd "$(dirname "$SCRIPT_PATH")/../.." && pwd)"
REPO_TEMPLATE="$REPO_DIR/configs/claude/templates/CLAUDE.md"

if [[ -n "$CLAUDE_MD_TEMPLATE" ]]; then
    TEMPLATE="$CLAUDE_MD_TEMPLATE"
elif [[ -f "$HOME/STD-CLAUDE.md" ]]; then
    TEMPLATE="$HOME/STD-CLAUDE.md"
else
    TEMPLATE="$REPO_TEMPLATE"
fi

ask_yes_no() {
    local response
    echo -e "\n${YELLOW}$1 (yes/y/no/n)${NC}"
    read -r response
    [[ "$response" =~ ^([Yy][Ee][Ss]|[Yy])$ ]]
}

# Create CLAUDE.md in the current directory
if [[ ! -f "$TEMPLATE" ]]; then
    echo -e "${RED}✗ CLAUDE.md template not found: $TEMPLATE${NC}"
    exit 1
fi

if [[ -e ./CLAUDE.md ]] && ! ask_yes_no "./CLAUDE.md already exists. Overwrite it?"; then
    echo -e "${YELLOW}⊘ Keeping existing CLAUDE.md${NC}"
else
    echo -e "${CYAN}Creating CLAUDE.md from $TEMPLATE...${NC}"
    if cp "$TEMPLATE" ./CLAUDE.md; then
        echo -e "${GREEN}✓ CLAUDE.md created successfully${NC}"
    else
        echo -e "${RED}✗ Failed to create CLAUDE.md${NC}"
        exit 1
    fi
fi

# Install MCPs with user confirmation
echo -e "\n${BLUE}=== MCP Installation ===${NC}"

if ! command -v claude &>/dev/null; then
    echo -e "${YELLOW}⊘ claude CLI not found, skipping MCP installation${NC}"
    exit 0
fi

# install_mcp <name> <label> <claude mcp add args...>
install_mcp() {
    local name="$1" label="$2"
    shift 2
    if claude mcp get "$name" &>/dev/null; then
        echo -e "\n${GREEN}✓ $label MCP already configured${NC}"
        return
    fi
    if ask_yes_no "Do you want to install $label MCP?"; then
        echo -e "${CYAN}Installing $label MCP...${NC}"
        if claude mcp add "$@"; then
            echo -e "${GREEN}✓ $label MCP installation complete${NC}"
        else
            echo -e "${RED}✗ $label MCP installation failed${NC}"
        fi
    else
        echo -e "${YELLOW}⊘ Skipping $label MCP${NC}"
    fi
}

install_mcp context7 context7 --transport http context7 https://mcp.context7.com/mcp
install_mcp playwright Playwright playwright npx @playwright/mcp@latest
install_mcp taskmaster-ai task-master-ai --scope project taskmaster-ai -- npx -y --package=task-master-ai task-master-ai

echo -e "\n${BLUE}=== Claude initialization complete ===${NC}"
