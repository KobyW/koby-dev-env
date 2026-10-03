#!/bin/bash
# new-worktree.sh - Create a git worktree with a full tmux dev environment
#
# Layout per window (2x2):
# ┌──────────────────────┬──────────────────┐
# │  cdsp / claude       │    lazygit       │
# │  (or shell)          │    (or shell)    │
# ├──────────────────────┼──────────────────┤
# │  <pm> dev            │  npx convex dev  │
# │  --hostname 0.0.0.0  │  (or shell)      │
# │  --port <port>       │                  │
# └──────────────────────┴──────────────────┘
#
# The dev server binds 0.0.0.0 so it is reachable from the LAN. Flags follow
# the dev script: vite gets `--host 0.0.0.0 --port`, anything else (Next.js)
# gets `--hostname 0.0.0.0 --port`.
#
# Branch names may contain `/` (feature/x); the worktree directory replaces
# `/` with `-` (../feature-x) while the branch keeps its name.

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[OK]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $1"; }
log_dry()     { echo -e "${YELLOW}[DRY-RUN]${NC} $1"; }

# Defaults
SESSION_NAME="worktrees"
DRY_RUN=false
SOURCE_DIR=""
WORKTREE_NAME=""

usage() {
    cat << EOF
Usage: $(basename "$0") <name> [source-dir] [OPTIONS]

Create a git worktree with a full tmux dev environment.

ARGUMENTS:
    name                Branch name (required); also the worktree dir name
                        with '/' replaced by '-' (feature/x -> ../feature-x)
    source-dir          Source repo directory (default: pwd)

OPTIONS:
    --dry-run, -n       Preview without executing
    --help, -h          Show this help message

EXAMPLES:
    $(basename "$0") fix-auth-bug
    $(basename "$0") fix-auth-bug /home/user/my-project
    $(basename "$0") fix-auth-bug . --dry-run
EOF
    exit 0
}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -n|--dry-run)
            DRY_RUN=true
            shift
            ;;
        -h|--help)
            usage
            ;;
        -*)
            log_error "Unknown option: $1"
            usage
            ;;
        *)
            if [[ -z "$WORKTREE_NAME" ]]; then
                WORKTREE_NAME="$1"
            elif [[ -z "$SOURCE_DIR" ]]; then
                SOURCE_DIR="$1"
            else
                log_error "Unexpected argument: $1"
                usage
            fi
            shift
            ;;
    esac
done

# Validate name
if [[ -z "$WORKTREE_NAME" ]]; then
    log_error "Worktree name is required"
    usage
fi

# Resolve source directory
if [[ -z "$SOURCE_DIR" ]]; then
    SOURCE_DIR="$(pwd)"
else
    SOURCE_DIR="$(cd "$SOURCE_DIR" && pwd)"
fi

# Validate source is a git repo
if ! git -C "$SOURCE_DIR" rev-parse --is-inside-work-tree &>/dev/null; then
    log_error "$SOURCE_DIR is not a git repository"
    exit 1
fi

# Validate branch name
if ! git check-ref-format --branch "$WORKTREE_NAME" &>/dev/null; then
    log_error "'$WORKTREE_NAME' is not a valid branch name"
    exit 1
fi

# Resolve git root and worktree path (keep the worktree a sibling of the repo:
# feature/x would otherwise create a nested feature/ directory)
GIT_ROOT="$(git -C "$SOURCE_DIR" rev-parse --show-toplevel)"
REPO_PARENT="$(dirname "$GIT_ROOT")"
WORKTREE_DIR_NAME="${WORKTREE_NAME//\//-}"
WORKTREE_PATH="$REPO_PARENT/$WORKTREE_DIR_NAME"

# Check if worktree path already exists
if [[ -d "$WORKTREE_PATH" ]]; then
    log_error "Directory already exists: $WORKTREE_PATH"
    exit 1
fi

# --- Detect project configuration ---

# Detect package manager
detect_pkg_manager() {
    if [[ -f "$GIT_ROOT/pnpm-lock.yaml" ]]; then
        echo "pnpm"
    elif [[ -f "$GIT_ROOT/yarn.lock" ]]; then
        echo "yarn"
    elif [[ -f "$GIT_ROOT/package-lock.json" ]]; then
        echo "npm"
    elif [[ -f "$GIT_ROOT/package.json" ]]; then
        echo "pnpm"  # default fallback
    else
        echo ""
    fi
}

# Read the "dev" script from package.json (jq if available, sed fallback;
# both portable to macOS/BSD)
read_dev_script() {
    local pkg="$GIT_ROOT/package.json"
    [[ -f "$pkg" ]] || return 0
    if has_cmd jq; then
        jq -r '.scripts.dev // empty' "$pkg" 2>/dev/null
    else
        sed -nE 's/.*"dev"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' "$pkg" | head -1
    fi
}

# Detect base dev port from the dev script's --port/-p flag
detect_base_port() {
    local port
    port=$(printf '%s\n' "$DEV_SCRIPT" \
        | sed -nE 's/.*(--port|-p)[=[:space:]]+([0-9]+).*/\2/p' | head -1)
    echo "${port:-3000}"
}

# Find a free port starting from base
find_free_port() {
    local port="$1"
    local max_attempts=20

    for ((i = 0; i < max_attempts; i++)); do
        if ! lsof -i ":$port" &>/dev/null 2>&1 && ! ss -tlnp 2>/dev/null | grep -q ":$port "; then
            echo "$port"
            return
        fi
        ((port++))
    done

    # Fallback: return the incremented port and hope for the best
    echo "$port"
}

# Primary LAN IPv4 address (Linux / macOS), empty if unknown
lan_ip() {
    local ip=""
    if has_cmd ipconfig; then
        ip=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null)
    fi
    if [[ -z "$ip" ]] && hostname -I &>/dev/null; then
        ip=$(hostname -I 2>/dev/null | awk '{print $1}')
    fi
    echo "$ip"
}

# Detect if convex is used
has_convex() {
    [[ -d "$GIT_ROOT/convex" ]]
}

# Detect available commands
has_cmd() {
    command -v "$1" &>/dev/null
}

# cdsp is a zsh alias (not on PATH), so ask an interactive zsh. Panes run the
# login shell, so this only applies when that shell is zsh.
has_zsh_alias() {
    [[ "$(basename "${SHELL:-}")" == "zsh" ]] || return 1
    has_cmd zsh || return 1
    local to=()
    has_cmd timeout && to=(timeout 10)
    "${to[@]}" zsh -ic "whence -w $1" </dev/null &>/dev/null
}

PKG_MANAGER=$(detect_pkg_manager)
DEV_SCRIPT=$(read_dev_script)
BASE_PORT=$(detect_base_port)
FREE_PORT=$(find_free_port "$BASE_PORT")

# Build pane commands
build_dev_cmd() {
    if [[ -z "$PKG_MANAGER" ]]; then
        echo ""
        return
    fi
    local flags="--hostname 0.0.0.0 --port $FREE_PORT"  # Next.js (default)
    if [[ "$DEV_SCRIPT" =~ (^|[^[:alnum:]_-])vite([^[:alnum:]_-]|$) ]]; then
        flags="--host 0.0.0.0 --port $FREE_PORT"
    fi
    if [[ "$PKG_MANAGER" == "npm" ]]; then
        echo "npm run dev -- $flags"  # npm has no `dev` shorthand
    else
        echo "$PKG_MANAGER dev $flags"
    fi
}

build_secondary_cmd() {
    if has_convex; then
        echo "npx convex dev"
    else
        echo ""
    fi
}

build_claude_cmd() {
    if has_cmd claude && has_zsh_alias cdsp; then
        echo "cdsp"
    elif has_cmd claude; then
        echo "claude"
    else
        echo ""
    fi
}

build_lazygit_cmd() {
    if has_cmd lazygit; then
        echo "lazygit"
    else
        echo ""
    fi
}

CMD_TOP_LEFT=$(build_claude_cmd)
CMD_TOP_RIGHT=$(build_lazygit_cmd)
CMD_BOTTOM_LEFT=$(build_dev_cmd)
CMD_BOTTOM_RIGHT=$(build_secondary_cmd)

# --- Show configuration ---

echo ""
echo "Configuration:"
echo "  Source repo:    $GIT_ROOT"
echo "  Worktree path:  $WORKTREE_PATH"
echo "  Branch:         $WORKTREE_NAME"
echo "  Package manager: ${PKG_MANAGER:-none}"
echo "  Dev port:       $FREE_PORT (base: $BASE_PORT)"
echo "  Has Convex:     $(has_convex && echo 'yes' || echo 'no')"
echo ""
echo "Pane layout:"
echo "  ┌──────────────────────────┬──────────────────────────┐"
printf "  │ %-24s │ %-24s │\n" "${CMD_TOP_LEFT:-shell}" "${CMD_TOP_RIGHT:-shell}"
echo "  ├──────────────────────────┼──────────────────────────┤"
printf "  │ %-24s │ %-24s │\n" "${CMD_BOTTOM_LEFT:-shell}" "${CMD_BOTTOM_RIGHT:-shell}"
echo "  └──────────────────────────┴──────────────────────────┘"
echo ""

# --- Dry run ---

if [[ "$DRY_RUN" == true ]]; then
    log_dry "Would create worktree at $WORKTREE_PATH"
    log_dry "Would copy env files from $GIT_ROOT"
    [[ -n "$PKG_MANAGER" ]] && log_dry "Would run '$PKG_MANAGER install' in worktree"
    log_dry "Would create/add window '$WORKTREE_NAME' in tmux session '$SESSION_NAME'"
    exit 0
fi

# --- Create worktree ---

log_info "Creating git worktree..."

# Check if branch already exists
if git -C "$GIT_ROOT" show-ref --verify --quiet "refs/heads/$WORKTREE_NAME" 2>/dev/null; then
    log_warn "Branch '$WORKTREE_NAME' already exists, using it"
    git -C "$GIT_ROOT" worktree add "$WORKTREE_PATH" "$WORKTREE_NAME"
else
    git -C "$GIT_ROOT" worktree add -b "$WORKTREE_NAME" "$WORKTREE_PATH"
fi

log_success "Worktree created at $WORKTREE_PATH"

# --- Copy env files ---

log_info "Copying environment files..."

ENV_FILES=(".env.local" ".env" ".env.development.local")
COPIED=0

for env_file in "${ENV_FILES[@]}"; do
    if [[ -f "$GIT_ROOT/$env_file" ]]; then
        cp "$GIT_ROOT/$env_file" "$WORKTREE_PATH/$env_file"
        log_success "Copied $env_file"
        ((COPIED++)) || true
    fi
done

if [[ $COPIED -eq 0 ]]; then
    log_warn "No env files found to copy"
fi

# --- Install dependencies ---

if [[ -n "$PKG_MANAGER" ]]; then
    log_info "Installing dependencies with $PKG_MANAGER..."
    (cd "$WORKTREE_PATH" && $PKG_MANAGER install) || log_warn "$PKG_MANAGER install exited with warnings (non-zero), continuing..."
    log_success "Dependencies installed"
else
    log_warn "No package manager detected, skipping install"
fi

# --- Tmux setup ---

log_info "Setting up tmux environment..."

# Targets use tmux ids (@window / %pane) rather than "session:name.index",
# which breaks when the name contains '.' or ':' and depends on base-index.
if tmux has-session -t "=$SESSION_NAME" 2>/dev/null; then
    log_info "Adding window to existing session '$SESSION_NAME'"
    TMUX_IDS=$(tmux new-window -P -F '#{window_id} #{pane_id}' \
        -t "=$SESSION_NAME:" -n "$WORKTREE_NAME" -c "$WORKTREE_PATH") || TMUX_IDS=""
else
    log_info "Creating new tmux session '$SESSION_NAME'"
    TMUX_IDS=$(tmux new-session -d -P -F '#{window_id} #{pane_id}' \
        -s "$SESSION_NAME" -n "$WORKTREE_NAME" -c "$WORKTREE_PATH") || TMUX_IDS=""
fi
read -r WINDOW_ID PANE_TL <<< "$TMUX_IDS"

if [[ -z "$WINDOW_ID" || -z "$PANE_TL" ]]; then
    log_error "Failed to create tmux window (worktree is at $WORKTREE_PATH)"
    exit 1
fi

# Setup 2x2 pane layout
setup_panes() {
    local dir="$1"
    local pane_tr pane_bl pane_br

    # left | right
    pane_tr=$(tmux split-window -P -F '#{pane_id}' -t "$PANE_TL" -h -c "$dir")
    # top-left / bottom-left
    pane_bl=$(tmux split-window -P -F '#{pane_id}' -t "$PANE_TL" -v -c "$dir")
    # top-right / bottom-right
    pane_br=$(tmux split-window -P -F '#{pane_id}' -t "$pane_tr" -v -c "$dir")

    # ┌────┬────┐
    # │ TL │ TR │
    # ├────┼────┤
    # │ BL │ BR │
    # └────┴────┘
    [[ -n "$CMD_TOP_LEFT" ]]     && tmux send-keys -t "$PANE_TL" "$CMD_TOP_LEFT" Enter
    [[ -n "$CMD_BOTTOM_LEFT" ]]  && tmux send-keys -t "$pane_bl" "$CMD_BOTTOM_LEFT" Enter
    [[ -n "$CMD_TOP_RIGHT" ]]    && tmux send-keys -t "$pane_tr" "$CMD_TOP_RIGHT" Enter
    [[ -n "$CMD_BOTTOM_RIGHT" ]] && tmux send-keys -t "$pane_br" "$CMD_BOTTOM_RIGHT" Enter

    tmux select-pane -t "$PANE_TL"
}

setup_panes "$WORKTREE_PATH"

log_success "Tmux window '$WORKTREE_NAME' ready in session '$SESSION_NAME'"
echo ""
echo "  Worktree: $WORKTREE_PATH"
if [[ -n "$PKG_MANAGER" ]]; then
    echo "  Dev URL:  http://localhost:$FREE_PORT"
    LAN_IP=$(lan_ip)
    [[ -n "$LAN_IP" ]] && echo "            http://$LAN_IP:$FREE_PORT (LAN)"
fi
echo ""
echo "  Attach with: tmux attach -t $SESSION_NAME"
