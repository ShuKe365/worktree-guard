#!/bin/sh
set -u
unset CDPATH
export LC_ALL=C
case ${1-} in
  -h | --help)
    cat <<'EOF'
check-worktree.sh [-h | --help]
preToolUse gate. Reads the hook JSON on stdin and prints
{"permission":"allow"} or {"permission":"deny",...}.
Allows writes inside a linked worktree whose lock belongs to this session
and whose sync is true or offline and at most 60 minutes old, and writes
outside any repository. Denies the main working tree, other sessions,
stale sync, symlinks into the main tree, and any write whose target
cannot be determined. Refreshes this session's heartbeat at most every 60s.
The allow path starts no git or python process.
For Shell, denies a direct git commit (also via rtk, git -C, sh -c,
or chained commands) and points to commit-worktree.sh; allows
commit-worktree.sh itself and every other command.
EOF
    exit 0
    ;; esac
case $0 in */*) SCRIPT_DIR=${0%/*} ;; *) SCRIPT_DIR=. ;; esac
SCRIPT_DIR=$(CDPATH= cd -P -- "$SCRIPT_DIR" 2>/dev/null && pwd -P) || SCRIPT_DIR=.
. "$SCRIPT_DIR/_lib.sh"
if [ -n "${CURSOR_PLUGIN_ROOT-}" ] && [ -d "$CURSOR_PLUGIN_ROOT/scripts" ]; then
  ENSURE=$(CDPATH= cd -P -- "$CURSOR_PLUGIN_ROOT/scripts" && pwd -P)/ensure-worktree.sh
else
  ENSURE=$SCRIPT_DIR/ensure-worktree.sh; fi
CUR_OWNER=${CURSOR_TRANSCRIPT_PATH-}
allow() { printf '{"permission":"allow"}\n'; exit 0; }
deny() {
  json_esc "$1"
  printf '{"permission":"deny","user_message":"Worktree 门禁：%s","agent_message":"%s"}\n' "$JE" "$JE"
  exit 0; }
add_to() {
  ADDED=$1
  case $2 in *"$NL"* | *"$CR"*) deny "目标路径包含换行符，已拒绝写入。" ;; esac
  [ -n "$2" ] || return 0
  if [ -z "$ADDED" ]; then ADDED=$2; return; fi
  case $NL$ADDED$NL in *"$NL$2$NL"*) ;; *) ADDED=$ADDED$NL$2 ;; esac; }
PATHS=
PATCH_PATHS=
PATCH_BAD=0
patch_add() { add_to "$PATCH_PATHS" "$1"; PATCH_PATHS=$ADDED; }
parse_patch_value() {
  case $1 in
    *'*** Update File: '* | *'*** Add File: '* | *'*** Delete File: '* | *'+++ b/'* | *'+++ /dev/null'* | *'rename from '*) ;;
    *) return 0 ;; esac
  decode "$1"
  [ "$BAD" = 0 ] || PATCH_BAD=1
  _pp=$DEC
  _minus=
  while :; do
    case $_pp in
      *"$NL"*) _line=${_pp%%"$NL"*}; _pp=${_pp#*"$NL"}; _more=1 ;;
      *) _line=$_pp; _more=0 ;; esac
    _line=${_line%"$CR"}
    case $_line in
      '*** Update File: '*) patch_add "${_line#'*** Update File: '}" ;;
      '*** Add File: '*) patch_add "${_line#'*** Add File: '}" ;;
      '*** Delete File: '*) patch_add "${_line#'*** Delete File: '}" ;;
      '*** Move to: '*) patch_add "${_line#'*** Move to: '}" ;;
      '--- a/'*) _minus=${_line#'--- a/'}; _minus=${_minus%%"$TAB"*} ;;
      '+++ b/'*)
        _plus=${_line#'+++ b/'}; _plus=${_plus%%"$TAB"*}
        [ -z "$_minus" ] || [ "$_minus" = "$_plus" ] || patch_add "$_minus"
        patch_add "$_plus"
        _minus=
        ;;
      '+++ /dev/null'*) [ -z "$_minus" ] || patch_add "$_minus"; _minus= ;;
      'rename from '*) patch_add "${_line#'rename from '}" ;;
      'rename to '*) patch_add "${_line#'rename to '}" ;; esac
    [ "$_more" = 1 ] || break; done; }
INPUT=$(cat)
[ -n "$INPUT" ] || deny "Hook 输入为空，无法确定写入目标，已拒绝写入。"
if [ "${#INPUT}" -gt 4096 ]; then
  INPUT=$(printf '%s\n' "$INPUT" | awk '
    function odd(s,   n,c) {
      n=length(s); c=0
      while (n>0 && substr(s,n,1)=="\\") { c++; n-- }
      return c%2
    }
    function keep(k,v) {
      if (k=="file_path" || k=="path" || k=="target_notebook" || k=="target_file" ||
          k=="filePath" || k=="cwd" || k=="working_directory" || k=="workdir" ||
          k=="tool_name" || k=="workspace_roots" || k=="command") return 1
      if (index(v,"*** ") || index(v,"+++ ") || index(v,"rename from ") || index(v,"rename to ")) return 1
      return 0
    }
    { data=data $0 " " }
    END {
      qt=sprintf("%c",34)
      cnt=split(data,p,qt)
      out=p[1]; k=1; key=""
      while (k<cnt) {
        content=p[++k]
        closed=1
        while (odd(content)) {
          if (k>=cnt) { closed=0; break }
          content=content qt p[++k]
        }
        if (!closed) { out=out qt content; break }
        after=(k<cnt ? p[k+1] : "")
        if (after ~ /^[[:space:]]*:/) { key=content; out=out qt content qt }
        else if (keep(key,content)) out=out qt content qt
        else out=out qt qt
        if (k<cnt) out=out p[k+1]
        k++
      }
      printf "%s",out
    }
  ') || deny "无法解析 Hook 输入，已拒绝写入。"; fi
if jval "$INPUT" tool_name && [ "$JV" = Shell ]; then
  CMD=
  jval "$INPUT" command && [ "$JT" = string ] && CMD=$JV
  RS=$(printf '\001')
  CS=$(printf '\002')
  BT=$(printf '\140')
  TOKENS=
  CUR=
  INWORD=0
  flush_word() {
    [ "$INWORD" = 1 ] || return 0
    TOKENS=$TOKENS$CUR$RS
    CUR=
    INWORD=0; }
  QMODE=
  REST=$CMD
  while [ -n "$REST" ]; do
    _r=${REST#?}
    _c=${REST%"$_r"}
    REST=$_r
    case $QMODE in
      "'")
        case $_c in "'") QMODE= ;; *) CUR=$CUR$_c ;; esac
        continue ;;
      '"')
        case $_c in
          '"') QMODE= ;;
          "$BS")
            _r=${REST#?}
            _n=${REST%"$_r"}
            case $_n in
              '"' | "$BS" | '$' | "$BT" | "$NL") CUR=$CUR$_n; REST=$_r ;;
              *) CUR=$CUR$_c ;; esac ;;
          *) CUR=$CUR$_c ;; esac
        continue ;; esac
    case $_c in
      "$BS")
        _r=${REST#?}
        _n=${REST%"$_r"}
        if [ "$_n" = "$NL" ]; then REST=$_r
        elif [ -n "$REST" ]; then CUR=$CUR$_n; REST=$_r; INWORD=1
        else INWORD=1; fi ;;
      "'" | '"') QMODE=$_c; INWORD=1 ;;
      ' ' | "$TAB" | "$CR") flush_word ;;
      ';' | '&' | '|' | '(' | ')' | "$BT" | "$NL") flush_word; TOKENS=$TOKENS$CS$RS ;;
      '<' | '>')
        flush_word
        case $REST in '&'*) REST=${REST#?} ;; esac ;;
      *) CUR=$CUR$_c; INWORD=1 ;; esac; done
  flush_word
  TOKENS=$TOKENS$CS
  GIT_COMMIT=0
  scan_cmd() {
    _t=$1$CS
    _pos=0
    _kind=
    _skip=0
    _cflag=0
    while :; do
      case $_t in "" | "$CS") break ;; esac
      case $_t in
        *"$RS"*) _w=${_t%%"$RS"*}; _t=${_t#*"$RS"} ;;
        *) _w=$_t; _t= ;; esac
      if [ "$_w" = "$CS" ]; then
        _pos=0; _kind=; _skip=0; _cflag=0
        continue; fi
      [ -n "$_w" ] || continue
      if [ "$_skip" = 1 ]; then _skip=0; continue; fi
      if [ "$_cflag" = 1 ]; then
        _cflag=0
        _sub=$_w$CS
        _out=
        while [ -n "$_sub" ]; do
          _q=${_sub#?}; _ch=${_sub%"$_q"}; _sub=$_q
          case $_ch in
            " " | "$TAB" | "$NL" | "$CR") _out=$_out$RS ;;
            ";" | "&" | "|" | "(" | ")" | "$BT") _out=$_out$CS$RS ;;
            *) _out=$_out$_ch ;; esac; done
        scan_cmd "$_out"
        continue; fi
      _b=${_w##*/}
      if [ "$_pos" = 0 ]; then
        case $_w in
          *=*)
            _v=${_w%%=*}
            case $_v in '' | *[!A-Za-z0-9_]* | [0-9]*) ;; *) continue ;; esac ;; esac
        case $_b in
          env) _kind=env; continue ;;
          command | builtin | exec | nohup | time | sudo | doas) continue ;;
          rtk) _kind=rtk; continue ;;
          git) _kind=git; _pos=1; continue ;;
          sh | bash | dash | zsh | ksh) _kind=sh; _pos=1; continue ;;
          eval) _kind=eval; _pos=1; continue ;;
          *) _pos=1; continue ;; esac; fi
      case $_kind in
        env)
          case $_w in -* | *=*) continue ;; esac
          _kind=
          _pos=0
          _t=$_w$RS$_t
          continue ;;
        rtk)
          case $_w in -*) continue ;; esac
          if [ "$_b" = git ]; then _kind=git; else _kind=; fi
          continue ;;
        git)
          case $_w in
            -C | -c | --git-dir | --work-tree | --namespace | --config-env | --super-prefix | --attr-source) _skip=1; continue ;;
            -*) continue ;;
            commit) GIT_COMMIT=1; _kind= ;;
            *) _kind= ;; esac
          continue ;;
        sh)
          case $_w in
            --) continue ;;
            -*c*) _cflag=1; continue ;;
            -*) continue ;;
            *) _kind= ;; esac
          continue ;;
        eval)
          scan_cmd "$_w"
          continue ;; esac
    done; }
  scan_cmd "$TOKENS"
  if [ "$GIT_COMMIT" = 1 ]; then
    if [ -n "${CURSOR_PLUGIN_ROOT-}" ] && [ -d "$CURSOR_PLUGIN_ROOT/scripts" ]; then
      COMMIT=$(CDPATH= cd -P -- "$CURSOR_PLUGIN_ROOT/scripts" && pwd -P)/commit-worktree.sh
    else
      COMMIT=$SCRIPT_DIR/commit-worktree.sh; fi
    deny "已拦截直接执行 git commit。请先运行：/bin/sh \"$COMMIT\" inspect <worktree> ，把提交范围和提交信息交给用户确认；确认后再运行：/bin/sh \"$COMMIT\" execute <worktree> -m \"<message>\" -- <files> 。"
  fi
  allow
fi
REST=$INPUT
STACK=
CWD=
TOOL_CWD=
WS_ROOT=
TOOL_NAME=
ROOT_KEY=
EXPECT=
PENDING_KEY=
while :; do
  case $REST in
    *\"*) SEG=${REST%%\"*}; REST=${REST#*\"}; HAVE_STR=1 ;;
    *) SEG=$REST; REST=; HAVE_STR=0 ;; esac
  while [ -n "$SEG" ]; do
    _sg=${SEG#?}
    _sc=${SEG%"$_sg"}
    SEG=$_sg
    case $_sc in
      '{' | '[')
        _kind=o
        case $STACK in ?) case $EXPECT in tool) _kind=T ;; ws) _kind=W ;; esac ;; esac
        STACK=$STACK$_kind
        EXPECT=
        PENDING_KEY=
        ;;
      '}' | ']') STACK=${STACK%?}; PENDING_KEY= ;; esac; done
  [ "$HAVE_STR" = 1 ] || break
  take_string || deny "Hook 输入不是有效 JSON，已拒绝写入。"
  skip_ws
  case $STACK in *T*) IN_TOOL=1 ;; *) IN_TOOL=0 ;; esac
  case $REST in
    :*)
      REST=${REST#?}
      decode "$STR"
      PENDING_KEY=$DEC
      case $STACK in
        ?)
          ROOT_KEY=$DEC
          case $ROOT_KEY in
            tool_input) EXPECT=tool ;;
            workspace_roots) EXPECT=ws ;;
            *) EXPECT= ;; esac
          ;; esac
      continue
      ;; esac
  case $STACK in
    ?)
      case $ROOT_KEY in
        cwd) decode "$STR"; CWD=$DEC ;;
        tool_name) decode "$STR"; TOOL_NAME=$DEC ;;
        tool_input) parse_patch_value "$STR"; EXPECT= ;; esac
      ;;
    W) [ -n "$WS_ROOT" ] || { decode "$STR"; WS_ROOT=$DEC; } ;; esac
  if [ "$IN_TOOL" = 1 ]; then
    case $PENDING_KEY in
      file_path | path | target_notebook | target_file | filePath)
        decode "$STR"
        [ "$BAD" = 0 ] || deny "目标路径包含无法解析的转义，已拒绝写入。"
        add_to "$PATHS" "$DEC"; PATHS=$ADDED
        ;;
      cwd | working_directory | workdir) [ -n "$TOOL_CWD" ] || { decode "$STR"; TOOL_CWD=$DEC; } ;;
      *) parse_patch_value "$STR" ;; esac; fi; done
case $TOOL_NAME in ApplyPatch | apply_patch | applyPatch | Apply_Patch) USE_PATCH=1 ;; *) USE_PATCH=0 ;; esac
[ -n "$PATHS" ] || USE_PATCH=1
if [ "$USE_PATCH" = 1 ]; then
  [ "$PATCH_BAD" = 0 ] || deny "补丁包含无法解析的转义，已拒绝写入。"
  _merge=$PATCH_PATHS
  while [ -n "$_merge" ]; do
    case $_merge in
      *"$NL"*) _one=${_merge%%"$NL"*}; _merge=${_merge#*"$NL"} ;;
      *) _one=$_merge; _merge= ;; esac
    add_to "$PATHS" "$_one"; PATHS=$ADDED; done; fi
[ -n "$PATHS" ] || deny "无法从写文件请求中提取任何目标路径，已默认拒绝。请提供明确的文件路径，或在补丁中写明目标文件。"
BASE_DIR=$CWD
[ -n "$BASE_DIR" ] || BASE_DIR=$TOOL_CWD
[ -n "$BASE_DIR" ] || BASE_DIR=$WS_ROOT
[ -n "$BASE_DIR" ] || BASE_DIR=${CURSOR_PROJECT_DIR-}
resolve_dir() {
  RD=$1
  _suffix=
  while [ ! -d "$RD" ]; do
    [ ! -L "$RD" ] || deny "目标路径经过失效的目录软链接：$RD，已拒绝写入。"
    _name=${RD##*/}
    RD=${RD%/*}
    [ -n "$RD" ] || RD=/
    case $_name in
      ..) deny "目标路径包含无法确定的 ..，已拒绝写入：$1" ;;
      . | '') ;;
      *) _suffix=/$_name$_suffix ;; esac; done
  RD=$(CDPATH= cd -P -- "$RD" 2>/dev/null && pwd -P) || deny "无法解析目标目录，已拒绝写入：$1"
  [ "$RD" != / ] || RD=
  RD=$RD$_suffix
  [ -n "$RD" ] || RD=/; }
split_target() {
  while [ "$TARGET" != / ]; do
    case $TARGET in */) TARGET=${TARGET%/} ;; *) break ;; esac; done
  BASE=${TARGET##*/}
  PARENT=${TARGET%/*}
  [ -n "$PARENT" ] || PARENT=/; }
deny_main() {
  _hint=
  if [ -n "$CUR_OWNER" ] && [ "$CUR_OWNER" != manual ] && [ -d "$2/.git" ]; then
    for _dg in "$MANAGED_ROOT"/*/*/.git; do
      [ -f "$_dg" ] || continue
      _dw=${_dg%/.git}
      wt_gitdir "$_dw" || continue
      _dl=$GD/grok-session.lock
      [ -f "$_dl" ] && [ ! -L "$_dl" ] || continue
      slurp "$_dl"
      jval "$SLURP" owner || continue
      [ "$JT" = string ] && [ "$JV" = "$CUR_OWNER" ] || continue
      common_dir "$GD"
      _dc=$(CDPATH= cd -P -- "$CD" 2>/dev/null && pwd -P) || continue
      [ "$_dc" = "$2/.git" ] || continue
      _hint=" 当前会话已有 worktree：$_dw 。运行上述命令会自动认领它，请继续在该 worktree 中编辑。"
      break; done; fi
  deny "已拦截：目标文件 $1 位于主工作区 $2，主工作区禁止直接编辑。请在 Shell 中运行：/bin/sh \"$ENSURE\" \"$2\" 。${_hint}脚本会输出可用的 worktree 路径；若提示 ACTION_REQUIRED，把摘要交给用户决定。拿到路径后在该路径下重试。"
}
deny_sync() {
  deny "已拦截：worktree $1 的同步状态无效：$2。请在 Shell 中运行：/bin/sh \"$ENSURE\" \"$1\" 。脚本会完成远程主分支同步并更新锁；若提示 ACTION_REQUIRED，把摘要交给用户决定。完成后重试。"
}
load_lock() {
  L_OWNER=; L_OWNER_T=; L_PID=; L_HB=; L_SYNC=; L_SYNC_T=; L_AT=; L_AT_T=
  jval "$LOCK_CONTENT" owner && { L_OWNER=$JV; L_OWNER_T=$JT; }
  jval "$LOCK_CONTENT" app_pid && L_PID=$JV
  jval "$LOCK_CONTENT" heartbeat && L_HB=$JV
  jval "$LOCK_CONTENT" synced && { L_SYNC=$JV; L_SYNC_T=$JT; }
  jval "$LOCK_CONTENT" synced_at && { L_AT=$JV; L_AT_T=$JT; }
  return 0; }
other_active() {
  pid_alive "$L_PID" || return 1
  is_epoch "$L_HB" || return 1
  _ha=$((NOW - L_HB))
  [ "$_ha" -ge 0 ] && [ "$_ha" -le "$LEASE_TTL" ]; }
NOW=$(date +%s)
REFRESH=
check_lock() {
  wt_gitdir "$1" || deny "无法读取 worktree 的 Git 内部目录，已拒绝写入：$1"
  _lf=$GD/grok-session.lock
  [ ! -L "$_lf" ] || deny "锁文件是软链接，已拒绝写入：$_lf"
  [ -f "$_lf" ] || deny_sync "$1" "缺少 grok-session.lock（尚未完成远程同步检查）"
  slurp "$_lf"
  LOCK_CONTENT=$SLURP
  load_lock
  if [ -n "$CUR_OWNER" ] && [ "$L_OWNER" != "$CUR_OWNER" ]; then
    other_active && deny "该 worktree 正被另一个会话占用：$1。请在 Shell 中运行：/bin/sh \"$ENSURE\" \"$1\" ，使用它返回的其他 worktree。"
    deny "该 worktree 的锁属于另一个已结束或过期的会话：$1。请在 Shell 中运行：/bin/sh \"$ENSURE\" \"$1\" 。若提示 ACTION_REQUIRED: DIRTY_LEFTOVER，把摘要交给用户决定是否接管。"
  fi
  [ "$L_SYNC_T/$L_SYNC" = token/true ] || [ "$L_SYNC_T/$L_SYNC" = string/offline ] ||
    deny_sync "$1" "grok-session.lock 中 synced 不是 true 或 offline"
  [ "$L_AT_T" = token ] && is_epoch "$L_AT" || deny_sync "$1" "grok-session.lock 缺少有效 synced_at 时间戳"
  _age=$((NOW - L_AT))
  [ "$_age" -ge 0 ] || deny_sync "$1" "synced_at 是未来时间，同步记录无效"
  [ "$_age" -le "$SYNC_TTL" ] || deny_sync "$1" "距离上次远程同步检查已超过 60 分钟（${_age}s）"
  if [ "$L_OWNER_T" = string ] && [ "$L_OWNER" = "${CUR_OWNER:-manual}" ]; then
    _need=1
    if is_epoch "$L_HB" && [ $((NOW - L_HB)) -lt 60 ] && [ "$L_HB" -le "$NOW" ]; then _need=0; fi
    [ "$_need" = 0 ] || { add_to "$REFRESH" "$1"; REFRESH=$ADDED; }; fi; }
check_target() {
  TARGET=$1
  case $TARGET in
    '~/'*) TARGET=$HOME/${TARGET#'~/'} ;;
    /*) ;;
    *)
      [ -n "$BASE_DIR" ] || deny "相对路径 $TARGET 缺少 cwd 或 workspace_roots，无法确定实际位置，已拒绝写入。请使用绝对路径。"
      case $BASE_DIR in /*) ;; *) deny "工作目录不是绝对路径，已拒绝写入：$BASE_DIR" ;; esac
      [ -d "$BASE_DIR" ] || deny "工作目录不存在，已拒绝写入：$BASE_DIR"
      TARGET=${BASE_DIR%/}/$TARGET
      ;; esac
  ORIGINAL=$TARGET
  HOPS=0
  while :; do
    split_target
    case $BASE in . | ..) resolve_dir "$TARGET"; TARGET=$RD; split_target ;; esac
    [ -L "$TARGET" ] || break
    HOPS=$((HOPS + 1))
    [ "$HOPS" -le 8 ] || deny "软链接超过 8 层或存在循环，已拒绝写入：$ORIGINAL"
    case $BASE in
      grok-session.lock | grok-session.lock.tmp.*)
        if [ -f "$PARENT/commondir" ] || [ -f "$PARENT/gitdir" ]; then
          deny "锁文件本身是软链接，已拒绝写入：$TARGET"; fi
        ;; esac
    LINK=$(readlink "$TARGET") || deny "无法读取软链接，已拒绝写入：$TARGET"
    case $LINK in
      /*) TARGET=$LINK ;;
      *) resolve_dir "$PARENT"; TARGET=${RD%/}/$LINK ;; esac; done
  if [ "$TARGET" = / ]; then
    FINAL_PARENT=/
    FINAL=/
  else
    resolve_dir "$PARENT"
    FINAL_PARENT=$RD
    FINAL=${FINAL_PARENT%/}/$BASE; fi
  case $BASE in
    grok-session.lock | grok-session.lock.tmp.*)
      if [ -f "$FINAL_PARENT/commondir" ] || [ -f "$FINAL_PARENT/gitdir" ]; then
        deny "锁文件由插件脚本管理，已拒绝直接修改：$FINAL。请运行：/bin/sh \"$ENSURE\""; fi
      ;; esac
  case $FINAL/ in
    */grok-ensure.lock.d/* | */grok-ensure.lock.d.recover/*) deny "互斥目录由插件脚本管理，已拒绝直接修改：$FINAL" ;; esac
  case $FINAL in
    "$MANAGED_ROOT"/*) ;;
    "$HOME"/.cursor | "$HOME"/.cursor/* | "$HOME"/.grok | "$HOME"/.grok/* | "$HOME"/.agents | "$HOME"/.agents/*) return 0 ;;
  esac
  CUR=$FINAL_PARENT
  [ ! -d "$FINAL" ] || CUR=$FINAL
  while [ -n "$CUR" ]; do
    if [ -f "$CUR/.git" ]; then
      linked "$CUR" && { check_lock "$CUR"; return 0; }
      deny_main "$FINAL" "$CUR"
    elif [ -d "$CUR/.git" ]; then
      deny_main "$FINAL" "$CUR"; fi
    [ "$CUR" != / ] || break
    CUR=${CUR%/*}
    [ -n "$CUR" ] || CUR=/; done; }
set_heartbeat() {
  _pre=
  REST=$1
  while :; do
    case $REST in *"$Q"*) ;; *) return 1 ;; esac
    _before=${REST%%"$Q"*}
    REST=${REST#*"$Q"}
    take_string || return 1
    _pre=$_pre$_before$Q$STR$Q
    while :; do
      case $REST in
        ' '* | "$TAB"* | "$NL"* | "$CR"*) _r=${REST#?}; _pre=$_pre${REST%"$_r"}; REST=$_r ;;
        *) break ;; esac; done
    case $REST in
      :*)
        [ "$STR" = heartbeat ] || continue
        REST=${REST#?}
        skip_ws
        _old=
        while [ -n "$REST" ]; do
          case $REST in ,* | '}'* | ' '* | "$TAB"* | "$NL"* | "$CR"*) break ;; esac
          _r=${REST#?}
          _old=$_old${REST%"$_r"}
          REST=$_r; done
        case $_old in \"* | '') return 1 ;; esac
        NEW_LOCK=$_pre:$NOW$REST
        return 0
        ;; esac; done; }
refresh_lock() {
  wt_gitdir "$1" || return 0
  _rg=$GD
  _rl=$_rg/grok-session.lock
  common_dir "$_rg"
  MUTEX=$CD/grok-ensure.lock.d
  lock_traps 1
  if ! lock_acquire 0; then lock_release; return 0; fi
  TMP=$_rg/grok-session.lock.tmp.$$
  if [ -d "$_rg" ] && [ -f "$_rl" ] && [ ! -L "$_rl" ]; then
    slurp "$_rl"
    LOCK_CONTENT=$SLURP
    load_lock
    if [ "$L_OWNER_T" = string ] && [ "$L_OWNER" = "${CUR_OWNER:-manual}" ] && set_heartbeat "$LOCK_CONTENT"; then
      (set -C; printf '%s\n' "$NEW_LOCK" >"$TMP") 2>/dev/null && mv -f "$TMP" "$_rl" 2>/dev/null; fi; fi
  rm -f "$TMP" 2>/dev/null
  TMP=
  lock_release; }
walk() {
  _list=$1
  while [ -n "$_list" ]; do
    case $_list in
      *"$NL"*) ONE=${_list%%"$NL"*}; _list=${_list#*"$NL"} ;;
      *) ONE=$_list; _list= ;; esac
    [ -z "$ONE" ] || "$2" "$ONE"; done; }
walk "$PATHS" check_target
walk "$REFRESH" refresh_lock
allow
