#!/bin/sh
set -u
unset CDPATH
export LC_ALL=C
case ${1-} in
  -h | --help)
    cat <<'EOF'
commit-worktree.sh inspect <worktree>
commit-worktree.sh execute <worktree> -m <message> [-b <branch>] [--allow-offline] (--all | -- <file>...)
Safe commit for a linked worktree. Run inspect first, show the scope and
message to the user, and run execute only after the user confirms.
inspect  prints HEAD, status, diff stat and untracked files; prefers rtk git.
execute  creates a branch when HEAD is detached, fetches origin, fast-forwards
         a clean main worktree on the default branch, stashes local changes,
         rebases onto the remote default branch, restores the stash, stages
         only the confirmed files, commits, and refreshes the session lock.
         Uses native git only. Never commits when the rebase or the stash
         restore conflicts, and never commits when fetch fails unless
         --allow-offline is given.
  -m, --message <text>  commit message (required, not empty)
  -b, --branch <name>   branch to create when HEAD is detached
                        (default wt/agent-<mmdd-HHMMSS>)
  --all                 commit every change, including untracked files
  --allow-offline       commit without the remote update when fetch fails
  -h, --help            show this help
stdout: COMMIT_DONE: <branch> <short_sha>
exit: 0 done, 11 conflict, 12 offline, 2 bad argument or not a linked
      worktree, 3 cannot finish safely
EOF
    exit 0
    ;; esac
SCRIPT_DIR=$(CDPATH= cd -P -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) || SCRIPT_DIR=.
. "$SCRIPT_DIR/_lib.sh"
fail() {
  printf '%s: %s\n' "$1" "$2" >&2
  exit "$3"; }
usage() {
  fail ERROR "$1" 2; }
SUB=${1-}
[ $# -eq 0 ] || shift
case $SUB in
  inspect | execute) ;;
  *) usage "用法：commit-worktree.sh inspect <worktree> | execute <worktree> -m <message> [-b <branch>] [--allow-offline] (--all | -- <file>...)" ;; esac
WT_ARG=${1-}
[ -n "$WT_ARG" ] || usage "缺少 worktree 路径"
shift
MSG= MSG_SET=0 BRANCH= ALL=0 OFFLINE_OK=0 FILES=0
if [ "$SUB" = inspect ]; then
  [ $# -eq 0 ] || usage "inspect 只接受一个 worktree 路径"
else
  while [ $# -gt 0 ]; do
    case $1 in
      -m | --message)
        [ $# -ge 2 ] || usage "$1 缺少提交信息"
        MSG=$2 MSG_SET=1; shift 2 ;;
      --message=*) MSG=${1#--message=} MSG_SET=1; shift ;;
      -b | --branch)
        [ $# -ge 2 ] || usage "$1 缺少分支名"
        BRANCH=$2; shift 2 ;;
      --branch=*) BRANCH=${1#--branch=}; shift ;;
      --all) ALL=1; shift ;;
      --allow-offline) OFFLINE_OK=1; shift ;;
      --) shift; break ;;
      -*) usage "未知参数：$1" ;;
      *) break ;; esac; done
  while [ $# -gt 0 ]; do
    FILES=$((FILES + 1))
    eval "F$FILES=\$1"
    shift; done
  [ "$MSG_SET" = 1 ] && [ -n "$(printf '%s' "$MSG" | tr -d '[:space:]')" ] || usage "提交信息不能为空"
  [ "$ALL" = 0 ] || [ "$FILES" = 0 ] || usage "--all 与文件列表不能同时使用"
  [ "$ALL" = 1 ] || [ "$FILES" -gt 0 ] || usage "必须明确提交范围：--all 或 -- <file>..."
fi
[ -d "$WT_ARG" ] || fail ERROR "路径不存在：$WT_ARG" 2
WT=$(git -C "$WT_ARG" rev-parse --show-toplevel 2>/dev/null) || fail ERROR "不在 Git 仓库内：$WT_ARG" 2
WT=$(real "$WT") || fail ERROR "无法解析 worktree 根目录" 2
linked "$WT" || fail ERROR "拒绝执行：$WT 不是 linked worktree。请在 ensure-worktree.sh 返回的 worktree 中提交，主工作区不能提交。" 2
WT_GD=$GD
common_dir "$WT_GD"
COMMON=$(real "$CD") || fail ERROR "无法解析 git common dir" 2
MAIN_TOP=${COMMON%/*}
rtk_git() {
  _bin=
  if [ -x /opt/homebrew/bin/rtk ]; then _bin=/opt/homebrew/bin/rtk
  else _bin=$(command -v rtk 2>/dev/null) || _bin=; fi
  [ -n "$_bin" ] || return 1
  _out=$("$_bin" git -C "$WT" "$@" 2>/dev/null) || return 1
  printf '%s\n' "$_out"; }
show() {
  if _o=$(rtk_git "$@"); then printf '%s\n' "$_o"
  else git -C "$WT" "$@" 2>/dev/null || true; fi; }
if [ "$SUB" = inspect ]; then
  if CUR_BR=$(git -C "$WT" symbolic-ref -q --short HEAD 2>/dev/null); then
    printf 'BRANCH: %s\n' "$CUR_BR"
  else
    printf 'HEAD: detached %s\n' "$(git -C "$WT" rev-parse --short HEAD 2>/dev/null)"
    printf 'BRANCH_ON_COMMIT: %s\n' "wt/agent-<mmdd-HHMMSS> (or -b <branch>)"; fi
  printf 'WORKTREE: %s\n' "$WT"
  printf '\nSTATUS:\n'; show status --short --untracked-files=all
  printf '\nDIFFSTAT (staged and unstaged):\n'; show diff --stat HEAD
  printf '\nUNTRACKED:\n'; show ls-files --others --exclude-standard
  exit 0; fi
MUTEX=$COMMON/grok-ensure.lock.d
lock_traps 3
lock_acquire 200 || fail ERROR "无法取得仓库级互斥目录：$MUTEX。请稍后重试。" 3
GD_STATE=
for _f in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG index.lock; do
  [ ! -e "$WT_GD/$_f" ] || GD_STATE=$_f; done
[ -z "$GD_STATE" ] || fail ERROR "worktree 有未完成的 Git 操作（$GD_STATE），停止提交并询问用户。" 3
i=1
while [ "$i" -le "$FILES" ]; do
  eval "_f=\$F$i"
  case $_f in /*) _abs=$_f ;; *) _abs=$WT/$_f ;; esac
  _abs=$(CDPATH= cd -P -- "$(dirname -- "$_abs")" 2>/dev/null && pwd -P)/$(basename -- "$_abs") || _abs=
  case $_abs in "$WT"/*) ;; *) fail ERROR "提交范围中的文件不在该 worktree 内：$_f" 2 ;; esac
  git -C "$WT" ls-files --error-unmatch -- "$_f" >/dev/null 2>&1 || [ -e "$WT/$_f" ] || [ -L "$WT/$_f" ] ||
    fail ERROR "提交范围中的文件不存在：$_f" 2
  i=$((i + 1)); done
REF=none
SHA=$(git -C "$WT" rev-parse HEAD 2>/dev/null || true)
SYNCED=true
if git -C "$WT" remote get-url origin >/dev/null 2>&1; then
  if ! git -C "$WT" fetch origin --prune >/dev/null 2>&1; then
    [ "$OFFLINE_OK" = 1 ] || fail OFFLINE "git fetch origin 失败，无法确认远程主分支是最新的，未提交。请告知用户；用户同意离线提交时再加 --allow-offline。" 12
    SYNCED=offline
    printf 'WARNING: OFFLINE git fetch origin 失败，按用户允许的离线方式继续提交。\n' >&2
  else
    REF=
    DEFAULT=$(git -C "$WT" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
    for CAND in "$DEFAULT" origin/main origin/master; do
      [ -n "$CAND" ] || continue
      git -C "$WT" show-ref --verify --quiet "refs/remotes/$CAND" && { REF=$CAND; break; }; done
    [ -n "$REF" ] || fail ERROR "找不到远程主分支（origin/HEAD、origin/main、origin/master 都不存在），未提交，请询问用户" 3
    SHA=$(git -C "$WT" rev-parse "$REF"); fi; fi
if ! git -C "$WT" symbolic-ref -q HEAD >/dev/null 2>&1; then
  if [ -z "$BRANCH" ]; then
    BRANCH=wt/agent-$(date +%m%d-%H%M%S)
    _n=0
    while git -C "$WT" show-ref --verify --quiet "refs/heads/$BRANCH"; do
      _n=$((_n + 1)); BRANCH=wt/agent-$(date +%m%d-%H%M%S)-$_n; done; fi
  git -C "$WT" check-ref-format --branch "$BRANCH" >/dev/null 2>&1 || fail ERROR "分支名无效：$BRANCH" 2
  git -C "$WT" switch -q -c "$BRANCH" >/dev/null 2>&1 || fail ERROR "无法创建分支：$BRANCH（可能已存在或被其他 worktree 检出）" 3; fi
if [ "$SYNCED" = true ] && [ "$REF" != none ] && [ -d "$MAIN_TOP/.git" ]; then
  LOCAL_BR=${REF#origin/}
  if [ "$(git -C "$MAIN_TOP" symbolic-ref -q --short HEAD 2>/dev/null)" = "$LOCAL_BR" ] &&
     [ -z "$(git -C "$MAIN_TOP" status --porcelain 2>/dev/null)" ]; then
    git -C "$MAIN_TOP" merge --ff-only "$REF" >/dev/null 2>&1 ||
      printf 'WARNING: 主工作区未能 fast-forward 到 %s，继续以 %s 同步 worktree。\n' "$REF" "$REF" >&2; fi; fi
STASHED=
if [ "$SYNCED" = true ] && [ "$REF" != none ]; then
  if [ -n "$(git -C "$WT" status --porcelain --untracked-files=all 2>/dev/null)" ]; then
    BEFORE=$(git -C "$WT" rev-parse -q --verify refs/stash 2>/dev/null || true)
    git -C "$WT" stash push -q -u -m grok-commit-sync >/dev/null 2>&1 || true
    AFTER=$(git -C "$WT" rev-parse -q --verify refs/stash 2>/dev/null || true)
    [ -n "$AFTER" ] && [ "$AFTER" != "$BEFORE" ] || fail ERROR "无法保存未提交改动（stash 失败），未提交，请询问用户" 3
    STASHED=$AFTER; fi
  restore() {
    [ -n "$STASHED" ] || return 0
    git -C "$WT" stash pop -q >/dev/null 2>&1 && return 0
    printf 'CONFLICT: 恢复未提交改动时发生冲突，stash 仍保留（%s），未提交。请让用户决定如何解决；禁止 git reset --hard。\n' "$STASHED" >&2
    git -C "$WT" status --short >&2 || true
    exit 11; }
  if ! git -C "$WT" rebase -q "$REF" >/dev/null 2>&1; then
    if [ -d "$WT_GD/rebase-merge" ] || [ -d "$WT_GD/rebase-apply" ]; then
      git -C "$WT" rebase --abort >/dev/null 2>&1 || true; fi
    if [ -n "$STASHED" ]; then
      git -C "$WT" stash pop -q >/dev/null 2>&1 ||
        printf 'WARNING: stash 未能自动恢复，仍保留（%s）。\n' "$STASHED" >&2; fi
    printf 'CONFLICT: 将当前分支 rebase 到 %s 时发生冲突，已中止 rebase 并恢复改动，未提交。请让用户决定如何解决；禁止 git reset --hard。\n' "$REF" >&2
    git -C "$WT" status --short >&2 || true
    exit 11; fi
  restore
  [ -z "$(git -C "$WT" diff --name-only --diff-filter=U 2>/dev/null)" ] ||
    fail CONFLICT "worktree 中存在未解决的冲突，未提交。" 11
  SHA=$(git -C "$WT" rev-parse "$REF"); fi
git -C "$WT" reset -q >/dev/null 2>&1 || true
if [ "$ALL" = 1 ]; then
  git -C "$WT" add -A >/dev/null 2>&1 || fail ERROR "git add -A 失败，未提交" 3
else
  set --
  i=1
  while [ "$i" -le "$FILES" ]; do
    eval "set -- \"\$@\" \"\$F$i\""
    i=$((i + 1)); done
  git -C "$WT" add -- "$@" >/dev/null 2>&1 || fail ERROR "git add 失败，未提交" 3; fi
git -C "$WT" diff --cached --quiet 2>/dev/null && fail ERROR "确认的提交范围内没有可提交的改动，未提交" 3
git -C "$WT" commit -q -m "$MSG" >/dev/null 2>&1 || fail ERROR "git commit 失败" 3
LOCK=$WT_GD/grok-session.lock
if [ ! -L "$LOCK" ]; then
  L_OWNER=${CURSOR_TRANSCRIPT_PATH:-manual} L_PID=
  if [ -f "$LOCK" ]; then
    slurp "$LOCK"
    jval "$SLURP" owner && [ "$JT" = string ] && L_OWNER=$JV
    jval "$SLURP" app_pid && L_PID=$JV; fi
  digits "$L_PID" || { app_pid; L_PID=$APP_PID; }
  NOW=$(date +%s)
  json_esc "$L_OWNER"; _oj=$JE
  json_esc "$REF"; _rj=$JE
  case $SYNCED in offline) _sj='"offline"' ;; *) _sj=true ;; esac
  TMP=$WT_GD/grok-session.lock.tmp.$$
  if (set -C; printf '{"owner":"%s","app_pid":%s,"heartbeat":%s,"synced":%s,"synced_at":%s,"remote_ref":"%s","remote_sha":"%s"}\n' \
      "$_oj" "$L_PID" "$NOW" "$_sj" "$NOW" "$_rj" "$SHA" >"$TMP") 2>/dev/null; then
    mv -f "$TMP" "$LOCK" 2>/dev/null || rm -f "$TMP"; fi
  TMP=; fi
lock_release
printf 'COMMIT_DONE: %s %s\n' "$(git -C "$WT" symbolic-ref -q --short HEAD)" "$(git -C "$WT" rev-parse --short HEAD)"
exit 0
