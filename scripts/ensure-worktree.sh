#!/bin/sh
set -u
unset CDPATH
export LC_ALL=C
case ${1-} in
  -h | --help)
    cat <<'EOF'
ensure-worktree.sh [--takeover <worktree> | --force-new] [<repo-or-worktree>]
Prepare a worktree for this session: reclaim own, reuse clean, or create one
under ~/.grok/build-desktop/worktrees/<repo>/, then sync the remote default
branch when the last sync is older than 60 minutes.
  --takeover <worktree>  take over a stale worktree, keeping its changes
  --force-new            skip reuse and leftover prompts, create a new worktree
  -h, --help             show this help
stdout: WORKTREE_READY: <path>
exit: 0 ready, 10 dirty leftover needs a user decision, 11 sync conflict,
      2 bad argument or not a repository, 3 cannot finish safely
EOF
    exit 0
    ;; esac
SCRIPT_DIR=$(CDPATH= cd -P -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) || SCRIPT_DIR=.
. "$SCRIPT_DIR/_lib.sh"
OWNER=${CURSOR_TRANSCRIPT_PATH:-manual}
app_pid
SELF=$(real "$(dirname -- "$0")")/${0##*/}
case $0 in /* | */*) ;; *) SELF=$SCRIPT_DIR/${0##*/} ;; esac
fail() {
  printf 'ERROR: %s\n' "$2" >&2
  exit "$1"; }
usage() {
  fail 2 "用法：ensure-worktree.sh [--takeover <worktree路径> | --force-new] [仓库或worktree路径]"; }
TAKEOVER=
FORCE_NEW=0
PATH_ARG=
while [ $# -gt 0 ]; do
  case $1 in
    --takeover)
      [ $# -ge 2 ] || usage
      TAKEOVER=$2
      shift 2
      ;;
    --takeover=*) TAKEOVER=${1#--takeover=}; shift ;;
    --force-new) FORCE_NEW=1; shift ;;
    --) shift; break ;;
    -*) usage ;;
    *)
      [ -z "$PATH_ARG" ] || usage
      PATH_ARG=$1
      shift
      ;; esac; done
if [ $# -gt 0 ]; then
  [ -z "$PATH_ARG" ] && [ $# -eq 1 ] || usage
  PATH_ARG=$1; fi
[ -z "$TAKEOVER" ] || [ "$FORCE_NEW" = 0 ] || usage
[ -n "$PATH_ARG" ] || PATH_ARG=$PWD
[ -d "$PATH_ARG" ] || PATH_ARG=${PATH_ARG%/*}
[ -d "$PATH_ARG" ] || fail 2 "路径不存在：$PATH_ARG"
TOP=$(git -C "$PATH_ARG" rev-parse --show-toplevel 2>/dev/null) || fail 2 "不在 Git 仓库内：$PATH_ARG"
TOP=$(real "$TOP") || fail 2 "无法解析仓库根目录"
COMMON=$(git -C "$TOP" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || fail 2 "无法读取 git common dir"
COMMON=$(real "$COMMON") || fail 2 "无法解析 git common dir"
MAIN_ROOT=${COMMON%/*}
REPO=${MAIN_ROOT##*/}
[ "$REPO" != .git ] || REPO=$(basename -- "$MAIN_ROOT")
MANAGED=$MANAGED_ROOT/$REPO
GITDIR=$(git -C "$TOP" rev-parse --path-format=absolute --git-dir 2>/dev/null)
GITDIR=$(real "$GITDIR")
CUR_LINKED=
[ "$GITDIR" = "$COMMON" ] || CUR_LINKED=$TOP
same_repo() {
  _sr=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  _sr=$(real "$_sr") || return 1
  [ "$_sr" = "$COMMON" ]; }
lock_state() {
  LS=none
  L_OWNER=
  linked "$1" || { LS=active; return; }
  _lf=$GD/grok-session.lock
  [ -e "$_lf" ] || [ -L "$_lf" ] || return 0
  [ ! -L "$_lf" ] || { LS=stale; return; }
  slurp "$_lf"
  jval "$SLURP" owner && L_OWNER=$JV
  if [ -n "$L_OWNER" ] && [ "$L_OWNER" = "$OWNER" ] && [ "$OWNER" != manual ]; then
    LS=own
    return; fi
  jval "$SLURP" app_pid && _pid=$JV || _pid=
  jval "$SLURP" heartbeat && _hb=$JV || _hb=
  if pid_alive "$_pid" && is_epoch "$_hb"; then
    _age=$(($(date +%s) - _hb))
    if [ "$_age" -ge 0 ] && [ "$_age" -le "$LEASE_TTL" ]; then
      if [ "$OWNER" = manual ] && [ "$L_OWNER" = manual ]; then LS=own; else LS=active; fi
      return; fi; fi
  LS=stale; }
dirty() {
  _st=$(git -C "$1" status --porcelain --untracked-files=all 2>/dev/null) || return 0
  [ -n "$_st" ]; }
busy_git() {
  _gd=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 0
  for _f in index.lock rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
    [ ! -e "$_gd/$_f" ] || return 0; done
  return 1; }
wt_locked() {
  git -C "$1" worktree list --porcelain 2>/dev/null | awk -v p="$1" '
    /^worktree / { cur = substr($0, 10); next }
    $0 == "locked" || /^locked / { if (cur == p) found = 1 }
    END { exit found ? 0 : 1 }'; }
list_candidates() {
  CANDS=
  [ -z "$CUR_LINKED" ] || CANDS=$CUR_LINKED
  for _c in "$MANAGED"/*; do
    [ -d "$_c" ] || continue
    linked "$_c" || continue
    _c=$(real "$_c") || continue
    [ "$_c" != "$CUR_LINKED" ] || continue
    CANDS=${CANDS:+$CANDS$NL}$_c; done; }
each() {
  _rest=$CANDS; }
next_cand() {
  [ -n "$_rest" ] || return 1
  case $_rest in
    *"$NL"*) ONE=${_rest%%"$NL"*}; _rest=${_rest#*"$NL"} ;;
    *) ONE=$_rest; _rest= ;; esac; }
MUTEX=$COMMON/grok-ensure.lock.d
lock_traps 3
fresh_sync() {
  jval "$1" synced || return 1
  case $JT/$JV in token/true | string/offline) ;; *) return 1 ;; esac
  jval "$1" synced_at && is_epoch "$JV" || return 1
  _age=$(($(date +%s) - JV))
  [ "$_age" -ge 0 ] && [ "$_age" -le "$SYNC_TTL" ]; }
write_lock() {
  [ -n "$HELD" ] || return 1
  line1 "$HELD/pid" || true
  [ "$L1" = "$$" ] || return 1
  wt_gitdir "$1" || return 1
  [ ! -L "$GD/grok-session.lock" ] || return 1
  TMP=$GD/grok-session.lock.tmp.$$
  case $2 in
    offline) _sj='"offline"' ;;
    true) _sj=true ;;
    *) _sj=false ;; esac
  json_esc "$OWNER"; _oj=$JE
  json_esc "$4"; _rj=$JE
  (set -C; printf '{"owner":"%s","app_pid":%s,"heartbeat":%s,"synced":%s,"synced_at":%s,"remote_ref":"%s","remote_sha":"%s"}\n' \
    "$_oj" "$APP_PID" "$(date +%s)" "$_sj" "$3" "$_rj" "$5" >"$TMP") 2>/dev/null || { rm -f "$TMP"; return 1; }
  mv -f "$TMP" "$GD/grok-session.lock" || { rm -f "$TMP"; return 1; }
  TMP=; }
KEEP_SYNC=0
claim() {
  wt_gitdir "$1" || return 1
  for _old in "$GD"/grok-session.lock.tmp.*; do
    [ ! -e "$_old" ] && [ ! -L "$_old" ] || rm -f "$_old" 2>/dev/null; done
  _ks=false; _ka=0; _kr=; _kh=
  if [ "$KEEP_SYNC" = 1 ] && [ -f "$GD/grok-session.lock" ]; then
    slurp "$GD/grok-session.lock"
    if fresh_sync "$SLURP"; then
      jval "$SLURP" synced; _ks=$JV
      jval "$SLURP" synced_at; _ka=$JV
      jval "$SLURP" remote_ref && _kr=$JV
      jval "$SLURP" remote_sha && _kh=$JV; fi; fi
  write_lock "$1" "$_ks" "$_ka" "$_kr" "$_kh"; }
conflict() {
  write_lock "$SW" false 0 "$REF" "$SHA" || true
  printf 'ACTION_REQUIRED: SYNC_CONFLICT\nworktree: %s\nremote: %s\n' "$SW" "$REF" >&2
  git -C "$SW" status --short >&2 || true
  [ -z "$1" ] || printf '%s\n' "$1" >&2
  printf '%s\n' "$2" >&2
  exit 11; }
sync_worktree() {
  SW=$1
  wt_gitdir "$SW" || fail 3 "无法读取 worktree 的 Git 内部目录：$SW"
  if [ -f "$GD/grok-session.lock" ]; then
    slurp "$GD/grok-session.lock"
    fresh_sync "$SLURP" && return 0; fi
  REF=none
  SHA=$(git -C "$SW" rev-parse HEAD 2>/dev/null || true)
  RESULT=true
  if git -C "$SW" remote get-url origin >/dev/null 2>&1; then
    if ! git -C "$SW" fetch origin --prune >/dev/null 2>&1; then
      RESULT=offline
      printf 'WARNING: OFFLINE git fetch origin 失败，本次按离线处理，基于本地版本继续。请告知用户。\n' >&2
    else
      REF=
      DEFAULT=$(git -C "$SW" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
      for CAND in "$DEFAULT" origin/main origin/master; do
        [ -n "$CAND" ] || continue
        git -C "$SW" show-ref --verify --quiet "refs/remotes/$CAND" && { REF=$CAND; break; }; done
      if [ -z "$REF" ]; then
        write_lock "$SW" false 0 none "$SHA" || true
        fail 3 "找不到远程主分支（origin/HEAD、origin/main、origin/master 都不存在），请询问用户"; fi
      SHA=$(git -C "$SW" rev-parse "$REF")
      BEHIND=$(git -C "$SW" rev-list --count "HEAD..$REF" 2>/dev/null || echo 0)
      if [ "${BEHIND:-0}" -gt 0 ]; then
        STASHED=
        if dirty "$SW"; then
          BEFORE=$(git -C "$SW" rev-parse -q --verify refs/stash 2>/dev/null || true)
          git -C "$SW" stash push -u -m grok-worktree-sync >/dev/null 2>&1 || true
          AFTER=$(git -C "$SW" rev-parse -q --verify refs/stash 2>/dev/null || true)
          if [ -z "$AFTER" ] || [ "$AFTER" = "$BEFORE" ]; then
            write_lock "$SW" false 0 "$REF" "$SHA" || true
            fail 3 "无法保存未提交改动（stash 失败），停止并询问用户"; fi
          STASHED=$AFTER; fi
        OK=1
        if git -C "$SW" merge-base --is-ancestor HEAD "$SHA"; then
          if git -C "$SW" symbolic-ref -q HEAD >/dev/null 2>&1; then
            git -C "$SW" merge --ff-only "$SHA" >/dev/null 2>&1 || OK=0
          else
            git -C "$SW" checkout -q --detach "$SHA" >/dev/null 2>&1 || OK=0; fi
        else
          git -C "$SW" merge --no-edit "$SHA" >/dev/null 2>&1 || OK=0; fi
        [ "$OK" = 1 ] || conflict "$STASHED" "同步 $REF 时发生冲突。请让用户决定如何解决；禁止 git reset --hard。"
        if [ -n "$STASHED" ]; then
          git -C "$SW" stash pop --index >/dev/null 2>&1 || git -C "$SW" stash pop >/dev/null 2>&1 ||
            conflict "stash kept: $STASHED" "恢复未提交改动时发生冲突，stash 仍保留。请让用户决定如何解决；禁止 git reset --hard。"; fi; fi; fi; fi
  write_lock "$SW" "$RESULT" "$(date +%s)" "$REF" "$SHA" || fail 3 "无法写入 worktree 的 Git 内部锁：$SW"; }
finish() {
  sync_worktree "$1"
  lock_release
  printf 'WORKTREE_READY: %s\n' "$1"
  exit 0; }
acquire_or_die() {
  lock_acquire 200 || fail 3 "无法取得仓库级互斥目录：$MUTEX。请稍后重试。"; }
acquire_or_die
if [ -n "$TAKEOVER" ]; then
  [ -d "$TAKEOVER" ] || fail 2 "接管目标不存在：$TAKEOVER"
  TW=$(git -C "$TAKEOVER" rev-parse --show-toplevel 2>/dev/null) || fail 2 "接管目标不在 Git 仓库内：$TAKEOVER"
  TW=$(real "$TW")
  linked "$TW" || fail 2 "接管目标不是 linked worktree：$TW"
  same_repo "$TW" || fail 2 "接管目标不属于仓库 $REPO：$TW"
  lock_state "$TW"
  [ "$LS" != active ] || fail 3 "接管目标正被另一个活跃会话占用：$TW"
  [ "$LS" != own ] || KEEP_SYNC=1
  claim "$TW" || fail 3 "无法写入锁文件：$TW"
  finish "$TW"; fi
list_candidates
OWN=
if [ -n "$CUR_LINKED" ]; then
  lock_state "$CUR_LINKED"
  [ "$LS" != own ] || OWN=$CUR_LINKED; fi
if [ -z "$OWN" ]; then
  each
  while next_cand; do
    lock_state "$ONE"
    [ "$LS" != own ] || { OWN=$ONE; break; }; done; fi
if [ -n "$OWN" ]; then
  lock_state "$OWN"
  [ "$LS" = own ] || fail 3 "认领期间锁归属发生变化，请重试：$OWN"
  KEEP_SYNC=1
  claim "$OWN" || fail 3 "无法写入锁文件：$OWN"
  finish "$OWN"; fi
if [ -n "$CUR_LINKED" ] && [ "$FORCE_NEW" = 0 ]; then
  lock_state "$CUR_LINKED"
  if [ "$LS" = none ] && ! busy_git "$CUR_LINKED"; then
    claim "$CUR_LINKED" || fail 3 "无法写入锁文件：$CUR_LINKED"
    finish "$CUR_LINKED"; fi; fi
if [ "$FORCE_NEW" = 0 ]; then
  DIRTY_LIST=
  each
  while next_cand; do
    lock_state "$ONE"
    case $LS in active | own) continue ;; esac
    busy_git "$ONE" && continue
    dirty "$ONE" || continue
    DIRTY_LIST=$DIRTY_LIST$ONE$NL; done
  if [ -n "$DIRTY_LIST" ]; then
    printf 'ACTION_REQUIRED: DIRTY_LEFTOVER\n'
    printf '发现上次退出或过期会话留下的未提交改动。请把下面的摘要交给用户决定：接管其中一个，或新建干净的 worktree。\n'
    _rest=$DIRTY_LIST
    while next_cand; do
      printf '\nworktree: %s\n' "$ONE"
      git -C "$ONE" status --short 2>/dev/null | head -n 40 | sed 's/^/  /'
      printf 'takeover: /bin/sh "%s" --takeover "%s" "%s"\n' "$SELF" "$ONE" "$TOP"; done
    printf '\nnew: /bin/sh "%s" --force-new "%s"\n' "$SELF" "$TOP"
    exit 10; fi
  each
  while next_cand; do
    lock_state "$ONE"
    case $LS in active | own) continue ;; esac
    dirty "$ONE" && continue
    busy_git "$ONE" && continue
    wt_locked "$ONE" && continue
    claim "$ONE" || continue
    finish "$ONE"; done; fi
mkdir -p "$MANAGED" || fail 3 "无法创建目录：$MANAGED"
NEW=$MANAGED/agent-$(date +%m%d-%H%M%S)-$$
git -C "$MAIN_ROOT" worktree add -q --detach "$NEW" HEAD >/dev/null 2>&1 || fail 3 "git worktree add 失败：$NEW"
NEW=$(real "$NEW")
claim "$NEW" || fail 3 "无法写入锁文件：$NEW"
finish "$NEW"
