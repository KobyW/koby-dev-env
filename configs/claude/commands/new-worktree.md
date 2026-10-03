---
name: new-worktree
description: Create a git worktree with a full tmux dev environment (2x2 layout)
user_invocable: true
arguments:
  - name: args
    description: "Worktree name and optional source directory, e.g. 'fix-auth-bug' or 'fix-auth-bug /path/to/repo'"
---

# /new-worktree

Create a git worktree with a full tmux dev environment.

## Instructions

When the user invokes `/new-worktree`, run the worktree setup script.

### Parse arguments

Extract from the user's input:
- **name** (required): The branch name (first positional argument). It may contain `/` (e.g. `feature/login`); the worktree directory is a sibling of the repo with `/` replaced by `-` (`../feature-login`)
- **source-dir** (optional): The source repo directory (second positional argument, defaults to current working directory)
- **--dry-run** (optional): If user says "dry run" or "preview", add the `--dry-run` flag

### Execute

Run the script via Bash:

```bash
bash ~/.claude/scripts/new-worktree.sh <name> [source-dir] [--dry-run]
```

If the user provides `.` as the directory, resolve it to the current working directory before passing it.

### What the script sets up

- Worktree + branch (existing branch is reused), env files (`.env.local`, `.env`, `.env.development.local`) copied over, dependencies installed with the detected package manager (pnpm/yarn/npm)
- A window named after the branch in tmux session `worktrees` with a 2x2 layout — top: `cdsp` (if that zsh alias is defined, else `claude`) and `lazygit`; bottom: dev server and `npx convex dev` (if `convex/` exists). Missing tools leave a plain shell
- Dev server bound to `0.0.0.0` on the first free port from the dev script's `--port`/`-p` (default 3000): vite gets `--host 0.0.0.0 --port`, otherwise Next.js-style `--hostname 0.0.0.0 --port`

### After execution

Report back to the user:
- The worktree path that was created
- The dev URL (`http://localhost:<port>`, plus the LAN URL the script prints)
- How to attach to the tmux session (`tmux attach -t worktrees`)
- Any warnings or errors from the script

### Error handling

- If no name is provided, ask the user for one
- If the name is not a valid branch name or the worktree directory already exists, the script exits — inform the user
- If the dependency install fails, the script warns and continues — report the warning and suggest the user check the worktree manually
