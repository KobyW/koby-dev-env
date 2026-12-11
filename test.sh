#!/usr/bin/env bash
#
# Test deploy.yml end to end in a disposable Docker container.
#
#   1. Build a minimal SSH target image (Dockerfile) from --image.
#   2. Snapshot this working tree (uncommitted changes included, gitignored
#      files such as creds/ excluded) and copy it to ~/koby-dev-env in the
#      container, so the playbook deploys exactly what is on disk and skips
#      its GitHub clone. ansible-playbook runs from the same snapshot.
#   3. Run the playbook over SSH (like a remote deploy) and require success.
#   4. Run it again and require changed=0 (idempotence), apart from the
#      explicitly allow-listed tasks below.
#   5. Run it a third time with --check --diff and require failed=0 and
#      changed=0, so dry-run mode stays working.
#   6. Assert the resulting environment inside the container.
#
# Prints a PASS/FAIL summary and exits non-zero on any failure. The container
# and image are removed afterwards unless -i/--interactive or --keep is given.
#
# Originally based on https://dev.to/pencillr/test-ansible-playbooks-using-docker-ci0

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./test.sh [OPTIONS] [-- ANSIBLE-PLAYBOOK ARGS...]

Options:
  --image IMAGE       Base image (default: ubuntu:24.04), e.g. debian:trixie
  --light             Only run the light tag (same as --tags light)
  --tags TAGS         Passed to ansible-playbook (default: full run incl. heavy)
  --skip-tags TAGS    Passed to ansible-playbook
  --repo-dir PATH     Copy the repo here in the container and pass
                      -e repo_dir=PATH (default: ~/koby-dev-env)
  --no-idempotence    Skip the second playbook run
  --no-nvim-plugins   Only check that init.lua loads; skip the lazy.nvim
                      plugin install and treesitter parser build
  -i, --interactive   Offer a shell in the container, then ask before cleanup
  --keep              Keep the container and image (prints how to remove them)
  -v, -vv, -vvv       Ansible verbosity
  -h, --help          Show this help

Environment:
  DOCKER   docker command to use (default: docker), e.g. DOCKER="sudo docker"

Examples:
  ./test.sh                                   # ubuntu:24.04, everything
  ./test.sh --image debian:trixie --light
  DOCKER="sudo docker" ./test.sh -i --tags zsh,tmux
EOF
}

# Tasks allowed to report "changed" on the idempotence run. Keep this empty
# unless a task is inherently non-idempotent; list exact task names.
IDEMPOTENCE_ALLOW=()

IMAGE="ubuntu:24.04"
TAGS=""
SKIP_TAGS=""
REPO_DIR=""
INTERACTIVE=0
KEEP=0
IDEMPOTENCE=1
NVIM_PLUGINS=1
VERBOSITY=()
EXTRA_ARGS=()

need_arg() {
    [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || { echo "Option $1 requires an argument (see --help)" >&2; exit 2; }
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --image)            need_arg "$@"; IMAGE="$2"; shift 2 ;;
        --light)            TAGS="light"; shift ;;
        --tags)             need_arg "$@"; TAGS="$2"; shift 2 ;;
        --skip-tags)        need_arg "$@"; SKIP_TAGS="$2"; shift 2 ;;
        --repo-dir)         need_arg "$@"; REPO_DIR="$2"; shift 2 ;;
        --no-idempotence)   IDEMPOTENCE=0; shift ;;
        --no-nvim-plugins)  NVIM_PLUGINS=0; shift ;;
        -i|--interactive)   INTERACTIVE=1; shift ;;
        --keep)             KEEP=1; shift ;;
        -v|-vv|-vvv|-vvvv)  VERBOSITY=("$1"); shift ;;
        -h|--help)          usage; exit 0 ;;
        --)                 shift; EXTRA_ARGS=("$@"); break ;;
        *)                  echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
    esac
done

read -r -a DOCKER_CMD <<< "${DOCKER:-docker}"
docker_() { "${DOCKER_CMD[@]}" "$@"; }

for cmd in ansible-playbook ssh ssh-keygen git tar; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "Missing required command: $cmd" >&2; exit 2; }
done
docker_ version >/dev/null 2>&1 || {
    echo "Cannot talk to Docker with '${DOCKER_CMD[*]}' (try DOCKER=\"sudo docker\")" >&2
    exit 2
}

base_dir="$(dirname "$(readlink -f "$0")")"
TEST_USER="devtest"
TEST_HOME="/home/${TEST_USER}"
REPO_DIR="${REPO_DIR:-${TEST_HOME}/koby-dev-env}"
identifier="$(tr -dc 'a-z0-9' < /dev/urandom | head -c 6)" || true
NAME="koby-dev-env-test-${identifier}"
IMAGE_TAG="koby-dev-env-test:$(tr -c 'a-zA-Z0-9_.\n-' '-' <<< "${IMAGE}")-${identifier}"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/${NAME}.XXXXXX")"

# Snapshot the working tree once: tracked files as they are on disk plus
# untracked, non-ignored files (so creds/, hosts/ and the machine-specific
# zshrc stay out), with the modes a git clone would give. The controller runs
# the playbook from this snapshot and the container gets the same copy, so
# editing the repo while a test runs cannot skew it.
SNAPSHOT="${TEMP_DIR}/repo"
mkdir -p "${SNAPSHOT}"
if git -C "${base_dir}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "${base_dir}" ls-files -z --cached --others --exclude-standard \
        | while IFS= read -r -d '' f; do
              [[ -e "${base_dir}/${f}" || -L "${base_dir}/${f}" ]] && printf '%s\0' "${f}"
          done \
        | sort -zu \
        | tar -C "${base_dir}" --null --no-recursion -T - -cf - \
        | tar -C "${SNAPSHOT}" -xf -
else
    tar -C "${base_dir}" --exclude=.git --exclude=creds --exclude=hosts \
        --exclude=inventory.ini --exclude=env/zsh-machine-specific.zshrc -cf - . \
        | tar -C "${SNAPSHOT}" -xf -
fi

# Pinned versions the assertions compare against
pinned() { sed -n "s/^ *$1: *\"\{0,1\}\([^\"]*\)\"\{0,1\} *\$/\1/p" "${SNAPSHOT}/deploy.yml" | head -n1; }
NEOVIM_VERSION="$(pinned neovim_version)"
TREE_SITTER_VERSION="$(pinned tree_sitter_version)"
LAZYGIT_VERSION="$(pinned lazygit_version)"

# Which parts of the playbook the selected tags run (drives the assertions)
tag_selected() {  # tag_selected <tag>: would tasks tagged <tag> run?
    local t=",${TAGS// /},"
    local s=",${SKIP_TAGS// /},"
    [[ "$s" == *",$1,"* ]] && return 1
    [[ -z "${TAGS}" || "$t" == *",all,"* || "$t" == *",$1,"* ]]
}

RESULTS=()   # "PASS|FAIL|WARN<TAB>description"
record() { RESULTS+=("$1"$'\t'"$2"); }

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

cleanup() {
    local status=$?
    trap - EXIT INT TERM
    print_summary || status=1

    local remove=1
    if [[ ${KEEP} -eq 1 ]]; then
        remove=0
    elif [[ ${INTERACTIVE} -eq 1 ]] && docker_ inspect "${NAME}" >/dev/null 2>&1; then
        local answer=""
        read -r -p "Open a shell in the container (${NAME})? [y/N] " answer || true
        if [[ "${answer}" == [yY]* ]]; then
            docker_ exec -it -u "${TEST_USER}" -w "${TEST_HOME}" "${NAME}" /bin/zsh -l \
                || docker_ exec -it -u "${TEST_USER}" -w "${TEST_HOME}" "${NAME}" /bin/bash -l || true
        fi
        read -r -p "Remove the container and image? [Y/n] " answer || true
        [[ "${answer}" == [nN]* ]] && remove=0
    fi

    if [[ ${remove} -eq 1 ]]; then
        docker_ rm --force "${NAME}" >/dev/null 2>&1 || true
        docker_ image rm --force "${IMAGE_TAG}" >/dev/null 2>&1 || true
        rm -rf "${TEMP_DIR}"
    else
        echo "Kept container ${NAME} (image ${IMAGE_TAG}, files in ${TEMP_DIR})."
        echo "  enter:   ${DOCKER_CMD[*]} exec -it -u ${TEST_USER} ${NAME} zsh -l"
        echo "  remove:  ${DOCKER_CMD[*]} rm -f ${NAME} && ${DOCKER_CMD[*]} image rm ${IMAGE_TAG} && rm -rf ${TEMP_DIR}"
    fi
    exit "${status}"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

print_summary() {
    local line kind desc failed=0
    [[ ${#RESULTS[@]} -gt 0 ]] || return 0
    printf '\n\033[1m==== Summary: %s (tags: %s%s) ====\033[0m\n' \
        "${IMAGE}" "${TAGS:-all}" "${SKIP_TAGS:+, skip: ${SKIP_TAGS}}"
    for line in "${RESULTS[@]}"; do
        kind="${line%%$'\t'*}"
        desc="${line#*$'\t'}"
        case "${kind}" in
            PASS) printf '  \033[32mPASS\033[0m  %s\n' "${desc}" ;;
            WARN) printf '  \033[33mWARN\033[0m  %s\n' "${desc}" ;;
            *)    printf '  \033[31mFAIL\033[0m  %s\n' "${desc}"; failed=$((failed + 1)) ;;
        esac
    done
    if [[ ${failed} -eq 0 ]]; then
        printf '\033[1;32mRESULT: PASS\033[0m\n'
    else
        printf '\033[1;31mRESULT: FAIL (%d failed)\033[0m\n' "${failed}"
        return 1
    fi
}

# ---------------------------------------------------------------------------
# Container
# ---------------------------------------------------------------------------
log "Building ${IMAGE_TAG} from ${IMAGE}"
ssh-keygen -q -t ed25519 -N "" -C "koby-dev-env-test" -f "${TEMP_DIR}/id_ed25519"
cp "${TEMP_DIR}/id_ed25519.pub" "${TEMP_DIR}/authorized_keys"
if ! docker_ build --pull --force-rm \
        --build-arg "BASE_IMAGE=${IMAGE}" \
        --build-arg "TEST_USER=${TEST_USER}" \
        --tag "${IMAGE_TAG}" \
        --file "${SNAPSHOT}/Dockerfile" \
        "${TEMP_DIR}" >"${TEMP_DIR}/build.log" 2>&1; then
    cat "${TEMP_DIR}/build.log" >&2
    record FAIL "docker build of the test image (${IMAGE})"
    exit 1
fi

log "Starting ${NAME}"
# Port 0 on the host side: Docker picks a free port.
docker_ run -d --name "${NAME}" --hostname "${NAME}" -p 127.0.0.1::22 "${IMAGE_TAG}" >/dev/null
SSH_PORT="$(docker_ port "${NAME}" 22/tcp | sed -n 's/^127\.0\.0\.1:\([0-9]*\)$/\1/p' | head -n1)"
[[ -n "${SSH_PORT}" ]] || { echo "Could not determine the mapped SSH port" >&2; exit 1; }
echo "sshd on 127.0.0.1:${SSH_PORT}"

log "Copying the working tree snapshot to ${REPO_DIR}"
docker_ exec -u "${TEST_USER}" "${NAME}" mkdir -p "${REPO_DIR}"
tar -C "${SNAPSHOT}" --mode='a+rX,go-w' -cf - . \
    | docker_ exec -i -u "${TEST_USER}" "${NAME}" tar -C "${REPO_DIR}" -xf -

# ---------------------------------------------------------------------------
# Ansible
# ---------------------------------------------------------------------------
INVENTORY="${TEMP_DIR}/inventory.ini"
cat > "${INVENTORY}" <<EOF
[test]
koby-dev-env-test ansible_host=127.0.0.1 ansible_port=${SSH_PORT} ansible_connection=ssh ansible_user=${TEST_USER} ansible_ssh_private_key_file=${TEMP_DIR}/id_ed25519 ansible_ssh_common_args='-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR'
EOF

export ANSIBLE_CONFIG="${SNAPSHOT}/ansible.cfg"
export ANSIBLE_HOST_KEY_CHECKING=False
export ANSIBLE_RETRY_FILES_ENABLED=False
export ANSIBLE_NOCOLOR=1   # output is parsed below

log "Waiting for SSH"
for _ in $(seq 1 30); do
    if ansible -i "${INVENTORY}" all -m ansible.builtin.command \
            -a "cat /etc/koby-dev-env-test" </dev/null >"${TEMP_DIR}/ping.log" 2>&1; then
        break
    fi
    sleep 1
done
# Safety net: never run the playbook unless the target is the test container.
if ! grep -q "disposable test container" "${TEMP_DIR}/ping.log"; then
    cat "${TEMP_DIR}/ping.log" >&2
    echo "Target is not reachable or is not the test container; refusing to deploy." >&2
    record FAIL "SSH to the test container"
    exit 1
fi

PLAYBOOK_ARGS=(-i "${INVENTORY}" "${VERBOSITY[@]}")
[[ -n "${TAGS}" ]] && PLAYBOOK_ARGS+=(--tags "${TAGS}")
[[ -n "${SKIP_TAGS}" ]] && PLAYBOOK_ARGS+=(--skip-tags "${SKIP_TAGS}")
[[ "${REPO_DIR}" != "${TEST_HOME}/koby-dev-env" ]] && PLAYBOOK_ARGS+=(-e "repo_dir=${REPO_DIR}")
PLAYBOOK_ARGS+=("${EXTRA_ARGS[@]}" "${SNAPSHOT}/deploy.yml")

run_playbook() {  # run_playbook <logfile> [extra ansible-playbook args...]
    local logfile="$1"
    shift
    local rc=0
    ansible-playbook "$@" "${PLAYBOOK_ARGS[@]}" </dev/null 2>&1 | tee "$logfile" || rc=$?
    return "${rc}"
}

failed_tasks() {  # failed_tasks <logfile>: names of tasks that failed (not ignored)
    awk '/^TASK \[/ { t = $0; sub(/^TASK \[/, "", t); sub(/\] \**$/, "", t) }
         pending != "" { if ($0 !~ /^\.\.\.ignoring$/) print pending; pending = "" }
         /^fatal: \[/ { pending = t }
         END { if (pending != "") print pending }' "$1" | sort -u
}

recap() {  # recap <logfile> <field>
    sed -n "s/^koby-dev-env-test *:.* $2=\([0-9]*\).*/\1/p" "$1" | tail -n1
}

log "Run 1: ansible-playbook $(printf '%q ' "${PLAYBOOK_ARGS[@]}")"
if run_playbook "${TEMP_DIR}/run1.log"; then
    record PASS "run 1 succeeded (changed=$(recap "${TEMP_DIR}/run1.log" changed), ignored=$(recap "${TEMP_DIR}/run1.log" ignored))"
else
    record FAIL "run 1 failed (see the task output above)"
    while IFS= read -r t; do [[ -n "${t}" ]] && record FAIL "  failed task: ${t}"; done <<< "$(failed_tasks "${TEMP_DIR}/run1.log")"
    exit 1
fi
ignored_tasks="$(awk '/^TASK \[/ { t = $0; sub(/^TASK \[/, "", t); sub(/\] \**$/, "", t) }
                      /^\.\.\.ignoring$/ { print t }' "${TEMP_DIR}/run1.log" | sort -u)"
if [[ -n "${ignored_tasks}" ]]; then
    while IFS= read -r t; do record WARN "run 1: best-effort task failed (ignored): ${t}"; done <<< "${ignored_tasks}"
fi

if [[ ${IDEMPOTENCE} -eq 1 ]]; then
    log "Run 2 (idempotence)"
    if ! run_playbook "${TEMP_DIR}/run2.log"; then
        record FAIL "run 2 failed"
        while IFS= read -r t; do [[ -n "${t}" ]] && record FAIL "  failed task: ${t}"; done <<< "$(failed_tasks "${TEMP_DIR}/run2.log")"
        exit 1
    fi
    changed_tasks="$(awk '/^(TASK|RUNNING HANDLER) \[/ { t = $0; sub(/^[A-Z ]* \[/, "", t); sub(/\] \**$/, "", t) }
                         /^changed: \[/ { print t }' "${TEMP_DIR}/run2.log" | sort -u)"
    unexpected=()
    allowed=()
    if [[ -n "${changed_tasks}" ]]; then
        while IFS= read -r t; do
            if printf '%s\n' "${IDEMPOTENCE_ALLOW[@]}" | grep -Fxq -- "${t}"; then
                allowed+=("${t}")
            else
                unexpected+=("${t}")
            fi
        done <<< "${changed_tasks}"
    fi
    run2_changed="$(recap "${TEMP_DIR}/run2.log" changed)"
    if [[ ${#unexpected[@]} -eq 0 ]]; then
        record PASS "run 2 idempotent (changed=${run2_changed}${allowed:+, allow-listed: ${allowed[*]}})"
    else
        record FAIL "run 2 not idempotent (changed=${run2_changed}):"
        for t in "${unexpected[@]}"; do record FAIL "  changed on run 2: ${t}"; done
    fi

    log "Run 3 (--check --diff)"
    if ! run_playbook "${TEMP_DIR}/run3.log" --check --diff; then
        record FAIL "run 3 (--check --diff) failed"
        while IFS= read -r t; do [[ -n "${t}" ]] && record FAIL "  failed task: ${t}"; done <<< "$(failed_tasks "${TEMP_DIR}/run3.log")"
        exit 1
    fi
    changed_tasks="$(awk '/^(TASK|RUNNING HANDLER) \[/ { t = $0; sub(/^[A-Z ]* \[/, "", t); sub(/\] \**$/, "", t) }
                         /^changed: \[/ { print t }' "${TEMP_DIR}/run3.log" | sort -u)"
    unexpected=()
    allowed=()
    if [[ -n "${changed_tasks}" ]]; then
        while IFS= read -r t; do
            if printf '%s\n' "${IDEMPOTENCE_ALLOW[@]}" | grep -Fxq -- "${t}"; then
                allowed+=("${t}")
            else
                unexpected+=("${t}")
            fi
        done <<< "${changed_tasks}"
    fi
    run3_changed="$(recap "${TEMP_DIR}/run3.log" changed)"
    if [[ ${#unexpected[@]} -eq 0 ]]; then
        record PASS "run 3 (--check --diff) clean (changed=${run3_changed}${allowed:+, allow-listed: ${allowed[*]}})"
    else
        record FAIL "run 3 (--check --diff) reported unexpected changes (changed=${run3_changed}):"
        for t in "${unexpected[@]}"; do record FAIL "  changed on run 3: ${t}"; done
    fi
fi

# ---------------------------------------------------------------------------
# Assertions (run as the test user inside the container)
# ---------------------------------------------------------------------------
if ! tag_selected light; then
    record WARN "assertions skipped: they need the light tag (selected: ${TAGS})"
    exit 0
fi
HEAVY=0
tag_selected heavy && HEAVY=1

log "Checking the deployed environment"
# The script prints "PASS|FAIL|WARN<TAB>description" lines plus indented detail.
read -r -d '' ASSERTIONS <<'ASSERT_EOF' || true
set -u
cd "$HOME"
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:/usr/local/bin:$PATH"
export TERM=xterm-256color LANG=C.UTF-8

result() { printf '%s\t%s\n' "$1" "$2"; }
detail() { [ -n "$1" ] && printf '%s\n' "$1" | head -n 25 | sed 's/^/      | /'; return 0; }
check() {  # check <description> <command...>
    local desc="$1" out
    shift
    if out="$("$@" 2>&1)"; then
        result PASS "$desc"
    else
        result FAIL "$desc"
        detail "$out"
    fi
}
warn_check() {  # like check, but a failure is only a warning (best-effort tools)
    local desc="$1" out
    shift
    if out="$("$@" 2>&1)"; then result PASS "$desc"; else result WARN "$desc"; detail "$out"; fi
}
links_to() {  # links_to <link> <expected target>
    [ -L "$1" ] || { echo "$1 is not a symlink"; ls -ld "$1" 2>&1; return 1; }
    [ "$(readlink "$1")" = "$2" ] || { echo "$1 -> $(readlink "$1"), expected $2"; return 1; }
    [ -e "$1" ] || { echo "$1 is dangling"; return 1; }
}
has() { command -v "$1"; }
quiet() {  # quiet <command...>: exit 0 and print nothing at all
    local out rc=0
    out="$("$@" 2>&1)" || rc=$?
    [ "$rc" -eq 0 ] && [ -z "$out" ] && return 0
    echo "exit $rc"; printf '%s\n' "$out"; return 1
}
version_contains() {  # version_contains <expected> <command...>
    local want="$1" out
    shift
    out="$("$@" 2>&1)" || { printf '%s\n' "$out"; return 1; }
    printf '%s\n' "$out" | grep -Fq -- "$want" || { echo "wanted $want, got:"; printf '%s\n' "$out" | head -n3; return 1; }
}

# --- links ---------------------------------------------------------------
check "~/.zshrc -> repo"          links_to "$HOME/.zshrc"       "$REPO_DIR/configs/zshrc"
check "~/.p10k.zsh -> repo"       links_to "$HOME/.p10k.zsh"    "$REPO_DIR/configs/p10k.zsh"
check "~/.tmux.conf -> repo"      links_to "$HOME/.tmux.conf"   "$REPO_DIR/configs/tmux.conf"
check "~/.config/nvim -> repo"    links_to "$HOME/.config/nvim" "$REPO_DIR/configs/nvim"
claude_cmds() {
    local f n=0
    for f in "$REPO_DIR"/configs/claude/commands/*.md; do
        links_to "$HOME/.claude/commands/${f##*/}" "$f" || return 1
        n=$((n + 1))
    done
    [ "$n" -gt 0 ] || { echo "no commands in the repo"; return 1; }
}
check "~/.claude/commands/*.md linked" claude_cmds
check "~/.claude/scripts/new-worktree.sh linked" \
    links_to "$HOME/.claude/scripts/new-worktree.sh" "$REPO_DIR/configs/claude/scripts/new-worktree.sh"
check "~/.claude/statusline-command.sh linked" \
    links_to "$HOME/.claude/statusline-command.sh" "$REPO_DIR/configs/claude/statusline-command.sh"
check "~/.claude/settings.json has the fragment's statusLine" \
    jq -e '.statusLine.command | test("statusline-command.sh")' "$HOME/.claude/settings.json"
no_dangling() { local l; l="$(find "$HOME/.claude" -xtype l)"; [ -z "$l" ] || { echo "$l"; return 1; }; }
check "no dangling links in ~/.claude" no_dangling

# --- shell -----------------------------------------------------------------
login_shell() { local s; s="$(getent passwd "$USER" | cut -d: -f7)"; echo "$s"; case "$s" in */zsh) ;; *) return 1 ;; esac; }
check "login shell is zsh" login_shell
check "zsh -i -c exit loads ~/.zshrc silently" quiet zsh -i -c exit
zsh_tools() { zsh -i -c 'for c in nvim zoxide fd tree-sitter lazygit; do whence -p $c >/dev/null || { echo "not on PATH in zsh: $c"; exit 1; }; done'; }
check "interactive zsh finds nvim/zoxide/fd/tree-sitter/lazygit" zsh_tools
zsh_repo() {
    # ~/.zshrc locates the repo through its own symlink and sources util/ssh
    zsh -i -c '[[ "$KOBY_DEV_ENV" == "$REPO_DIR" ]] || { echo "KOBY_DEV_ENV=$KOBY_DEV_ENV"; exit 1; }
               whence -w sendsshkeys >/dev/null || { echo "util/ssh helpers not sourced"; exit 1; }'
}
check "zshrc finds repo_dir and sources its helpers" zsh_repo

# --- tools -----------------------------------------------------------------
for c in git curl jq fd rg zoxide fzf tmux zsh xclip wget; do
    check "command: $c" has "$c"
done
bat_any() { has bat || has batcat; }
check "command: bat or batcat" bat_any
fd_works() { fd --version; }
check "fd runs" fd_works
check "nvim version $NEOVIM_VERSION"           version_contains "NVIM $NEOVIM_VERSION" nvim --version
check "tree-sitter version $TREE_SITTER_VERSION" version_contains "tree-sitter $TREE_SITTER_VERSION" tree-sitter --version
check "lazygit version $LAZYGIT_VERSION"       version_contains "version=$LAZYGIT_VERSION," lazygit --version
warn_check "pfetch (best-effort)"     has pfetch
warn_check "lazydocker (best-effort)" has lazydocker

# --- tmux --------------------------------------------------------------------
tmux_ok() {  # tmux_ok [socket]: start a server with ~/.tmux.conf, then re-source it
    # A detached new-session does not report config errors, but an explicit
    # source-file does (non-zero exit plus the message), so check both.
    local sock="${1:-kdetest}" out rc=0
    tmux -L "$sock" -f "$HOME/.tmux.conf" new-session -d -s t || return 1
    out="$(tmux -L "$sock" source-file "$HOME/.tmux.conf" 2>&1)" || rc=1
    [ -z "$out" ] || { printf '%s\n' "$out"; rc=1; }
    tmux -L "$sock" kill-server || rc=1
    return $rc
}
check "tmux starts and sources ~/.tmux.conf without errors" tmux_ok
tpm_plugins() {
    # tpm talks to the default tmux socket
    local rc=0
    tmux -f "$HOME/.tmux.conf" new-session -d -s tpm || return 1
    "$HOME/.tmux/plugins/tpm/bin/install_plugins" || rc=1
    tmux kill-server
    [ $rc -eq 0 ] || return 1
    git -C "$HOME/.tmux/plugins/tmux" describe --tags --exact-match || return 1
    tmux_ok default   # reload with catppuccin present
}
check "tpm installs plugins; catppuccin pinned; config loads with them" tpm_plugins

# --- neovim ------------------------------------------------------------------
nvim_clean() {  # nvim_clean <args...>: exit 0 and no error output
    local out rc=0
    out="$(timeout 900 nvim --headless "$@" 2>&1)" || rc=$?
    # nvim errors start a line ("Error detected while processing", "E5113:");
    # lazy.nvim progress lines (git subjects may say "error") do not.
    if [ "$rc" -ne 0 ] || printf '%s\n' "$out" | grep -Eq '^(Error|E[0-9]+:)|stack traceback'; then
        echo "exit $rc"; printf '%s\n' "$out" | tail -n 40; return 1
    fi
}
if [ "$NVIM_PLUGINS" = 1 ]; then
    check "nvim: lazy.nvim installs plugins (Lazy! restore)" nvim_clean "+Lazy! restore" +qa
    check "nvim --headless +qa starts cleanly" nvim_clean +qa
    ts_parser() {
        nvim_clean "+lua local ok = require('nvim-treesitter').install({ 'bash', 'python' }):wait(600000); if not ok then vim.cmd('cquit 1') end" +qa || return 1
        local p
        for p in bash python; do
            [ -f "$HOME/.local/share/nvim/site/parser/$p.so" ] || { echo "missing parser $p.so"; return 1; }
        done
    }
    check "nvim-treesitter builds parsers with the tree-sitter CLI" ts_parser
else
    # Offline: compile every Lua file of the config without running it.
    nvim_syntax() {
        nvim_clean -u NONE "+lua for _, f in ipairs(vim.fn.globpath(vim.fn.expand('~/.config/nvim'), '**/*.lua', false, true)) do local ok, err = loadfile(f); if not ok then io.stderr:write(err .. '\\n'); vim.cmd('cquit 1') end end" +qa
    }
    check "nvim config Lua files compile (plugins not installed)" nvim_syntax
fi

# --- heavy -------------------------------------------------------------------
if [ "$HEAVY" = 1 ]; then
    in_docker_group() { id -nG "$USER" | tr ' ' '\n' | grep -qx docker || { id "$USER"; return 1; }; }
    check "user is in the docker group" in_docker_group
    check "command: docker"           has docker
    check "docker compose v2"         docker compose version
    check "command: npm"              has npm
    check "cargo"                     cargo --version
fi
ASSERT_EOF

# Copy the script in first: commands it runs must not read it from stdin.
docker_ exec -i -u "${TEST_USER}" "${NAME}" sh -c 'cat > /tmp/koby-dev-env-assert.sh' <<< "${ASSERTIONS}"
assert_out="$(docker_ exec -u "${TEST_USER}" -w "${TEST_HOME}" \
    -e HOME="${TEST_HOME}" -e USER="${TEST_USER}" \
    -e REPO_DIR="${REPO_DIR}" -e HEAVY="${HEAVY}" -e NVIM_PLUGINS="${NVIM_PLUGINS}" \
    -e NEOVIM_VERSION="${NEOVIM_VERSION}" -e TREE_SITTER_VERSION="${TREE_SITTER_VERSION}" \
    -e LAZYGIT_VERSION="${LAZYGIT_VERSION}" \
    "${NAME}" bash /tmp/koby-dev-env-assert.sh </dev/null 2>&1)" || true
printf '%s\n' "${assert_out}"
saw_result=0
while IFS= read -r line; do
    case "${line}" in
        PASS$'\t'*|FAIL$'\t'*|WARN$'\t'*) record "${line%%$'\t'*}" "${line#*$'\t'}"; saw_result=1 ;;
    esac
done <<< "${assert_out}"
[[ ${saw_result} -eq 1 ]] || record FAIL "assertion script produced no results"

# Exit status comes from the summary in cleanup()
