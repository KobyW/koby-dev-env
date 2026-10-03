# CLAUDE.md

Guidance for Claude Code when working in this repository.

## Project overview

<!-- What this project is, who uses it, and the main moving parts. -->
- Purpose: <one or two sentences>
- Stack: <languages, frameworks, runtime versions>
- Layout: <key directories and what lives in them>

## Commands

<!-- Exact commands, run from the repo root. Delete the ones that don't apply. -->
- Install: `<e.g. pnpm install>`
- Dev server: `<e.g. pnpm dev>`
- Build: `<e.g. pnpm build>`
- Test (all): `<e.g. pnpm test>`
- Test (single): `<e.g. pnpm test path/to/file.test.ts>`
- Lint / format: `<e.g. pnpm lint && pnpm format>`
- Type check: `<e.g. pnpm typecheck>`

Run the tests, lint and type check before calling a change done.

## Code style and conventions

- <formatting / naming conventions not enforced by tooling>
- <patterns to follow, e.g. where new modules go, error handling, logging>
- Keep changes focused; match the style of the surrounding code.
- Commits: <e.g. conventional commits `type(scope): subject`>

## Things to avoid

- <files or directories not to edit, e.g. generated code, vendored deps>
- <commands not to run, e.g. production deploys, destructive migrations>
- Never commit secrets or `.env*` files.
- Don't add new dependencies without asking.
