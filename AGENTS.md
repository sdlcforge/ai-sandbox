# AGENTS.md

Developer and AI agent onboarding notes for ai-sandbox. For architecture and build conventions, see [CLAUDE.md](./CLAUDE.md) and [docs/architecture.md](./docs/architecture.md).

## Package management

Use `bun` for package management. Run `bun i` to install dependencies. This provides `@liquid-labs/bash-rollup`, needed by `make build` and therefore by `make test.unit`.

In git worktrees (each has its own `node_modules`), run `bun i` in the worktree before running `make build` or `make test*` commands.

Do not use npm or yarn.

## Test commands

Run `make lint` and `make test.unit` as separate invocations.

For targeted test runs, use the form:
```bash
shellspec <file> --example '*pattern*'
```

Note: `-e` is shellspec's `--env` option, not an example filter.
