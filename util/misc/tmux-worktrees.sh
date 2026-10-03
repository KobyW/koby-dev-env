#!/bin/bash
# tmux-worktrees.sh - Create tmux session with windows for each subdirectory
#
# Layout per window:
# ┌─────────────────────────┐
# │      Top pane           │
# ├───────────┬─────────────┤
# │ Bottom    │ Bottom Right│
# │ Left      │ (lazygit)   │
# └───────────┴─────────────┘

set -e

# Defaults
SESSION_NAME="worktrees"
SESSION_NAME_SET=false  # Track if user explicitly set the name
BASE_DIR="$(pwd)"
TOP_CMD=""
BOTTOM_LEFT_CMD=""
BOTTOM_RIGHT_CMD="lazygit"
DRY_RUN=false
INTERACTIVE=false
SELECT_ALL=true  # Default: select all directories

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

usage() {
    cat << EOF
Usage: $(basename "$0") [OPTIONS]

Create a tmux session with windows for each subdirectory.

OPTIONS:
    -s, --session NAME      Session name (exits if taken; without -s: defaults to
                            'worktrees' with fallback to basename of pwd)
    -d, --base-dir DIR      Base directory to scan for subdirectories (default: pwd)
    -t, --top-cmd CMD       Command to run in top pane (default: none)
    -l, --bottom-left CMD   Command to run in bottom-left pane (default: none)
    -r, --bottom-right CMD  Command to run in bottom-right pane (default: lazygit)
    -i, --interactive       Interactively select which directories to include
                            (Space to toggle, Enter to confirm)
    -a, --all               Select all directories (default behavior)
    -n, --dry-run           Show what would be done without executing
    -h, --help              Show this help message

EXAMPLES:
    $(basename "$0")
    $(basename "$0") -i                    # Interactive selection
    $(basename "$0") --top-cmd "nvim ." --bottom-left "npm run dev"
    $(basename "$0") -d ~/projects -s myprojects --dry-run
EOF
    exit 0
}

log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[OK]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_dry() {
    echo -e "${YELLOW}[DRY-RUN]${NC} $1"
}

# Interactive directory selector
# Uses terminal escape codes for a checkbox UI
# Space toggles selection, Enter confirms, q quits
interactive_select() {
    local -n items=$1      # Array of items (passed by reference)
    local -n selected=$2   # Array to store selection state (passed by reference)
    local cursor=0
    local num_items=${#items[@]}

    # Initialize all as unselected
    for ((i = 0; i < num_items; i++)); do
        selected[$i]=0
    done

    # Hide cursor and save terminal state
    tput civis
    trap 'tput cnorm; stty echo' EXIT

    # Disable echo for key reading
    stty -echo

    draw_menu() {
        # Move cursor to start and clear
        tput cup 0 0
        echo -e "${BLUE}Select directories (Space=toggle, Enter=confirm, a=all, n=none, q=quit):${NC}"
        echo ""
        for ((i = 0; i < num_items; i++)); do
            local prefix="  "
            local checkbox="[ ]"
            if [[ ${selected[$i]} -eq 1 ]]; then
                checkbox="[${GREEN}✓${NC}]"
            fi
            if [[ $i -eq $cursor ]]; then
                prefix="${YELLOW}▸${NC} "
            fi
            printf "  %b%b %s\n" "$prefix" "$checkbox" "$(basename "${items[$i]}")"
        done
        echo ""

        # Count selected
        local count=0
        for ((i = 0; i < num_items; i++)); do
            [[ ${selected[$i]} -eq 1 ]] && ((count++))
        done
        echo -e "  ${BLUE}$count of $num_items selected${NC}"
        tput el  # Clear to end of line
    }

    # Clear screen and draw initial menu
    clear
    draw_menu

    # Read keys
    while true; do
        # Read single character
        IFS= read -rsn1 key

        case "$key" in
            # Arrow keys send escape sequences
            $'\x1b')
                read -rsn2 -t 0.1 key
                case "$key" in
                    '[A') # Up arrow
                        ((cursor > 0)) && ((cursor--))
                        ;;
                    '[B') # Down arrow
                        ((cursor < num_items - 1)) && ((cursor++))
                        ;;
                esac
                ;;
            ' ') # Space - toggle selection
                if [[ ${selected[$cursor]} -eq 1 ]]; then
                    selected[$cursor]=0
                else
                    selected[$cursor]=1
                fi
                ;;
            'j') # vim down
                ((cursor < num_items - 1)) && ((cursor++))
                ;;
            'k') # vim up
                ((cursor > 0)) && ((cursor--))
                ;;
            'a') # Select all
                for ((i = 0; i < num_items; i++)); do
                    selected[$i]=1
                done
                ;;
            'n') # Select none
                for ((i = 0; i < num_items; i++)); do
                    selected[$i]=0
                done
                ;;
            'q') # Quit
                tput cnorm
                stty echo
                clear
                log_info "Selection cancelled"
                exit 0
                ;;
            '') # Enter - confirm selection
                # Check if at least one selected
                local has_selection=0
                for ((i = 0; i < num_items; i++)); do
                    [[ ${selected[$i]} -eq 1 ]] && has_selection=1 && break
                done
                if [[ $has_selection -eq 0 ]]; then
                    # Flash message
                    tput cup $((num_items + 4)) 0
                    echo -e "  ${RED}Please select at least one directory${NC}"
                    sleep 1
                else
                    break
                fi
                ;;
        esac
        draw_menu
    done

    # Restore terminal
    tput cnorm
    stty echo
    clear
}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -s|--session)
            SESSION_NAME="$2"
            SESSION_NAME_SET=true
            shift 2
            ;;
        -d|--base-dir)
            BASE_DIR="$2"
            shift 2
            ;;
        -t|--top-cmd)
            TOP_CMD="$2"
            shift 2
            ;;
        -l|--bottom-left)
            BOTTOM_LEFT_CMD="$2"
            shift 2
            ;;
        -r|--bottom-right)
            BOTTOM_RIGHT_CMD="$2"
            shift 2
            ;;
        -n|--dry-run)
            DRY_RUN=true
            shift
            ;;
        -i|--interactive)
            INTERACTIVE=true
            SELECT_ALL=false
            shift
            ;;
        -a|--all)
            SELECT_ALL=true
            INTERACTIVE=false
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            log_error "Unknown option: $1"
            usage
            ;;
    esac
done

# Resolve base directory to absolute path
BASE_DIR="$(cd "$BASE_DIR" && pwd)"

# Get list of non-hidden directories
mapfile -t DIRS < <(find "$BASE_DIR" -maxdepth 1 -mindepth 1 -type d ! -name '.*' | sort)

# Check if any directories exist
if [[ ${#DIRS[@]} -eq 0 ]]; then
    log_error "No directories found in $BASE_DIR"
    exit 1
fi

log_info "Found ${#DIRS[@]} directories in $BASE_DIR"

# Interactive selection if requested
if [[ "$INTERACTIVE" == true ]]; then
    declare -a SELECTION_STATE
    interactive_select DIRS SELECTION_STATE

    # Filter DIRS to only selected items
    declare -a SELECTED_DIRS
    for ((i = 0; i < ${#DIRS[@]}; i++)); do
        if [[ ${SELECTION_STATE[$i]} -eq 1 ]]; then
            SELECTED_DIRS+=("${DIRS[$i]}")
        fi
    done
    DIRS=("${SELECTED_DIRS[@]}")

    if [[ ${#DIRS[@]} -eq 0 ]]; then
        log_error "No directories selected"
        exit 1
    fi

    log_info "Selected ${#DIRS[@]} directories"
fi

# tmux turns '.' and ':' in session names into '_'; do it up front so the
# name we check and print matches the session that gets created
SESSION_NAME="${SESSION_NAME//[.:]/_}"

# Check if session name is taken ('=' = exact match, not prefix)
if tmux has-session -t "=$SESSION_NAME" 2>/dev/null; then
    if [[ "$SESSION_NAME_SET" == true ]]; then
        # User explicitly specified this name - exit with error
        log_error "Session '$SESSION_NAME' already exists."
        exit 1
    fi

    # Default name taken - try fallback
    FALLBACK_NAME="$(basename "$BASE_DIR")"
    FALLBACK_NAME="${FALLBACK_NAME//[.:]/_}"
    log_warn "Session '$SESSION_NAME' already exists, trying '$FALLBACK_NAME'"

    if tmux has-session -t "=$FALLBACK_NAME" 2>/dev/null; then
        log_error "Session '$FALLBACK_NAME' also exists. Please close existing sessions or use -s to specify a different name."
        exit 1
    fi
    SESSION_NAME="$FALLBACK_NAME"
fi

log_info "Session name: $SESSION_NAME"

# Show configuration
echo ""
echo "Configuration:"
echo "  Session:      $SESSION_NAME"
echo "  Base dir:     $BASE_DIR"
echo "  Top cmd:      ${TOP_CMD:-<none>}"
echo "  Bottom-left:  ${BOTTOM_LEFT_CMD:-<none>}"
echo "  Bottom-right: ${BOTTOM_RIGHT_CMD:-<none>}"
echo ""
echo "Windows to create:"
for dir in "${DIRS[@]}"; do
    echo "  - $(basename "$dir")"
done
echo ""

# Dry run - just show what would happen
if [[ "$DRY_RUN" == true ]]; then
    log_dry "Would create tmux session '$SESSION_NAME'"
    for dir in "${DIRS[@]}"; do
        dir_name="$(basename "$dir")"
        log_dry "  Window '$dir_name' in $dir"
        log_dry "    Top pane: ${TOP_CMD:-shell}"
        log_dry "    Bottom-left: ${BOTTOM_LEFT_CMD:-shell}"
        log_dry "    Bottom-right: ${BOTTOM_RIGHT_CMD:-shell}"
    done
    exit 0
fi

# Targets use tmux ids ($session / @window / %pane) instead of
# "session:name.index", which breaks on directory names containing '.' or ':'
# and depends on base-index / pane-base-index.

# Split a window's single pane into the 3-pane layout and run the commands
setup_panes() {
    local dir="$1"
    local pane_top="$2"
    local pane_bl pane_br

    # top / bottom
    pane_bl=$(tmux split-window -P -F '#{pane_id}' -t "$pane_top" -v -c "$dir")
    # bottom-left | bottom-right
    pane_br=$(tmux split-window -P -F '#{pane_id}' -t "$pane_bl" -h -c "$dir")

    if [[ -n "$TOP_CMD" ]]; then
        tmux send-keys -t "$pane_top" "$TOP_CMD" Enter
    fi

    if [[ -n "$BOTTOM_LEFT_CMD" ]]; then
        tmux send-keys -t "$pane_bl" "$BOTTOM_LEFT_CMD" Enter
    fi

    if [[ -n "$BOTTOM_RIGHT_CMD" ]]; then
        tmux send-keys -t "$pane_br" "$BOTTOM_RIGHT_CMD" Enter
    fi

    # Select top pane as active
    tmux select-pane -t "$pane_top"
}

# Create the session with first directory
FIRST_DIR="${DIRS[0]}"
FIRST_NAME="$(basename "$FIRST_DIR")"

log_info "Creating session with first window: $FIRST_NAME"
TMUX_IDS=$(tmux new-session -d -P -F '#{session_id} #{window_id} #{pane_id}' \
    -s "$SESSION_NAME" -n "$FIRST_NAME" -c "$FIRST_DIR") || TMUX_IDS=""
read -r SESSION_ID FIRST_WINDOW_ID FIRST_PANE_ID <<< "$TMUX_IDS"
if [[ -z "$FIRST_PANE_ID" ]]; then
    log_error "Failed to create tmux session '$SESSION_NAME'"
    exit 1
fi

setup_panes "$FIRST_DIR" "$FIRST_PANE_ID"
log_success "Created window: $FIRST_NAME"

# Create remaining windows
for ((i = 1; i < ${#DIRS[@]}; i++)); do
    dir="${DIRS[$i]}"
    dir_name="$(basename "$dir")"

    pane_id=$(tmux new-window -P -F '#{pane_id}' -t "$SESSION_ID:" -n "$dir_name" -c "$dir")
    setup_panes "$dir" "$pane_id"
    log_success "Created window: $dir_name"
done

# Select first window
tmux select-window -t "$FIRST_WINDOW_ID"

log_success "Session '$SESSION_NAME' created with ${#DIRS[@]} windows"
echo ""

# Prompt to attach
read -p "Attach to session? [Y/n] " -n 1 -r
echo ""

if [[ $REPLY =~ ^[Nn]$ ]]; then
    log_info "Session created in background. Attach with: tmux attach -t $SESSION_NAME"
else
    exec tmux attach -t "$SESSION_ID"
fi
