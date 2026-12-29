# worktree-guard

A Cursor / Grok Build plugin that keeps repository edits inside isolated Git worktrees.

- Restores each session's previous worktree, reuses a clean available one, or creates a new one.
- Tracks ownership in Git's internal directory and requires a remote default-branch sync at least every 60 minutes.
- Blocks direct `git commit` calls from the agent. Commits require user confirmation of the files and message, and stop if syncing conflicts.

## Requirements

- A POSIX `/bin/sh` environment, Git, and standard Unix utilities.
- `rtk` is optional and is used by commit inspection to produce shorter output.

## Structure

```text
worktree-guard/
├── .cursor-plugin/plugin.json
├── rules/worktree-workflow.mdc
├── skills/worktree-commit/SKILL.md
├── hooks/hooks.json
└── scripts/
    ├── _lib.sh
    ├── ensure-worktree.sh
    ├── check-worktree.sh
    ├── cleanup-worktree-lock.sh
    └── commit-worktree.sh
```

## Install

### Local clone (recommended)

Clone into a real directory; symlinks are not supported.

```sh
mkdir -p ~/.cursor/plugins/local
git clone https://github.com/ShuKe365/worktree-guard.git ~/.cursor/plugins/local/worktree-guard
```

Run **Developer: Reload Window** from the command palette. If you previously installed this workflow manually, disable or remove its separate rule and hooks to avoid running it twice.

To update:

```sh
git -C ~/.cursor/plugins/local/worktree-guard pull --ff-only
```

Then reload the window again.

### `/add-plugin`

Alternatively, enter this in the Cursor / Grok Build chat:

```text
/add-plugin https://github.com/ShuKe365/worktree-guard
```

Plugins installed from a personal GitHub URL may remain pinned to the initial commit ([cursor/plugins#863](https://github.com/cursor/plugins/issues/863)). Use only one installation method at a time.

## Usage

Before editing repository code, run `scripts/ensure-worktree.sh` and work in the path it prints. To commit, follow `skills/worktree-commit/SKILL.md`: run `inspect`, get the user's confirmation, then run `execute`. The `check-worktree.sh` and `cleanup-worktree-lock.sh` scripts run automatically as hooks.

Run any of these with `-h` or `--help`:

```sh
./scripts/ensure-worktree.sh --help
./scripts/check-worktree.sh --help
./scripts/cleanup-worktree-lock.sh --help
./scripts/commit-worktree.sh --help
```
