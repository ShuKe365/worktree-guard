---
name: worktree-commit
description: 在 worktree 中提交代码前，先整理提交范围和提交信息并请用户确认，确认后再同步远程主分支并提交。用户要求提交代码时使用。
---

1. 运行 `commit-worktree.sh inspect <worktree>`，查看全部未提交改动。
2. 把拟定的提交范围（文件列表）、分支名（处于 detached HEAD 时）和提交信息交给用户，等待用户明确确认。
3. 用户确认后，才运行 `commit-worktree.sh execute <worktree> -m "<message>" [-b <branch>] [--all | -- <files...>]`。若输出 CONFLICT 或 OFFLINE，停止并把结果告诉用户。
