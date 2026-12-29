#!/bin/sh
set -u
export LC_ALL=C
case ${1-} in
  -h | --help)
    cat <<'EOF'
cleanup-worktree-lock.sh [-h | --help]
sessionEnd hook. Reads the hook JSON on stdin and removes this session's
lock under <main>/.git/worktrees/<name>/grok-session.lock.
Keeps the lock when reason is window_close, aborted, or error, so the
same session can reclaim its worktree after a restart.
Does nothing when CURSOR_TRANSCRIPT_PATH is unset. Always exits 0.
EOF
    exit 0
    ;; esac
case $0 in */*) SCRIPT_DIR=${0%/*} ;; *) SCRIPT_DIR=. ;; esac
. "$SCRIPT_DIR/_lib.sh"
OWNER=${CURSOR_TRANSCRIPT_PATH-}
[ -n "$OWNER" ] || exit 0
if [ ! -t 0 ]; then
  INPUT=$(cat)
  if jval "$INPUT" reason; then
    case $JV in window_close | aborted | error) exit 0 ;; esac; fi; fi
lock_traps 0
for DG in "$MANAGED_ROOT"/*/*/.git; do
  [ -f "$DG" ] || continue
  WT=${DG%/.git}
  wt_gitdir "$WT" || continue
  LOCK=$GD/grok-session.lock
  [ -f "$LOCK" ] && [ ! -L "$LOCK" ] || continue
  slurp "$LOCK" 2>/dev/null || continue
  jval "$SLURP" owner || continue
  [ "$JV" = "$OWNER" ] || continue
  common_dir "$GD"
  MUTEX=$CD/grok-ensure.lock.d
  if ! lock_acquire 20; then
    lock_release
    continue; fi
  if [ -f "$LOCK" ] && [ ! -L "$LOCK" ]; then
    slurp "$LOCK" 2>/dev/null || SLURP=
    jval "$SLURP" owner && [ "$JV" = "$OWNER" ] && rm -f "$LOCK" 2>/dev/null; fi
  lock_release; done
exit 0
