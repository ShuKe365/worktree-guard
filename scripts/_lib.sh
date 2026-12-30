BS='\'
Q='"'
NL='
'
TAB=$(printf '\t')
CR=$(printf '\r')
SYNC_TTL=3600
LEASE_TTL=1800
MANAGED_ROOT=$HOME/.grok/build-desktop/worktrees
HELD= MUTEX= TMP=
digits() {
  case $1 in '' | *[!0-9]*) return 1 ;; esac; }
is_epoch() {
  digits "$1" && [ "${#1}" -ge 9 ] && [ "${#1}" -le 12 ]; }
pid_alive() {
  digits "$1" && [ "$1" != 0 ] && [ "${#1}" -le 9 ] && kill -0 "$1" 2>/dev/null; }
real() {
  (cd -P -- "$1" 2>/dev/null && pwd -P); }
line1() {
  L1=
  IFS= read -r L1 <"$1" 2>/dev/null || [ -n "$L1" ]; }
slurp() {
  SLURP=
  _first=1
  while IFS= read -r _ln || [ -n "$_ln" ]; do
    if [ "$_first" = 1 ]; then SLURP=$_ln; _first=0; else SLURP=$SLURP$NL$_ln; fi
  done <"$1"; }
app_pid() {
  APP_PID=$({
    pgrep -f '^/(.*/)?Grok Build\.app/Contents/MacOS/(Cursor|Grok Build)( |$)' ||
    pgrep -x "Grok Build" ||
    pgrep -x "Cursor"
  } 2>/dev/null | head -n 1)
  digits "$APP_PID" || APP_PID=0; }
json_esc() {
  JE=$1
  _o=
  while :; do
    case $JE in
      *"$BS"*) _o=$_o${JE%%"$BS"*}$BS$BS; JE=${JE#*"$BS"} ;;
      *"$Q"*) _o=$_o${JE%%"$Q"*}$BS$Q; JE=${JE#*"$Q"} ;;
      *"$NL"*) _o=$_o${JE%%"$NL"*}${BS}n; JE=${JE#*"$NL"} ;;
      *"$TAB"*) _o=$_o${JE%%"$TAB"*}${BS}t; JE=${JE#*"$TAB"} ;;
      *"$CR"*) _o=$_o${JE%%"$CR"*}${BS}r; JE=${JE#*"$CR"} ;;
      *) JE=$_o$JE; return ;; esac; done; }
skip_ws() {
  while :; do
    case $REST in
      ' '* | "$TAB"* | "$NL"* | "$CR"*) REST=${REST#?} ;;
      *) return ;; esac; done; }
take_string() {
  STR=
  while :; do
    case $REST in *"$Q"*) ;; *) return 1 ;; esac
    _c=${REST%%"$Q"*}
    REST=${REST#*"$Q"}
    STR=$STR$_c
    _n=0
    _t=$_c
    while :; do
      case $_t in
        *"$BS") _t=${_t%?}; _n=$((1 - _n)) ;;
        *) break ;; esac; done
    [ "$_n" = 1 ] && STR=$STR$Q || return 0; done; }
hexval() {
  case $1 in
    [0-9]) HV=$1 ;;
    a | A) HV=10 ;; b | B) HV=11 ;; c | C) HV=12 ;;
    d | D) HV=13 ;; e | E) HV=14 ;; f | F) HV=15 ;;
    *) return 1 ;; esac; }
udec() {
  case $1 in ????) ;; *) return 1 ;; esac
  _u=0
  _h=$1
  while [ -n "$_h" ]; do
    _r=${_h#?}
    hexval "${_h%"$_r"}" || return 1
    _u=$((_u * 16 + HV))
    _h=$_r; done
  [ "$_u" -gt 0 ] && { [ "$_u" -lt 55296 ] || [ "$_u" -gt 57343 ]; } || return 1
  if [ "$_u" -lt 128 ]; then
    _f=$(printf '\\%03o' "$_u")
  elif [ "$_u" -lt 2048 ]; then
    _f=$(printf '\\%03o\\%03o' $((192 + _u / 64)) $((128 + _u % 64)))
  else
    _f=$(printf '\\%03o\\%03o\\%03o' $((224 + _u / 4096)) $((128 + _u / 64 % 64)) $((128 + _u % 64))); fi
  UC=$(printf "$_f"); }
decode() {
  DEC=
  BAD=0
  _d=$1
  case $_d in
    *"$BS"*) ;;
    *) DEC=$_d; return ;; esac
  while :; do
    case $_d in
      *"$BS"*)
        DEC=$DEC${_d%%"$BS"*}
        _d=${_d#*"$BS"}
        _r=${_d#?}
        _c=${_d%"$_r"}
        _d=$_r
        case $_c in
          n) DEC=$DEC$NL ;;
          t) DEC=$DEC$TAB ;;
          r) DEC=$DEC$CR ;;
          b | f) BAD=1 ;;
          u)
            _x=
            _i=0
            while [ "$_i" -lt 4 ] && [ -n "$_d" ]; do
              _r=${_d#?}
              _x=$_x${_d%"$_r"}
              _d=$_r
              _i=$((_i + 1)); done
            if udec "$_x"; then DEC=$DEC$UC; else BAD=1; DEC=$DEC${BS}u$_x; fi
            ;;
          '') BAD=1 ;;
          *) DEC=$DEC$_c ;; esac
        ;;
      *) DEC=$DEC$_d; return ;; esac; done; }
jval() {
  JV=
  JT=
  REST=$1
  while :; do
    case $REST in *"$Q"*) REST=${REST#*"$Q"} ;; *) return 1 ;; esac
    take_string || return 1
    _k=$STR
    skip_ws
    case $REST in :*) ;; *) continue ;; esac
    REST=${REST#?}
    skip_ws
    [ "$_k" = "$2" ] || continue
    case $REST in
      "$Q"*)
        REST=${REST#?}
        take_string || return 1
        decode "$STR"
        [ "$BAD" = 0 ] || return 1
        JV=$DEC
        JT=string
        ;;
      *)
        while [ -n "$REST" ]; do
          case $REST in [,}]\]* | [,}]*) break ;; ' '* | "$TAB"* | "$NL"* | "$CR"*) break ;; esac
          _r=${REST#?}
          JV=$JV${REST%"$_r"}
          REST=$_r; done
        JT=token
        ;; esac
    return 0; done; }
wt_gitdir() {
  GD=
  [ -f "$1/.git" ] || return 1
  line1 "$1/.git" || return 1
  case $L1 in
    "gitdir: "?*) GD=${L1#gitdir: } ;;
    "gitdir:"?*) GD=${L1#gitdir:} ;;
    *) return 1 ;; esac
  case $GD in /*) ;; *) GD=$1/$GD ;; esac
  [ -d "$GD" ]; }
linked() {
  wt_gitdir "$1" || return 1
  case $GD in *"/.git/worktrees/"?*) return 0 ;; esac
  return 1; }
common_dir() {
  CD=
  if [ -f "$1/commondir" ]; then line1 "$1/commondir" && CD=$L1; fi
  [ -n "$CD" ] || CD=../..
  case $CD in /*) ;; *) CD=$1/$CD ;; esac; }
mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || true; }
mutex_stale() {
  [ -d "$MUTEX" ] && [ ! -L "$MUTEX" ] || return 1
  _p=
  _s=
  [ -f "$MUTEX/pid" ] && line1 "$MUTEX/pid" && _p=$L1
  if digits "$_p" && [ "$_p" != 0 ] && [ "${#_p}" -le 9 ]; then
    kill -0 "$_p" 2>/dev/null || return 0; fi
  [ -f "$MUTEX/started" ] && line1 "$MUTEX/started" && _s=$L1
  digits "$_s" && [ "$_s" != 0 ] || _s=$(mtime "$MUTEX")
  digits "$_s" || return 1
  _a=$(($(date +%s) - _s))
  [ "$_a" -gt 60 ] || [ "$_a" -lt 0 ]; }
try_lock() {
  [ ! -L "$MUTEX" ] || return 1
  if [ -d "$MUTEX.recover" ]; then
    if [ ! -L "$MUTEX.recover" ]; then
      _g=$(mtime "$MUTEX.recover")
      digits "$_g" && [ $(($(date +%s) - _g)) -gt 60 ] && rmdir "$MUTEX.recover" 2>/dev/null; fi
    return 1; fi
  if mkdir "$MUTEX" 2>/dev/null; then
    HELD=$MUTEX
    printf '%s\n' "$$" >"$MUTEX/pid" 2>/dev/null || return 1
    date +%s >"$MUTEX/started" 2>/dev/null || return 1
    [ ! -d "$MUTEX.recover" ] || { lock_release; return 1; }
    return 0; fi
  if mutex_stale && mkdir "$MUTEX.recover" 2>/dev/null; then
    mutex_stale && { rm -f "$MUTEX/pid" "$MUTEX/started"; rmdir "$MUTEX" 2>/dev/null; }
    rmdir "$MUTEX.recover" 2>/dev/null; fi
  return 1; }
lock_acquire() {
  _n=0
  while ! try_lock; do
    [ -z "$HELD" ] || return 1
    _n=$((_n + 1))
    [ "$_n" -le "$1" ] || return 1
    [ -d "${MUTEX%/*}" ] && [ -w "${MUTEX%/*}" ] || return 1
    sleep 0.1; done; }
lock_release() {
  if [ -n "$HELD" ]; then
    _p=
    [ -f "$HELD/pid" ] && line1 "$HELD/pid" && _p=$L1
    if [ "$_p" = "$$" ] || [ -z "$_p" ]; then
      rm -f "$HELD/pid" "$HELD/started"
      rmdir "$HELD" 2>/dev/null; fi
    HELD=; fi
  return 0; }
lock_traps() {
  trap 'lock_release; [ -z "$TMP" ] || rm -f "$TMP"' EXIT
  trap "exit $1" HUP INT TERM; }
