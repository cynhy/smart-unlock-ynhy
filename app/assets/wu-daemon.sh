#!/system/bin/sh
# 亮屏自动解锁（读取同目录 config.conf，可选 options.conf 覆盖）
# 目录必须在 shell 私有区：/sdcard 是共享存储，里面的脚本会被任意 App 改写，
# 而本脚本以 shell/root 执行 —— 放在共享存储等于交出提权入口。
DIR=/data/local/tmp/watch-unlock
CONF=$DIR/config.conf
OPTS=$DIR/options.conf
PIN_FILE=$DIR/pin
LOG=$DIR/wu.log
LOCK=/data/local/tmp/wu.lock
LOCKDIR=/data/local/tmp/wu.daemon.d
UD=/data/local/tmp/wu.unlock.d
SHOT=/data/local/tmp/wu.shot
STATE=/data/local/tmp/wu.state
# 每个进程各用一份临时文件：亮屏重试、息屏预热、蓝牙广播、界面 --check 会并发，
# 共用 wu.bt/wu.cm 时，一个进程刚清空、另一个读到半截 dump，就会误判「不在线」。
TMP=.$$
BT=/data/local/tmp/wu.bt$TMP
HIT=/data/local/tmp/wu.hit$TMP
CM=/data/local/tmp/wu.cm$TMP
KW=/data/local/tmp/wu.kw$TMP
UI=/data/local/tmp/wu.ui$TMP
PRESENT=/data/local/tmp/wu.present
IDENT=/data/local/tmp/wu.ident$TMP
EXT=/data/local/tmp/wu.extended
# 「这次离开已处理」标记：存在表示本次失去解锁条件已经熄过屏（或无需熄屏），
# 直到条件恢复（presence=yes）才删除。见 screen_off_after_leave 的注释。
LEAVE_DONE=/data/local/tmp/wu.leave_done
EXT_PIN=$DIR/extpin
# 延长解锁的 clear / restore 互斥，防止「刚恢复又被另一个进程清除」来回震荡
EXT_LOCK=/data/local/tmp/wu.extend.d

[ -f "$CONF" ] || { echo "缺少 $CONF，先在应用里部署"; exit 1; }
. "$CONF"
[ -f "$OPTS" ] && . "$OPTS"
: ${PIN_FILE:=$DIR/pin}
# PIN 只从 600 的独立文件读，config.conf 里不再出现明文
PIN_TEXT=""
[ -r "$PIN_FILE" ] && PIN_TEXT=$(cat "$PIN_FILE" 2>/dev/null)
PIN_TEXT=$(printf '%s' "$PIN_TEXT" | tr -d '\r\n')
: ${PIN_TEXT:=}
: ${DEBOUNCE:=6}; : ${MAX_FAILS:=3}; : ${COOLDOWN:=600}
# 延长解锁「三次确认离线」的采样间隔（秒）。本机实测一次判定约 55~60ms，
# 间隔合计越大越保守；0.25/0.5 总耗时约 0.93s（原 0.5/1 为 1.67s）。
: ${EXT_GAP1:=0.25}; : ${EXT_GAP2:=0.5}
# 1 = 失去解锁条件（蓝牙 / WiFi 全部离线）后主动熄屏，把「只解不锁」补成闭环。
# 默认 0。只有这一个开关，没有「范围」子开关 —— 原因：
# 延长解锁走 remove PIN，断开时脚本先 extend_restore 写回密码、再熄屏，
# 熄屏发生的那一刻手机已经有密码了。所以「手机没密码所以要熄屏」的前提
# 从来就不成立；旧版 SCREEN_OFF_ONLY_EXTEND=1 实际等于把熄屏关掉。
: ${SCREEN_OFF_ON_LEAVE:=0}
# 解锁条件（应用侧三选一，必须选一项才允许部署）：
#   screen = 亮屏立即注入
#   touch  = 亮屏后必须「上滑」才注入
#   power  = 只有「电源键」点亮屏幕才注入
#   none   = 未选择，任何来源都不注入（安全兜底：防止「以为关了其实在乱解」）
: ${TRIGGER_MODE:=none}
# touch 模式下上滑的最小位移（屏幕高度的 1/N，夹在 80~400px 之间）。
: ${SWIPE_DIV:=12}
: ${WATCH_MODE:=any}; : ${RSSI_MIN:=0}; : ${WIFI_SSIDS:=}
# 新模型：TARGETS 每条「启用|MAC|名称」，WIFI_LIST 每条「启用|SSID|BSSID|安全(0开放/1加密/?未知)」
: ${TARGETS:=}; : ${WIFI_LIST:=}; : ${WIFI_REQUIRED:=0}; : ${WIFI_UNLOCK:=0}
: ${SIM_GUARD:=0}
: ${PROTECT_ENABLED:=0}; : ${MAC_STRICT:=1}; : ${MAC_NAME_FALLBACK:=0}
: ${WIFI_BIND_BSSID:=1}; : ${WIFI_ALLOW_OPEN:=0}
: ${EXTEND_UNLOCK:=0}
# 1 = Android 17 / 澎湃 4 适配（新锁屏判定 + 亮屏轮询兜底 + 键盘就绪等待）
# 0 = 旧方案（事件驱动 + dismiss 后直接注入），解锁更快，但需确认能正常解锁
: ${A17_COMPAT:=1}
# 1 = 每次亮屏都现场查询设备状态（慢 200~350ms，但缓存可能过期时更稳）；0 = 用事件缓存
: ${PRESENCE_LIVE:=0}
: ${MUSIC_RETURN:=0}; : ${MUSIC_OPEN_APP:=0}; : ${MUSIC_OPEN_PKG:=}; : ${MUSIC_SWIPE:=0}
: ${SKIP_WHEN_UNLOCKED:=1}
: ${POCKET_GUARD:=0}; : ${FAST_SETTLE:=0.1}; : ${DEBUG_TIMING:=1}
# 拉起密码页后、注入前的通用最短等待（秒）。
# 这一档只影响「亮屏即解锁」和「电源键」两种模式：0.1 与 6.4.6 / 6.5.1 完全一致，
# 是经过长期使用的原值，不要再往上调 —— 它会直接加在每次解锁的耗时上。
# 为什么不能靠「检测密码页是否出现」来省掉它：ADB 层没有这个信号 ——
# 多机型实测，锁屏与密码页的焦点都是 NotificationShade，dumpsys window 里
# 看不到 bouncer 窗口，安全锁屏还会屏蔽 uiautomator，SystemUI 的
# isPrimaryBouncerShowingOrWillBeShowing 在本机恒为 false 且单次查询要 470ms。
# 上滑模式不走这条等待：密码页已由用户打开，脚本直接注入。
: ${BOUNCER_SETTLE:=0.1}
# 注入后的自愈开关（6.5.2）：CONFIRM_ENTER=1 未解开时补回车；
# RETYPE_ON_MISS=1 仍锁着且输入框没收到数字时清空重打一次。都只在失败后生效。
: ${CONFIRM_ENTER:=1}; : ${RETYPE_ON_MISS:=1}
TRIGGER_SRC=${TRIGGER_SRC:-event}
QUIET_ALREADY=${QUIET_ALREADY:-0}
RELOAD=/data/local/tmp/wu.reload

LOGN=0
log() {
  LOGN=$((LOGN+1))
  if [ $((LOGN % 100)) -eq 0 ] && [ -f $LOG ]; then
    sz=$(wc -c < $LOG 2>/dev/null | tr -d ' ')
    [ -n "$sz" ] && [ "$sz" -gt 1048576 ] && mv -f $LOG $LOG.old
  fi
  echo "$(date '+%m-%d %H:%M:%S') $*" >> $LOG
}

# 应用改设置后写 config.conf，并把一个自增序号写进 $RELOAD；
# 每个常驻子进程各自比较「我见过的序号」，不再靠「删文件」广播。
#
# 为什么不能用删文件的做法（旧版就是）：守护里有 4 个常驻循环（兜底轮询 /
# 触摸监听 / 离开检测 / logcat 事件），谁先跑到就先 rm 掉那个标记文件，
# 剩下的 3 个永远读不到这次改动，继续用旧配置跑下去。表现为：
#   · 把「上滑解锁」改成「亮屏立即解锁」后，触摸循环仍以为自己是 touch 模式（反之更危险：
#     改成 touch 后别的循环仍按亮屏即解锁注入）
#   · 打开「断开后熄屏」后，离开检测循环里的 SCREEN_OFF_ON_LEAVE 仍是 0 → 熄屏不生效
# 序号是幂等的：读到几就记几，漏不掉，也不需要删。
# 空值 = 没写过序号（旧版应用 touch 出来的空文件），此时不重载，避免每次循环都重读配置。
CFG_TOKEN=""
reload_conf() {
  _t=$(cat "$RELOAD" 2>/dev/null | tr -d '\r\n')
  case "$_t" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_t" = "$CFG_TOKEN" ] && return 0
  CFG_TOKEN=$_t
  . "$CONF" 2>/dev/null
  [ -f "$OPTS" ] && . "$OPTS"
  PIN_TEXT=""
  [ -r "$PIN_FILE" ] && PIN_TEXT=$(cat "$PIN_FILE" 2>/dev/null)
  PIN_TEXT=$(printf '%s' "$PIN_TEXT" | tr -d '\r\n')
  : ${PIN_TEXT:=}
  : ${DEBOUNCE:=6}; : ${MAX_FAILS:=3}; : ${COOLDOWN:=600}
  : ${EXT_GAP1:=0.25}; : ${EXT_GAP2:=0.5}
  : ${SCREEN_OFF_ON_LEAVE:=0}
  : ${TRIGGER_MODE:=none}; : ${SWIPE_DIV:=12}
  : ${WATCH_MODE:=any}; : ${RSSI_MIN:=0}; : ${WIFI_SSIDS:=}
  : ${TARGETS:=}; : ${WIFI_LIST:=}; : ${WIFI_REQUIRED:=0}; : ${WIFI_UNLOCK:=0}
  : ${SIM_GUARD:=0}
  : ${PROTECT_ENABLED:=0}; : ${MAC_STRICT:=1}; : ${MAC_NAME_FALLBACK:=0}
  : ${WIFI_BIND_BSSID:=1}; : ${WIFI_ALLOW_OPEN:=0}
  : ${EXTEND_UNLOCK:=0}; : ${PRESENCE_LIVE:=0}; : ${A17_COMPAT:=1}
  : ${MUSIC_RETURN:=0}; : ${MUSIC_OPEN_APP:=0}; : ${MUSIC_OPEN_PKG:=}; : ${MUSIC_SWIPE:=0}
  : ${SKIP_WHEN_UNLOCKED:=1}
  log "config reloaded (token=$_t trigger=${TRIGGER_MODE:-none} offleave=${SCREEN_OFF_ON_LEAVE} presence_live=${PRESENCE_LIVE} wifi_unlock=${WIFI_UNLOCK})"
}

# 毫秒时钟：读 /proc/uptime，无进程开销（10ms 精度，够用来定位瓶颈）
now_ms() {
  read -r t _ < /proc/uptime
  s=${t%%.*}; f=${t#*.}
  [ ${#f} -eq 1 ] && f="${f}0"
  echo $(( s * 1000 + f * 10 ))
}

# 跨进程互斥：应用触发与事件监听可能同时进入，只允许一个真正执行注入
attempt_begin() {
  if [ -d $UD ]; then
    old=$(cat $UD/pid 2>/dev/null)
    ast=$(cat $UD/ts 2>/dev/null)
    case "$ast" in ''|*[!0-9]*) ast=0;; esac
    # 进程活着且这次尝试不超过 30 秒，才算真的在进行；防止异常退出留下假锁
    if [ -n "$old" ] && kill -0 "$old" 2>/dev/null \
        && [ $(( $(now_ms) - ast )) -lt 30000 ]; then
      return 1
    fi
    rm -rf $UD 2>/dev/null
  fi
  mkdir $UD 2>/dev/null || return 1
  echo $$ > $UD/pid 2>/dev/null
  now_ms > $UD/ts 2>/dev/null
  return 0
}
attempt_end() { rm -rf $UD 2>/dev/null; }

# 1.5 秒内已经注入过就不再注入，避免应用重试和事件监听各打一次 PIN
shot_recent() {
  [ -f $SHOT ] || return 1
  last_shot=$(cat $SHOT 2>/dev/null)
  case "$last_shot" in ''|*[!0-9]*) return 1;; esac
  [ $(( $(now_ms) - last_shot )) -lt 1500 ]
}
mark_shot() { now_ms > $SHOT.tmp 2>/dev/null && mv -f $SHOT.tmp $SHOT; }

do_unlock_guarded() {
  if attempt_begin; then
    if shot_recent; then
      log "skip: recent injection"
      attempt_end
      return
    fi
    do_unlock
    attempt_end
  else
    log "skip: another attempt running"
  fi
}

load_state() {
  fails=0; paused_until=0; pause_until=0; cooldowns=0; status=ok; reason=ok
  if [ -f $STATE ]; then
    IFS= read -r first < $STATE 2>/dev/null
    case "$first" in
      fails=*) . $STATE ;;
      '') ;;
      *) fails=$first ;;
    esac
  fi
  case "$fails" in ''|*[!0-9]*) fails=0;; esac
  case "$paused_until" in ''|*[!0-9]*) paused_until=0;; esac
  case "$pause_until" in ''|*[!0-9]*) pause_until=0;; esac
  case "$cooldowns" in ''|*[!0-9]*) cooldowns=0;; esac
  [ -z "$status" ] && status=ok
  [ -z "$reason" ] && reason=ok
}

save_state() {
  {
    echo "fails=${fails:-0}"
    echo "paused_until=${paused_until:-0}"
    echo "pause_until=${pause_until:-0}"
    echo "cooldowns=${cooldowns:-0}"
    echo "status=${status:-ok}"
    echo "reason=${reason:-ok}"
    echo "updated=$(date +%s)"
  } > $STATE.tmp 2>/dev/null && mv -f $STATE.tmp $STATE
}

trim() { echo "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }

match_line() {
  [ -z "$1" ] && return 1
  out=$(awk -v n="$1" '
    { line=tolower($0) }
    line ~ /bonded devices/ { b=1; next }
    b && /^[[:space:]]*$/ { b=0 }
    b && /\]/ {
      split($0, a, "]")
      nm = a[length(a)]
      sub(/^[[:space:]]+/, "", nm)
      if (index(tolower(nm), tolower(n)) > 0) { print $0; exit }
    }' $BT)
  # 不同 ROM 的分组标题不一样，兜底：全文件按名字找带 MAC 的行
  if [ -z "$out" ]; then
    out=$(grep -i -m1 -- "$1" $BT 2>/dev/null | grep -E '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}')
  fi
  [ -n "$out" ] && { echo "$out"; return 0; }
  return 1
}

connected_macs() {
  awk '
    /bonded devices/ { b=1; next }
    b && /^[[:space:]]*$/ { b=0 }
    b && /\]/ && (index($0,"ACL BR/EDR:Y") || index($0,"ACL LE:Y")) {
      mac=$1; sub(/\(.*/, "", mac); print mac
    }' $BT
  awk '
    /StateMachine for/ {
      m=$0
      sub(/^.*StateMachine for /, "", m)
      sub(/[[:space:]].*$/, "", m)
    }
    /mCurrentState:/ { if (/Connected/) print m }' $BT
  # 华为/EMUI：只有 "Peer: 41:42:**:**:**:b2" + "Connected: true"，MAC 被掩码
  awk '
    /[Pp]eer: / { p=$NF }
    /Connected: true/ && p != "" { print p; p="" }' $BT
}

# MAC 比对：支持系统掩码（41:42:**:**:**:b2），逐段忽略 *
cm_has_mac() {
  mm=$(echo "$1" | tr 'a-f' 'A-F')
  grep -qixF "$mm" $CM 2>/dev/null && return 0
  awk -v a="$mm" '
    BEGIN { n=split(a, A, ":") }
    {
      sub(/^[ \t]+/, ""); c=toupper($0); m=split(c, B, ":")
      if (m != n) next
      ok=1
      for (i=1; i<=n; i++) {
        gsub(/\*/, "", B[i])
        if (B[i] == "") continue
        if (A[i] != B[i]) { ok=0; break }
      }
      if (ok) { print; exit }
    }' $CM 2>/dev/null | grep -q . && return 0
  return 1
}

device_connected() {
  echo "$1" | grep -qE 'ACL BR/EDR:Y|ACL LE:Y' && return 0
  mac=$(echo "$1" | awk '{print $1}' | sed 's/(.*//')
  sfx=$(echo "$mac" | awk -F: '{print $(NF-1)":"$NF}')
  [ -z "$sfx" ] && return 1
  awk -v s="$sfx" '
    /StateMachine for/ {
      d=$0
      sub(/^.*StateMachine for /, "", d)
      sub(/[[:space:]].*$/, "", d)
    }
    /mCurrentState:/   { if (d ~ s && /Connected/) f=1 }
    END { exit(f?0:1) }' $BT
}

# 启用的目标：每行 "mac|name"
enabled_targets() {
  echo "$TARGETS" | tr ';' '\n' | while IFS='|' read -r en tmac tnm; do
    [ "$en" = "1" ] || continue
    echo "${tmac}|${tnm}"
  done
}

# 在线判定：只算「已勾选启用」的设备；any 任一在线即触发，all 要求全部在线
# 增强防护（PROTECT_ENABLED=1 且 MAC_STRICT=1）：目标带 MAC 时只认 MAC，
# MAC 不匹配就判不在线并写日志；只有确实没有 MAC 的旧条目才允许按名称匹配，
# 并标记「身份不可靠」。允许同名回退（MAC_NAME_FALLBACK=1）时，
# 仅在已连接的设备里找到同名设备才放行，同样标记身份不可靠。
watch_online() {
  rm -f $HIT $CM $KW $IDENT
  WATCH_HIT=0; WATCH_TOTAL=0
  dumpsys bluetooth_manager > $BT 2>/dev/null || return 2
  # 空输出 / 极短的输出（系统繁忙、被截断）不能当成「不在线」：
  # 记为 2=未知，调用方不得据此把延长解锁的密码写回
  [ -s $BT ] || return 2
  sz=$(wc -c < $BT 2>/dev/null | tr -d ' ')
  case "$sz" in ''|*[!0-9]*) sz=0;; esac
  [ "$sz" -gt 512 ] || return 2
  grep -qi 'bluetooth' $BT 2>/dev/null || return 2
  connected_macs > $CM
  total=0; hit=0; first=""; last=""
  strict=0
  [ "$PROTECT_ENABLED" = "1" ] && [ "$MAC_STRICT" = "1" ] && strict=1
  if [ -n "$TARGETS" ]; then
    enabled_targets > $KW
    while IFS='|' read -r tmac tnm; do
      [ -z "$tmac" ] && [ -z "$tnm" ] && continue
      total=$((total+1))
      ok=0; line=""; ident=""
      if [ -n "$tmac" ]; then
        if cm_has_mac "$tmac"; then
          ok=1
        elif [ $strict -eq 1 ]; then
          if [ "$MAC_NAME_FALLBACK" = "1" ] && [ -n "$tnm" ]; then
            line=$(match_line "$tnm") || line=""
            if [ -n "$line" ] && device_connected "$line"; then
              ok=1; ident="unreliable"
              log "identity unreliable: MAC $tmac 不匹配，按已连接的同名设备「$tnm」放行"
            else
              log "mac mismatch: $tmac，名称回退也未找到在线的同名设备"
            fi
          else
            log "mac mismatch: $tmac → 判为不在线"
          fi
        elif [ -n "$tnm" ]; then
          # 增强防护关闭时保持旧行为：MAC 匹配不到再按名称
          line=$(match_line "$tnm") || line=""
          [ -n "$line" ] && device_connected "$line" && ok=1
        fi
      else
        # 确实拿不到 MAC 的条目：只能按名称匹配，身份不可靠
        if [ -n "$tnm" ]; then
          line=$(match_line "$tnm") || line=""
          if [ -n "$line" ] && device_connected "$line"; then
            ok=1; ident="unreliable"
            [ $strict -eq 1 ] && log "identity unreliable:「$tnm」没有 MAC，按名称匹配"
          fi
        fi
      fi
      if [ $ok -eq 1 ]; then
        hit=$((hit+1))
        last=${tmac:-$(echo "$line" | awk '{print $1}' | sed 's/(.*//')}
        [ -z "$first" ] && { first=1; echo "${last} (${tnm})" > $HIT; }
        [ -n "$ident" ] && echo "$ident" > $IDENT
      fi
    done < $KW
  else
    # 兼容旧配置（WATCH_NAME / WATCH_MAC_SUFFIX）
    echo "$WATCH_NAME" | sed 's/，/,/g; s/、/,/g; s/；/,/g; s/;/,/g' | tr ',' '\n' > $KW
    while IFS= read -r kw; do
      kw=$(trim "$kw")
      [ -z "$kw" ] && continue
      total=$((total+1))
      line=$(match_line "$kw") || continue
      mac=$(echo "$line" | awk '{print $1}' | sed 's/(.*//')
      ok=0
      grep -qxF "$mac" $CM 2>/dev/null && ok=1
      [ $ok -eq 0 ] && device_connected "$line" && ok=1
      if [ $ok -eq 1 ]; then
        hit=$((hit+1)); last=$mac
        [ -z "$first" ] && { first="$line"; echo "$line" > $HIT; }
      fi
    done < $KW
    if [ -z "$first" ] && [ -n "$WATCH_MAC_SUFFIX" ]; then
      total=1
      m=$(grep -i "$WATCH_MAC_SUFFIX" $CM 2>/dev/null | head -n1)
      [ -n "$m" ] && { hit=1; last=$m; echo "$m" > $HIT; }
    fi
  fi
  WATCH_HIT=$hit; WATCH_TOTAL=$total; LAST_MAC=$last
  case "$WATCH_MODE" in
    all) [ "$total" -gt 0 ] && [ "$hit" -ge "$total" ] ;;
    *)   [ "$hit" -gt 0 ] ;;
  esac
}

rssi_value() {
  grep -o 'RSSI: *-*[0-9][0-9]*' $BT 2>/dev/null | head -n1 | grep -o -- '-*[0-9][0-9]*'
}

rssi_ok() {
  [ -z "$RSSI_MIN" ] && return 0
  [ "$RSSI_MIN" = "0" ] && return 0
  case "$RSSI_MIN" in -*|[0-9]*) ;; *) return 0 ;; esac
  v=$(rssi_value)
  if [ -z "$v" ]; then
    log "rssi: 系统未暴露 RSSI，本次跳过距离门槛"
    return 0
  fi
  if [ "$v" -lt "$RSSI_MIN" ]; then
    log "skip: rssi ${v} < ${RSSI_MIN}（判断为离得太远）"
    return 1
  fi
  return 0
}

# 当前 WiFi：输出 "SSID|BSSID|安全标记"。
# 连接状态优先用 `cmd wifi status`（官方稳定接口），只有拿不到时才退回 dumpsys；
# 安全类型从 dumpsys 的 WifiConfiguration 里取，取不到记为 ?（未知）。
wifi_state() {
  st=$(cmd wifi status 2>/dev/null)
  s=$(printf '%s\n' "$st" | grep -m1 -o 'SSID: "[^"]*"' | head -n1 | sed 's/SSID: //; s/"//g')
  [ -z "$s" ] && s=$(printf '%s\n' "$st" | grep -m1 'Wifi is connected to "' | sed 's/.*connected to "//; s/".*//')
  [ -z "$s" ] && s=$(dumpsys wifi 2>/dev/null | grep -m1 -o 'SSID: "[^"]*"' | head -n1 | sed 's/SSID: //; s/"//g')
  s=$(trim "$s" | head -n1)

  b=$(printf '%s\n' "$st" | grep -m1 -o 'BSSID: [0-9A-Fa-f:]*' | head -n1 | sed 's/BSSID: //' | tr 'a-f' 'A-F')
  [ -z "$b" ] && b=$(dumpsys wifi 2>/dev/null | grep -m1 -o 'mBSSID=[0-9A-Fa-f:]*' | sed 's/mBSSID=//' | tr 'a-f' 'A-F')
  case "$b" in 02:00:00:00:00:00|00:00:00:00:00:00) b="";; esac

  sec="?"
  if [ -n "$s" ]; then
    key=$(dumpsys wifi 2>/dev/null | grep -m1 -F "$s" | grep -oE 'WPA3_SAE|WPA2_PSK|WPA_PSK|WPA2_EAP|WPA_EAP|SAE|OWE|NONE|EAP' | head -n1)
    case "$key" in
      NONE) sec=0;;
      "") ;;
      *) sec=1;;
    esac
  fi
  echo "${s}|${b}|${sec}"
}

wifi_ssid() {
  wifi_state | cut -d'|' -f1
}

# 可信 WiFi：SSID 必须命中；增强防护开启且 WIFI_BIND_BSSID=1 时，
# 还要求 BSSID 一致、且当前网络不是开放网络（除非显式允许开放网络）。
wifi_trusted() {
  cur=$(wifi_state)
  s=$(printf '%s' "$cur" | cut -d'|' -f1)
  cb=$(printf '%s' "$cur" | cut -d'|' -f2)
  cs=$(printf '%s' "$cur" | cut -d'|' -f3)
  [ -z "$s" ] && return 1
  if [ -n "$WIFI_LIST" ]; then
    echo "$WIFI_LIST" | tr ';' '\n' | while IFS='|' read -r en ssid bssid sec; do
      [ "$en" = "1" ] || continue
      ssid=$(trim "$ssid")
      [ -n "$ssid" ] && [ "$s" = "$ssid" ] || continue
      if [ "$PROTECT_ENABLED" = "1" ] && [ "$WIFI_BIND_BSSID" = "1" ]; then
        if [ "$cs" = "0" ] && [ "$WIFI_ALLOW_OPEN" != "1" ]; then
          log "wifi: $s 是开放网络，增强防护拒绝"
          continue
        fi
        case "$sec" in
          ?|"") log "wifi: $s 未记录安全类型（旧条目，按加密处理）";;
          0) if [ "$WIFI_ALLOW_OPEN" != "1" ]; then
                log "wifi: 目标 $s 被标记为开放网络，增强防护拒绝"
                continue
              fi;;
        esac
        bssid=$(echo "$bssid" | tr 'a-f' 'A-F')
        if [ -n "$bssid" ]; then
          if [ -z "$cb" ] || [ "$cb" != "$bssid" ]; then
            log "wifi: BSSID 不匹配（期望 ${bssid}，实际 ${cb:-未知}）"
            continue
          fi
        else
          log "wifi: $s 未绑定 BSSID（旧条目，身份不可靠）"
        fi
      fi
      echo yes; break
    done | grep -q yes
    return $?
  fi
  [ -z "$WIFI_SSIDS" ] && return 1
  echo "$WIFI_SSIDS" | tr '|' '\n' | while IFS= read -r t; do
    t=$(trim "$t")
    [ -z "$t" ] && continue
    [ "$s" = "$t" ] && { echo yes; break; }
  done | grep -q yes
}

# 应用进程是否活着。活着且已登记监听蓝牙广播，说明连接/断开事件都被接住了，
# 缓存一定是最新的 —— 这时不需要任何轮询，也不用重新查蓝牙
app_alive() {
  p=$(pidof com.watchunlock.app 2>/dev/null)
  [ -n "$p" ]
}

# 完整判定一次并写缓存。$1=track 表示「应用正在监听蓝牙事件」，
# 此后缓存长期可信，直到应用被杀或自己撤销监听
presence_refresh() {
  tr=0
  if [ "${1:-}" = "track" ]; then
    tr=1
  elif [ -f $PRESENT ]; then
    . $PRESENT 2>/dev/null
    [ "${track:-0}" = "1" ] && tr=1
  fi
  ts=$(date +%s)
  bt_ok=0; w_ok=0; bt_unknown=0
  watch_online
  case "$?" in
    0) bt_ok=1;;
    2) bt_unknown=1;;
  esac
  # WiFi 只在被启用时才参与判定；两种模式：
  #   WIFI_REQUIRED=1  蓝牙必须在线，且连着可信 WiFi（更严格，冷查多约 300ms）
  #   WIFI_UNLOCK=1    蓝牙或可信 WiFi 任一在线即可（WiFi 解锁）
  if [ "$WIFI_REQUIRED" = "1" ] || [ "$WIFI_UNLOCK" = "1" ]; then
    wifi_trusted && w_ok=1
  fi
  if [ "$WIFI_REQUIRED" = "1" ]; then
    if [ $bt_ok -eq 1 ] && [ $w_ok -eq 1 ]; then online=yes; src="bt+wifi"
    elif [ $bt_ok -eq 1 ]; then online=no; src=no-wifi
    elif [ $w_ok -eq 1 ]; then online=no; src=no-bt
    else online=no; src=none
    fi
  else
    if [ $bt_ok -eq 1 ] && [ $w_ok -eq 1 ]; then online=yes; src="bt+wifi"
    elif [ $bt_ok -eq 1 ]; then online=yes; src=bt
    elif [ $w_ok -eq 1 ]; then online=yes; src=wifi
    else online=no; src=none
    fi
  fi
  # 蓝牙 dump 失败而其它来源也没给出在线结论时，记「未知」而不是「离线」。
  # 未知只影响解锁注入（本次不注入，安全），绝不触发延长解锁的密码写回。
  if [ "$online" = "no" ] && [ $bt_unknown -eq 1 ]; then
    online=unknown; src=bt-unknown
  fi
  echo "ts=$ts online=$online src=$src hit=${WATCH_HIT:-0} total=${WATCH_TOTAL:-0} track=$tr" > $PRESENT.tmp$TMP \
    && mv -f $PRESENT.tmp$TMP $PRESENT
}

# 亮屏热路径：优先读缓存，0 进程查询。
# 缓存由「蓝牙连接/断开广播 → 应用 → --present」实时维护；只有应用不在
# （被杀 / 未启动 / 没有蓝牙权限）时才现场查一次，慢但正确。
# 增强防护里可打开 PRESENCE_LIVE=1：每次都现查，不再信任缓存。
present_ok_fast() {
  # 每次现查（可选项）：慢 200~350ms，但完全不受缓存状态影响
  if [ "${PRESENCE_LIVE:-0}" = "1" ]; then
    presence_refresh
    if [ "$online" = "yes" ]; then
      log "present(live): $src ${WATCH_HIT}/${WATCH_TOTAL}"
      return 0
    fi
    return 1
  fi
  # 开了 RSSI 门槛也必须现查（缓存里没有 RSSI）；这次结果直接复用，不再查第二遍
  if [ -n "$RSSI_MIN" ] && [ "$RSSI_MIN" != "0" ]; then
    presence_refresh
    if [ "$online" = "yes" ]; then
      log "present(live): $src ${WATCH_HIT}/${WATCH_TOTAL} (rssi)"
      return 0
    fi
    return 1
  fi
  online=no; src=none; hit=0; total=0; track=0
  [ -f $PRESENT ] && . $PRESENT
  if [ "$online" = "yes" ] && [ "$track" = "1" ] && app_alive; then
    log "present(cache): $src ${hit}/${total}"
    return 0
  fi
  presence_refresh
  if [ "$online" = "yes" ]; then
    log "present: $src ${WATCH_HIT}/${WATCH_TOTAL}"
    return 0
  fi
  return 1
}

locked() {
  p=$(dumpsys window policy 2>/dev/null)
  case "$p" in
    *mIsShowing=true*) return 0 ;;
    *mIsShowing=false*) return 1 ;;
  esac
  # Android 17 / HyperOS 4：mIsShowing 已被移除，改看 KeyguardServiceDelegate。
  # showing=true 就仍处于锁屏；occluded=true 只表示被音乐锁屏这类全屏 Activity 盖住，
  # 不能当成「已解锁」，否则守护会直接跳过注入。
  kg=$(printf '%s\n' "$p" | grep -A4 'KeyguardServiceDelegate' | grep -m1 'showing=')
  case "$kg" in
    *showing=true*) return 0 ;;
    *showing=false*) return 1 ;;
  esac
  # 个别 ROM 改了输出格式，退回焦点窗口判断
  dumpsys window 2>/dev/null | grep -m1 mCurrentFocus \
    | grep -qE 'Keyguard|keyguard|NotificationShade|StatusBar'
}

# 密码键盘是否已经浮到前台。音乐锁屏/全屏锁屏 Activity 会先占住焦点，
# 这时立刻 input text，PIN 会打到它身上，等于白输。
bouncer_ready() {
  dumpsys window 2>/dev/null | grep -m1 mCurrentFocus \
    | grep -qE 'NotificationShade|Keyguard|keyguard|com.android.systemui|miui.systemui'
}

wait_bouncer() {
  n=0
  while [ $n -lt 6 ]; do
    bouncer_ready && return 0
    sleep 0.1; n=$((n+1))
  done
  return 1
}

# 息屏/口袋模式：一个 dumpsys 同时看 wakefulness 和显示状态
awake() {
  dumpsys power 2>/dev/null | grep -qE 'Display Power: state=ON|mWakefulness=Awake'
}

# ---------------------------------------------------------------- 电源键唤醒判定
# 系统在 dumpsys power 里记下每次亮屏的原因（AOSP WAKE_REASON_*）：
#   1 = 电源键   2 = 通知   3 = 手势/抬起   4 = 业务（应用请求）   5 = 插拔电源   6 = 其他
# power 模式只认 1。本机（澎湃 4 / Android 17）实测：熄屏后按电源键点亮 → reason=1。
# 只在 power 模式下调用，每次多一次 dumpsys（约 55ms）。
# 当前记录的亮屏来源（--check 诊断用；判定逻辑见 wake_by_power）
wake_reason() {
  dumpsys power 2>/dev/null | sed -n 's/.*mLastWakeReason=\([0-9][0-9]*\).*/\1/p' | head -n 1
}

wake_by_power() {
  # dumpsys power 整段输出约 58 万字节，塞进变量后 mksh 会丢内容：
  # 实测同一个 shell 里「变量法命中 0 次、直接管道命中 1 次」，
  # 于是每次都落进「读不到」分支，电源键模式被无条件放行 ——
  # 表现就是「不管怎么亮屏都会解锁」。只取需要的两行（约 58 字节），既正确又快。
  _wp=$(dumpsys power 2>/dev/null | grep -E 'mLastWakeReason=|mLastWakeTime=' | head -n 4)
  r=$(printf '%s\n' "$_wp" | sed -n 's/.*mLastWakeReason=\([0-9][0-9]*\).*/\1/p' | head -n 1)
  if [ -z "$r" ]; then
    # 读不到来源时不再放行：放行等于悄悄退回「亮屏即解锁」，与用户选择
    # 「只按电源键解锁」的意图相反。宁可这一次不解锁，也不要误解。
    log "skip: 本机读不到 mLastWakeReason，无法确认是电源键，本次不解锁"
    return 1
  fi
  if [ "$r" != "1" ]; then
    log "skip: 唤醒来源非电源键（reason=$r）"
    return 1
  fi
  # 时间窗：只认「刚刚」发生的唤醒。部分 ROM 不刷新该字段，
  # 若不校验会把所有亮屏都当成电源键，等于悄悄退回亮屏即解锁。
  # 本机实测格式：mLastWakeTime=706415514 (330173 ms ago)
  # 优先用括号里的「N ms ago」——它与唤醒时刻同基准，不受 uptime 取整影响。
  wt=$(printf '%s\n' "$_wp" | sed -n 's/.*mLastWakeTime=\([^ ]*\).*/\1/p' | head -n 1)
  age=""
  ago=$(printf '%s\n' "$_wp" | sed -n 's/.*mLastWakeTime=[0-9][0-9]* (\([0-9][0-9]*\) ms ago).*/\1/p' | head -n 1)
  if [ -n "$ago" ]; then
    age=$ago
  else
    case "$wt" in
      +*s*ms)
        sec=${wt#+}; sec=${sec%s*ms}; msec=${wt##*s}; msec=${msec%ms}
        case "$sec$msec" in
          ''|*[!0-9]*) age="" ;;
          *) age=$((sec * 1000 + msec)) ;;
        esac
        ;;
      ''|*[!0-9]*) age="" ;;                 # +2m5s 等更长写法或非数字：不判时间
      *)
        up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
        [ -n "$up" ] && age=$((up * 1000 - wt))    # 现在 - 唤醒时刻 = 多久以前
        ;;
    esac
  fi
  if [ -n "$age" ] && { [ "$age" -lt 0 ] || [ "$age" -gt 3000 ]; }; then
    log "skip: 唤醒时间不在窗口内（${age}ms）"
    return 1
  fi
  return 0
}

wait_unlocked() {
  n=0
  while [ $n -lt 12 ]; do
    locked || return 0
    sleep 0.25; n=$((n+1))
  done
  return 1
}

keypad_present() {
  if timeout 3 uiautomator dump $UI >/dev/null 2>&1; then
    grep -qE 'keyguard_pin_view|/pinEntry' $UI 2>/dev/null
    return $?
  fi
  # Android 17 的密码锁屏是 secure window，uiautomator 无法 dump；
  # 这时用「锁屏仍在 + 焦点已回到 SystemUI」判断密码键盘已浮出。
  locked && bouncer_ready
}

wait_keypad() {
  n=0
  while [ $n -lt 5 ]; do
    keypad_present && return 0
    sleep 0.2; n=$((n+1))
  done
  return 1
}

sim_locked() {
  st="$(getprop gsm.sim.state) $(getprop gsm.sim.state.2)"
  case "$st" in
    *PIN_REQUIRED*|*PUK_REQUIRED*|*NETWORK_LOCKED*|*PERM_DISABLED*|*CARD_RESTRICTED*) return 0 ;;
  esac
  return 1
}

on_keyguard() {
  # 音乐锁屏等 showWhenLocked 页面会把焦点抢走，不能只看焦点
  locked && return 0
  KG_FOCUS=$(dumpsys window 2>/dev/null | grep -m1 mCurrentFocus)
  echo "$KG_FOCUS" | grep -qE 'NotificationShade|StatusBar|Keyguard|keyguard|com.android.systemui|miui.systemui'
}

screen_xy() {
  s=$(wm size 2>/dev/null | tail -n 1 | awk '{print $3}')
  w=$(echo "$s" | cut -dx -f1); h=$(echo "$s" | cut -dx -f2)
  [ -z "$w" ] && { w=1080; h=2400; }
  echo "$((w/2)) $((h*92/100)) $((w/2)) $((h*19/100))"
}

# 开门方式：优先 wm dismiss-keyguard（约 50ms，直接把 PIN 界面拉起来），
# 比上滑手势（300ms 动画 + 等待）快得多。读不出来就默认 dismiss，
# 真的拉不起 PIN 界面时慢路径会自动改用上滑
UNLOCK_MODE=dismiss

open_dismiss() { wm dismiss-keyguard; wait_bouncer; sleep 0.3; }

# 热路径的开门动作：dismiss 后先等密码键盘真正拿到焦点，再注入；
# 有全屏音乐锁屏时，这段等待是必须的，否则 PIN 会打到音乐页面上。
open_fast() {
  # 用户已经上滑、密码页就在眼前：这里再 dismiss 会把刚出现的界面推开、抢走焦点，
  # 注入随即落空。现场表现就是「上滑后停在密码页，还得再点一下」。
  # touch 模式下跳过开门，直接进入注入。
  [ "$TRIGGER_SRC" = "touch" ] && return 0
  if [ "$UNLOCK_MODE" = "dismiss" ]; then
    wm dismiss-keyguard
    # 安卓17适配关闭时直接注入（旧方案，最快）。
    # 开启时等 BOUNCER_SETTLE 再注入。原先这里调 bouncer_ready / wait_bouncer，
    # 但该判据在所有平台上恒为真（锁屏本身就是 NotificationShade），
    # 等于没等，于是注入落在界面动画里被丢掉。改为固定最短等待，跨设备一致。
    if [ "$A17_COMPAT" = "1" ]; then
      [ "$FAST_SETTLE" != "0" ] && sleep ${BOUNCER_SETTLE:-0.1}
    fi
  else
    set -- $(screen_xy)
    input swipe $1 $2 $3 $4 300
    wait_bouncer
  fi
}
open_swipe() {
  set -- $(screen_xy)
  input swipe $1 $2 $3 $4 300
  sleep 0.6
}
open_primary() { [ "$UNLOCK_MODE" = "dismiss" ] && open_dismiss || open_swipe; }
open_alt()     { [ "$UNLOCK_MODE" = "dismiss" ] && open_swipe   || open_dismiss; }

unlock_ok() {
  log "result: $1 (total=$(($(now_ms) - T0))ms)"
  if [ "$DEBUG_TIMING" = "1" ] && [ -n "$T_INJ" ]; then
    log "timing: lock=$((T_LOCK-T0))ms presence=$((T_PRES-T_LOCK))ms inject=$((T_INJ-T_PRES))ms"
  fi
  fails=0; cooldowns=0; paused_until=0; status=ok; reason=ok
  save_state
  # 收尾：bouncer 已显示时 dismiss-keyguard 只改状态、窗口不自己退场，
  # 表现为「已解锁但画面停在密码页，得再摸一下才回桌面」。见 settle_unlock_screen。
  settle_unlock_screen
  # 延长解锁：刚刚成功解锁一次，且设备在线 → 临时关闭锁屏密码
  if [ "$EXTEND_UNLOCK" = "1" ] && [ ! -f $EXT ]; then
    ( extend_clear ) &
  fi
  # 音乐锁屏返回：放到后台，避免拖慢解锁完成时间
  [ "$MUSIC_RETURN" = "1" ] && ( music_return ) &
  return 0
}

# 解锁成功后把残留的锁屏层按下去。
# 触发条件：解锁判定已经成功（locked 为 false），但当前焦点仍在 SystemUI /
# NotificationShade / keyguard 上 —— 说明逻辑上解开了，画面上没退场。
# 连续两次都没退场才补一个 HOME，避免打断正常的解锁转场。
settle_unlock_screen() {
  [ "$A17_COMPAT" = "1" ] || return 0
  _f=$(dumpsys window 2>/dev/null | grep -m1 mCurrentFocus)
  case "$_f" in
    *NotificationShade*|*StatusBar*|*systemui*|*SystemUI*|*keyguard*|*Keyguard*) ;;
    *) return 0 ;;
  esac
  log "settle: 解锁后仍停在锁屏层，收尾一次"
  wm dismiss-keyguard
  sleep 0.12
  _f2=$(dumpsys window 2>/dev/null | grep -m1 mCurrentFocus)
  case "$_f2" in
    *NotificationShade*|*StatusBar*|*systemui*|*SystemUI*|*keyguard*|*Keyguard*)
      log "settle: 锁屏层未退场，补一次 HOME"
      input keyevent 3
      ;;
  esac
}

# 打开指定应用的启动 Activity。
# 注意：`cmd package resolve-activity -p <pkg>` 只带包名时，很多 ROM 会解析到
# IntentResolver（com.android.intentresolver/.ResolverActivity），am start 它就会弹出
# 「没有应用可执行此操作」。必须先显式带上 MAIN + LAUNCHER 才能拿到真实启动组件。
launch_app() {
  pkg=$1
  comp=$(cmd package resolve-activity --brief \
         -a android.intent.action.MAIN -c android.intent.category.LAUNCHER \
         -p "$pkg" 2>/dev/null | grep -m1 "^$pkg/" | tr -d '\r')
  if [ -n "$comp" ]; then
    if am start -n "$comp" >/dev/null 2>&1; then return 0; fi
    log "music: am start -n $comp failed, fallback"
  fi
  if am start -a android.intent.action.MAIN \
      -c android.intent.category.LAUNCHER -p "$pkg" >/dev/null 2>&1; then
    return 0
  fi
  monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 && return 0
  log "music: open $pkg failed (resolve: $(cmd package resolve-activity --brief \
      -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p "$pkg" 2>&1 | tr '\n' ' '))"
  return 1
}

# 音乐锁屏在输入密码后仍停在音乐页：优先打开指定应用，否则向右滑动一次
music_return() {
  sleep 0.6
  if [ "$MUSIC_OPEN_APP" = "1" ] && [ -n "$MUSIC_OPEN_PKG" ]; then
    if launch_app "$MUSIC_OPEN_PKG"; then
      log "music: opened $MUSIC_OPEN_PKG"
      return 0
    fi
    log "music: open $MUSIC_OPEN_PKG failed"
  fi
  [ "$MUSIC_SWIPE" = "1" ] || return 0
  sz=$(wm size 2>/dev/null | tail -n1 | awk '{print $NF}')
  w=${sz%x*}
  h=${sz#*x}
  case "$w" in ''|*[!0-9]*) w=1080;; esac
  case "$h" in ''|*[!0-9]*) h=2400;; esac
  input swipe $((w / 20)) $((h / 2)) $((w * 19 / 20)) $((h / 2)) 250
  log "music: swiped right"
}

# 慢路径：快路径失败后按 ROM 自适应上滑/关闭键盘，确认键盘在才重新注入
do_unlock_slow() {
  log "slow: keyguard still up, try open + verify"
  open_primary
  if ! on_keyguard; then
    log "skip: not on keyguard (${KG_FOCUS:-no focus})"
    status=skip; reason=not_keyguard; save_state; return
  fi
  if ! wait_keypad; then
    log "retry: keypad not ready, alternate path"
    open_alt
    if ! wait_keypad; then
      log "abort: no keypad, refuse to inject"
      status=skip; reason=no_keypad; save_state; return
    fi
  fi
  input text "$PIN_TEXT"
  if wait_unlocked; then unlock_ok "unlocked (slow)"; return; fi

  sleep 0.4
  if ! locked; then unlock_ok "unlocked (late)"; return; fi
  if ! keypad_present; then
    log "retry: keypad gone, re-check"
    sleep 0.8
    if wait_unlocked; then unlock_ok "unlocked (late)"; return; fi
    open_alt
    if ! wait_keypad; then
      log "abort: no keypad, refuse to inject"
      status=skip; reason=no_keypad; save_state; return
    fi
  fi

  dels=""; n=0; cnt=$(( ${#PIN_TEXT} + 2 ))
  while [ $n -lt $cnt ]; do dels="$dels 67"; n=$((n+1)); done
  log "retry: clear and inject again (del=$cnt)"
  input keyevent $dels
  input text "$PIN_TEXT"
  if wait_unlocked; then unlock_ok "unlocked (retry)"; return; fi

  log "result: still locked"
  reason=pin_mismatch
  fails=$((fails+1))
  if [ "$fails" -ge "$MAX_FAILS" ]; then
    cooldowns=$((cooldowns+1))
    paused_until=$(( $(date +%s) + COOLDOWN ))
    fails=0
    if [ "$cooldowns" -ge 2 ]; then
      status=disabled; reason=pin_changed
      log "FATAL: 连续两个冷却周期失败，守护已停用；请核对锁屏密码后重新部署"
      save_state
      kill $$ 2>/dev/null
      for p in $(ps -A -o PID,ARGS 2>/dev/null | grep 'logcat -b events' | grep -v grep | awk '{print $1}'); do kill $p 2>/dev/null; done
      return
    fi
    status=cooling
    log "too many failures, cooling down ${COOLDOWN}s (cycle $cooldowns)"
    log "提示：若刚改过锁屏密码，请重新部署；否则检查键盘是否被遮挡"
  else
    status=failed
  fi
  save_state
}

# ---- 延长解锁（实验性，激进手段）----
# 原理：确认设备在线并成功解锁一次后，用 locksettings 清除锁屏密码并 set-disabled true，
# 之后亮屏无需再输入；在线条件不再满足时，先连续 3 次独立判定离线（立即 → +EXT_GAP1 → +EXT_GAP2，默认 0.25s / 0.75s），
# 三次都离线才 set-pin 写回原 PIN 并 set-disabled false，避免一次瞬时误判来回震荡。
# 指纹/面容在清除时会被系统作废。
ext_pin_ok() {
  [ -s "$EXT_PIN" ] && grep -qE '^[0-9]{4,16}$' "$EXT_PIN" 2>/dev/null
}

# clear / restore / 三次确认互斥：避免「刚恢复，另一个进程又 clear」来回震荡
extend_lock_begin() {
  if [ -d $EXT_LOCK ]; then
    old=$(cat $EXT_LOCK/pid 2>/dev/null)
    ts=$(cat $EXT_LOCK/ts 2>/dev/null)
    case "$ts" in ''|*[!0-9]*) ts=0;; esac
    if [ -n "$old" ] && kill -0 "$old" 2>/dev/null \
        && [ $(( $(now_ms) - ts )) -lt 30000 ]; then
      return 1
    fi
    rm -rf $EXT_LOCK 2>/dev/null
  fi
  mkdir $EXT_LOCK 2>/dev/null || return 1
  echo $$ > $EXT_LOCK/pid 2>/dev/null
  now_ms > $EXT_LOCK/ts 2>/dev/null
  return 0
}
extend_lock_end() { rm -rf $EXT_LOCK 2>/dev/null; }

extend_clear() {
  [ "$EXTEND_UNLOCK" = "1" ] || return 1
  [ -f $EXT ] && return 0
  ext_pin_ok || { log "extend: extpin 缺失或格式错误，拒绝关闭锁屏密码"; return 1; }
  extend_lock_begin || { log "extend: 另一个恢复/清除正在进行，跳过本次清除"; return 1; }
  # 清除前复核：刚解锁完但设备已经离开时，不要关掉密码
  if ! present_ok_fast; then
    log "extend: 清除前复核已不在线，取消本次清除"
    extend_lock_end
    return 1
  fi
  EPIN=$(cat "$EXT_PIN" 2>/dev/null | tr -d '\r\n')
  if ! locksettings verify --old "$EPIN" --user 0 >/dev/null 2>&1; then
    log "extend: 旧 PIN 校验失败，拒绝关闭锁屏密码"
    extend_lock_end
    return 1
  fi
  locksettings clear --old "$EPIN" --user 0 >/dev/null 2>&1
  locksettings set-disabled true --user 0 >/dev/null 2>&1
  dis=$(locksettings get-disabled --user 0 2>/dev/null | tr -d '\r\n')
  if [ "$dis" = "true" ] || [ "$dis" = "1" ]; then
    printf '%s\n' "$(date +%s)" > $EXT
    log "extend: 锁屏密码已临时关闭（生物识别已作废；断开设备会先做三次确认再恢复）"
    extend_lock_end
    return 0
  fi
  locksettings set-pin "$EPIN" --user 0 >/dev/null 2>&1
  locksettings set-disabled false --user 0 >/dev/null 2>&1
  log "extend: 系统拒绝关闭锁屏密码（$dis），已回滚"
  extend_lock_end
  return 1
}

extend_restore() {
  [ -f $EXT ] || return 0
  ext_pin_ok || {
    log "extend: FATAL extpin 缺失，无法自动恢复；请手动解锁并在应用里重新部署"
    return 1
  }
  EPIN=$(cat "$EXT_PIN" 2>/dev/null | tr -d '\r\n')
  n=0
  while [ $n -lt 3 ]; do
    locksettings set-pin "$EPIN" --user 0 >/dev/null 2>&1
    locksettings set-disabled false --user 0 >/dev/null 2>&1
    dis=$(locksettings get-disabled --user 0 2>/dev/null | tr -d '\r\n')
    if [ "$dis" = "false" ] || [ "$dis" = "0" ]; then
      rm -f $EXT
      log "extend: 锁屏密码已恢复"
      return 0
    fi
    n=$((n+1)); sleep 0.3
  done
  log "extend: FATAL 恢复锁屏密码失败（$dis），请立刻手动设置密码"
  return 1
}

# 一次全新的现场判定，只输出 yes/no/unknown（不读缓存）
presence_now() {
  presence_refresh
  echo "${online:-no}"
}

# 连续 3 次独立判定离线才恢复密码：立即 → +EXT_GAP1 → +EXT_GAP1+EXT_GAP2。
# 默认 0 / 0.25s / 0.75s，总耗时约 0.93s（一次判定约 55ms）。
# 任何一次「在线」或「无法判定」都放弃本次恢复，避免一次偶发的空 dump 把密码写回。
# 间隔下限：三次连查（0/0）约 167ms，但已失去「时间上分散采样」的意义，
# 瞬态状态可能同时骗过三次，不建议低于 0.15 / 0.3（约 0.62s）。
extend_check_offline() {
  [ -f $EXT ] || return 0
  extend_lock_begin || { log "extend: 另一个判定/恢复正在进行，跳过"; return 1; }
  st=$(presence_now)
  if [ "$st" != "no" ]; then
    log "extend: 第 1/3 次判定 ${st}，放弃恢复"
    extend_lock_end
    return 1
  fi
  sleep ${EXT_GAP1:-0.25}
  st=$(presence_now)
  if [ "$st" != "no" ]; then
    log "extend: 第 2/3 次判定 ${st}，放弃恢复"
    extend_lock_end
    return 1
  fi
  sleep ${EXT_GAP2:-0.5}
  st=$(presence_now)
  if [ "$st" != "no" ]; then
    log "extend: 第 3/3 次判定 ${st}，放弃恢复"
    extend_lock_end
    return 1
  fi
  log "extend: 连续 3 次判定离线，恢复锁屏密码"
  _ok=0
  extend_restore && _ok=1
  extend_lock_end
  # 熄屏与密码恢复解耦：先恢复密码（有密码比没密码安全），
  # 但恢复失败时更要熄屏 —— 那是「手机没密码且屏幕还亮着」的最坏情况。
  screen_off_after_leave
  [ "$_ok" = "1" ] && return 0
  return 1
}

# 热路径复核：直接看当前焦点，跳过 policy dump（省约 30~40ms）
locked_fast() {
  # 不能只看焦点：音乐锁屏会占住焦点，把「仍然锁着」误判成「已解锁」
  locked
}

# ---- 触发方式：touch（碰一下屏幕才解）----
# 为什么不用「PIN 键盘出现」做判据：Android 17 / 澎湃 4 上没有可靠信号。
#   1) events 缓冲区不再输出 keyguard / bouncer 事件（实测整段为空，只有 auditd）
#   2) 密码锁屏是 secure window，uiautomator dump 拿不到 keyguard_pin_view
#   3) dumpsys window 的焦点在「亮屏未上滑」与「已上滑」时都是 NotificationShade
# 于是改用「用户碰了屏幕」作为等价触发：上滑出键盘必须先碰屏幕，
# 而「亮屏瞄一眼通知」不会碰 —— 正好是这个模式要防的场景。
# getevent 是阻塞读，纯事件驱动，不做轮询。
touch_dev() {
  _cache=/data/local/tmp/wu.touchdev
  if [ -s "$_cache" ]; then
    _c=$(cat "$_cache" 2>/dev/null)
    [ -n "$_c" ] && [ -c "$_c" ] && { echo "$_c"; return 0; }
  fi
  # 注意：getevent -p 的能力表输出的是十六进制编码，不是符号名 ——
  # ABS_MT_POSITION_X 在这里显示为 0035，直接 grep 符号名永远匹配不到。
  # 优先用 INPUT_PROP_DIRECT（真正的触摸屏，区别于触摸板），
  # 没有该属性时退回「含 ABS_MT 系列编码」的设备。
  _d=$(getevent -p 2>/dev/null | awk '
    /^add device /{dev=$4}
    /INPUT_PROP_DIRECT/{print dev; found=1; exit}
    /ABS \(0003\)/ && /(002f|0035|0036|0039)/{cand=dev}
    END{if (!found && cand != "") print cand}')
  [ -n "$_d" ] && [ -c "$_d" ] || return 1
  echo "$_d" > "$_cache" 2>/dev/null
  echo "$_d"
}

# 等一次「上滑」，最多 $1 秒（默认 120）。返回 0 = 用户真的上滑了。
#
# 为什么必须判方向而不只是「碰了一下」：
#   轻点屏幕也会触发解锁，等于把「碰一下」当成「我要解锁」；
#   而上滑（从锁屏往上划出 PIN 键盘）才是真的意图。两者用 Y 轴位移区分。
# getevent -l 的格式：`/dev/input/event7: EV_ABS ABS_MT_POSITION_Y 00000a1c`
#   —— 类型/代码是符号名，值是 16 进制、不带 0x。
# Y 轴向下为正：上滑 = Y 递减。取「起点 - 过程中最小值」作为位移。
# 上滑判定的位移阈值：屏幕高度的 1/SWIPE_DIV，夹在 80~400px。
# 换成分辨率比例而不是固定像素：1080 屏的 200px 和 1440 屏的 200px 手感完全不同。
swipe_th() {
  _d=${SWIPE_DIV:-12}
  case "$_d" in ''|*[!0-9]*|0) _d=12;; esac
  _th=$(( $(screen_h) / _d ))
  [ "$_th" -lt 80 ] && _th=80
  [ "$_th" -gt 400 ] && _th=400
  echo "$_th"
}

wait_swipe() {
  _td=$(touch_dev) || return 1
  _th=$(swipe_th)
  # 不用 awk 做十六进制转换：gawk 的 ("0x" v)+0 恒为 0（实测），
  # Android 上的 awk 实现也不保证支持。这里逐位转十进制，纯 POSIX。
  timeout "${1:-120}" getevent -l "$_td" 2>/dev/null | {
    down=0; start=-1; low=-1
    while read -r line; do
      case "$line" in
        *BTN_TOUCH*DOWN*) down=1; start=-1; low=-1; continue ;;
        *BTN_TOUCH*UP*)
          if [ "$down" = 1 ] && [ "$start" -ge 0 ] && [ "$low" -ge 0 ] \
             && [ $((start - low)) -ge "$_th" ]; then
            exit 0
          fi
          down=0; start=-1; low=-1; continue ;;
        *ABS_MT_POSITION_Y*) ;;
        *) continue ;;
      esac
      [ "$down" = 1 ] || continue
      v=${line##* }
      d=0; s=$v; bad=0
      while [ -n "$s" ]; do
        c=${s%"${s#?}"}; s=${s#?}
        case "$c" in
          [0-9]) n=$c ;;
          a|A) n=10 ;; b|B) n=11 ;; c|C) n=12 ;;
          d|D) n=13 ;; e|E) n=14 ;; f|F) n=15 ;;
          *) bad=1; break ;;
        esac
        d=$((d * 16 + n))
      done
      [ "$bad" = 0 ] || continue
      if [ "$start" -lt 0 ]; then start=$d; low=$d
      elif [ "$d" -lt "$low" ]; then low=$d; fi
    done
    # 流结束（超时或触摸屏消失）还没达到阈值 = 这次不算上滑
    exit 1
  }
}

# 兜底：只等「手指按下」，不判方向。仅用于触摸屏不上报 BTN_TOUCH 的机型。
wait_touch() {
  _td=$(touch_dev) || return 1
  timeout "${1:-120}" getevent -l "$_td" 2>/dev/null \
    | grep -m1 -qiE 'BTN_TOUCH[[:space:]]+DOWN|ABS_MT_TRACKING_ID[[:space:]]+0*[0-9a-e]'
}

# 屏幕高度（像素），用于把「上滑多少才算上滑」换算成与分辨率无关的比例。
# wm size 输出形如 `Physical size: 1080x2616`，失败时按 2400 估。
screen_h() {
  _ch=/data/local/tmp/wu.screenh
  if [ -s "$_ch" ]; then
    _v=$(cat "$_ch" 2>/dev/null)
    case "$_v" in ''|*[!0-9]*) ;; *) echo "$_v"; return 0;; esac
  fi
  _v=$(wm size 2>/dev/null | sed -n 's/.*: *[0-9]*x\([0-9]*\).*/\1/p' | tail -n1)
  case "$_v" in ''|*[!0-9]*) _v=2400;; esac
  echo "$_v" > "$_ch" 2>/dev/null
  echo "$_v"
}

# 触摸屏是否上报 BTN_TOUCH（0x14a）。没有这个键码的机型无法判「按下/抬起」，
# 上滑判定会失效 —— 这种情况退回「碰一下」，并写日志说明，避免默默解不了锁。
has_btn_touch() {
  _td=$(touch_dev) || return 1
  getevent -p "$_td" 2>/dev/null | grep -qiE '014a|BTN_TOUCH'
}

# 断开后熄屏：失去解锁条件后不再保持「解着、亮着」。
# input keyevent 26 是「切换」电源状态 —— 屏幕本来就黑时按一下反而会点亮，
# 所以必须先确认亮屏，否则会变成「人走了，手机却自己亮了」。
# 10 秒内只关一次：延长解锁路径与通用路径可能同时判定离开，
# 连着按两下电源键会把屏幕重新点亮，是这里最容易出的错。
# 一次「离开」只处理一次：用 wu.leave_done 标记，不靠上一轮采样值判断跳变。
# 为什么改（6.5.2）：
#   旧实现只在「上一轮 yes/unknown → 这一轮 no」时动作。只要三次确认里
#   任意一次读到 unknown，或判定途中屏幕恰好黑掉提前返回，这次离开就被跳过；
#   之后一直保持离线、再没有跳变，熄屏永久不再发生 —— 表现就是「设备断了却不熄屏」。
#   反过来，蓝牙抖动时 yes→no 反复出现，又会重复熄屏。
screen_off_after_leave() {
  [ "$SCREEN_OFF_ON_LEAVE" = "1" ] || return 0
  [ -f $LEAVE_DONE ] && return 0
  # 原子占位：--present（门铃）与兜底轮询可能同时判定「刚离开」，
  # 两边都按一次电源键会把屏幕关掉又点亮。set -C（noclobber）让创建变原子。
  (set -C; : > $LEAVE_DONE) 2>/dev/null || return 0
  _prev=$(cat /data/local/tmp/wu.scr 2>/dev/null)
  _now=$(date +%s)
  case "$_prev" in ''|*[!0-9]*) _prev=0;; esac
  if [ $((_now - _prev)) -lt 10 ]; then
    log "leave: 10 秒内已经关过一次屏，跳过"
    return 0
  fi
  if ! awake; then
    log "leave: 屏幕本来就是黑的，记为已处理"
    return 0
  fi
  echo "$_now" > /data/local/tmp/wu.scr 2>/dev/null
  log "leave: 解锁条件已丧失，主动熄屏"
  input keyevent 26
}

# 「离开」确认：连续三次判定离线才熄屏，避免蓝牙瞬断把屏幕关掉。
# 三种间隔默认 0 / 0.25s / 0.75s，合计约 0.9s。
# 判定为 yes 或 unknown 时直接返回且不写标记 —— 下一轮还会再判，
# 不会因为一次读不准就把这次离开吞掉。
leave_screen_off_check() {
  [ "$SCREEN_OFF_ON_LEAVE" = "1" ] || return 0
  [ -f $LEAVE_DONE ] && return 0
  awake || return 0
  st=$(presence_now)
  if [ "$st" != "no" ]; then
    log "leave: 第 1/3 次判定 ${st}，不熄屏"
    return 0
  fi
  sleep ${EXT_GAP1:-0.25}
  st=$(presence_now)
  if [ "$st" != "no" ]; then
    log "leave: 第 2/3 次判定 ${st}，不熄屏"
    return 0
  fi
  sleep ${EXT_GAP2:-0.5}
  st=$(presence_now)
  if [ "$st" != "no" ]; then
    log "leave: 第 3/3 次判定 ${st}，不熄屏"
    return 0
  fi
  log "leave: 连续 3 次判定离线"
  screen_off_after_leave
}

# 热路径：亮屏直接注入，不再 dismiss/滑动、不再 uiautomator dump
do_unlock() {
  # 未选择解锁条件：任何来源都不注入。这一步不论哪个触发源都要先过，
  # 防止「三个开关都关着、脚本却还在解」这种最危险的状态。
  if [ "$TRIGGER_MODE" = "none" ]; then
    [ "$QUIET_ALREADY" = "1" ] || log "skip: 未选择解锁条件（trigger_mode=none, src=$TRIGGER_SRC）"
    return
  fi
  # touch 模式：只认「用户上滑」这一个触发源，其余（亮屏事件 / 应用亮屏重试 /
  # 启动时补解 / WiFi 事件）一律跳过。放在最前面，连一次 dumpsys 都不浪费。
  if [ "$TRIGGER_MODE" = "touch" ] && [ "$TRIGGER_SRC" != "touch" ]; then
    [ "$QUIET_ALREADY" = "1" ] || log "skip: touch 模式，等用户上滑（src=$TRIGGER_SRC）"
    return
  fi
  # power 模式：只认「电源键点亮屏幕」这一次唤醒；
  # WiFi 事件、应用亮屏重试、启动时补解、兜底轮询一律跳过。
  if [ "$TRIGGER_MODE" = "power" ] && [ "$TRIGGER_SRC" != "power" ]; then
    [ "$QUIET_ALREADY" = "1" ] || log "skip: power 模式，只认电源键唤醒（src=$TRIGGER_SRC）"
    return
  fi
  T0=$(now_ms); T_INJ=""
  if [ -z "$PIN_TEXT" ]; then
    log "abort: pin file missing ($PIN_FILE)"
    status=skip; reason=no_pin; save_state; return
  fi
  # 延长解锁：已延长且仍在可信状态 → 无需再注入；失去可信状态 → 三次确认后才恢复密码
  if [ -f $EXT ]; then
    if present_ok_fast; then
      [ "$QUIET_ALREADY" = "1" ] || log "extend: active, skip injection"
      return
    fi
    if extend_check_offline; then
      log "extend: 三次确认离线，密码已恢复，继续常规注入"
    else
      [ "$QUIET_ALREADY" = "1" ] || log "extend: 复核后仍在线/未知，本次不注入"
      return
    fi
  fi
  # 息屏/口袋模式时注入没有意义；POCKET_GUARD=1 才多花一次 dumpsys
  if [ "$POCKET_GUARD" = "1" ] && ! awake; then log "skip: display off"; return; fi
  if ! locked; then
    # 默认跳过：亮屏时设备本来就没锁，再注入 PIN 只会干扰正常使用。
    # 关掉这个开关则强制注入一次（部分 ROM 的锁定状态上报不准时可用）。
    if [ "$SKIP_WHEN_UNLOCKED" = "1" ]; then
      [ "$QUIET_ALREADY" = "1" ] || log "skip: already unlocked"
      return
    fi
    log "note: already unlocked, forced injection (SKIP_WHEN_UNLOCKED=0)"
  fi
  T_LOCK=$(now_ms)
  log "trigger: $TRIGGER_SRC"
  # SIM PIN 界面绝不能注入手机 PIN，否则可能锁卡；默认关闭，只有设置里开启才检查
  if [ "$SIM_GUARD" = "1" ] && sim_locked; then
    log "skip: sim locked ($st), refuse to inject"
    status=skip; reason=sim_locked; save_state; return
  fi
  if ! present_ok_fast; then
    log "skip: 解锁条件不满足（已启用设备未全部/任一在线，或 WiFi 不满足）"
    return
  fi
  T_PRES=$(now_ms)
  if ! rssi_ok; then return; fi

  # 先把 PIN 键盘拉起来再输入；dismiss 比上滑动画快，input 启动时间正好当缓冲
  open_fast
  mark_shot
  input text "$PIN_TEXT"
  T_INJ=$(now_ms)

  # 快速确认：正常情况 0.3~0.5 秒内就解开，热路径耗时基本不变
  n=0
  while [ $n -lt 6 ]; do
    locked_fast || { T_VER=$(now_ms); unlock_ok "unlocked"; return; }
    sleep 0.08; n=$((n+1))
  done
  # 下面两段是 6.5.2 加的自愈，只在快速确认失败后才走，不影响正常解锁耗时。
  # 前提：画面确实还停在锁屏。否则 PIN 与删除键会落到刚解开的应用输入框里。
  _kg=0
  case "$(dumpsys window 2>/dev/null | grep -m1 mCurrentFocus)" in
    *NotificationShade*|*StatusBar*|*systemui*|*SystemUI*|*keyguard*|*Keyguard*) _kg=1;;
  esac
  # 一、密码页已填满但系统没有提交（部分 ROM 不按位数自动确认），补一次回车。
  #     锁屏上回车没有其它副作用；密码不对时只多计一次失败。
  if [ "$_kg" = "1" ] && [ "${CONFIRM_ENTER:-1}" = "1" ]; then
    log "inject: 未解开，补一次回车"
    input keyevent 66
    n=0
    while [ $n -lt 4 ]; do
      locked_fast || { T_VER=$(now_ms); unlock_ok "unlocked"; return; }
      sleep 0.08; n=$((n+1))
    done
    case "$(dumpsys window 2>/dev/null | grep -m1 mCurrentFocus)" in
      *NotificationShade*|*StatusBar*|*systemui*|*SystemUI*|*keyguard*|*Keyguard*) _kg=1;;
      *) _kg=0;;
    esac
  fi
  # 二、注入早于密码页就绪，数字根本没进输入框（bouncer_ready 只认
  #     SystemUI 焦点，澎湃上「锁屏还没上滑」也算就绪）。清空后重打一次：
  #     先按 位数+2 次删除键，空输入框按删除键没有副作用。
  if [ "$_kg" = "1" ] && [ "${RETYPE_ON_MISS:-1}" = "1" ]; then
    # 三、先轻点一次空白。亮屏后立刻开门时系统还在切换界面，注入的按键会被
    #     直接丢掉；一次真实触摸能让密码页真正拿到焦点，之后重打的数字才会被接收。
    #     现场实测：卡住时手动点一下屏幕，密码随即被接受并完成解锁。
    #     坐标取屏幕中上部空白：避开顶部通知栏（8% 以内），也避开密码圆点附近的
    #     可点区域与下方数字键盘（62% 以下）。36% 在部分机型上已贴近圆点，改为 30%。
    if [ "${TAP_TO_FOCUS:-1}" = "1" ]; then
      _sz=$(wm size 2>/dev/null | tail -n1 | awk '{print $NF}')
      _tw=${_sz%x*}; _th=${_sz#*x}
      case "${_tw}${_th}" in ''|*[!0-9]*) _tw=1080; _th=2400;; esac
      log "inject: 轻点空白，让密码页拿到焦点"
      input tap $((_tw / 2)) $((_th * 30 / 100)) 2>/dev/null
      sleep 0.15
    fi
    _i=0
    while [ $_i -lt $(( ${#PIN_TEXT} + 2 )) ]; do input keyevent 67; _i=$((_i+1)); done
    sleep 0.2
    log "inject: 输入框未收到密码，清空后重打"
    input text "$PIN_TEXT"
    n=0
    while [ $n -lt 12 ]; do
      locked_fast || { T_VER=$(now_ms); unlock_ok "unlocked"; return; }
      sleep 0.1; n=$((n+1))
    done
  fi
  [ "$DEBUG_TIMING" = "1" ] && log "timing: lock=$((T_LOCK-T0))ms presence=$((T_PRES-T_LOCK))ms inject=$((T_INJ-T_PRES))ms"
  # 应用亮屏触发会每 1 秒左右重试一次。第一次往往落在键盘动画开始前，
  # 注入会被丢掉；这时不要进 10 秒慢路径占住互斥锁，立即返回让下一次重试接手。
  if [ "$TRIGGER_SRC" = "app" ]; then
    status=skip; reason=fast_miss; save_state
    log "result: still locked (app retry)"
    return
  fi
  do_unlock_slow
}

# ---- 命令行开关 ----
load_state
case "$1" in
  --pause)
    n=${2:-3600}
    case "$n" in ''|*[!0-9]*) n=3600;; esac
    pause_until=$(( $(date +%s) + n ))
    status=paused; reason=brief_pause
    save_state
    log "paused ${n}s (until $pause_until)"
    echo "paused ${n}s"
    exit 0
    ;;
  --resume)
    pause_until=0
    [ "$status" = "paused" ] && { status=ok; reason=ok; }
    save_state
    log "resume"
    echo "resumed"
    exit 0
    ;;
  --unlock)
    # 应用亮屏广播触发：一次性执行，不依赖常驻守护是否活着
    now=$(date +%s)
    [ "$status" = "disabled" ] && exit 0
    if [ "$pause_until" -gt "$now" ] || [ "$paused_until" -gt "$now" ]; then
      exit 0
    fi
    TRIGGER_SRC=app
    QUIET_ALREADY=1
    do_unlock_guarded
    exit 0
    ;;
  --present)
    # 应用调用。带第二个参数 track 表示「应用正在监听蓝牙事件」，缓存可长期信任；
    # 不带参数只刷新内容、保留原有登记状态（息屏预热用）
    presence_refresh ${2:-}
    # 延长解锁：缓存说不在线不直接写回密码；连续 3 次独立判定都离线才算真的离开
    if [ -f $EXT ]; then
      extend_check_offline || true
    elif [ "$online" = "yes" ]; then
      # 条件恢复：允许下一次离开再熄屏
      rm -f $LEAVE_DONE
    elif [ "$online" = "no" ]; then
      # 收到一次「离线」就按整条件复核，不再和上一轮比较：
      # 标记文件保证同一次离开只熄一次屏，三次确认挡掉蓝牙瞬断。
      leave_screen_off_check || true
    fi
    cat $PRESENT 2>/dev/null
    exit 0
    ;;
  --extend-restore)
    extend_restore
    echo "extend restored"
    exit 0
    ;;
  --untrack)
    # 应用监听不了蓝牙（没授权 / 注册失败）时调用：撤销登记，
    # 之后亮屏一律现查，宁可慢也不拿过期缓存去解锁
    if [ -f $PRESENT ]; then
      ts=0; online=no; src=none; hit=0; total=0
      . $PRESENT
      echo "ts=${ts:-0} online=$online src=$src hit=${hit:-0} total=${total:-0} track=0" > $PRESENT.tmp$TMP \
        && mv -f $PRESENT.tmp$TMP $PRESENT
    fi
    exit 0
    ;;
  --bench)
    # 定位瓶颈：每个关键命令的真实耗时
    i=0
    while [ $i -lt 3 ]; do
      t=$(now_ms); dumpsys bluetooth_manager >/dev/null 2>&1
      echo "bluetooth_manager : $(( $(now_ms) - t ))ms"
      t=$(now_ms); dumpsys window policy >/dev/null 2>&1
      echo "window policy     : $(( $(now_ms) - t ))ms"
      t=$(now_ms); dumpsys power >/dev/null 2>&1
      echo "power             : $(( $(now_ms) - t ))ms"
      t=$(now_ms); dumpsys wifi >/dev/null 2>&1
      echo "wifi              : $(( $(now_ms) - t ))ms"
      t=$(now_ms); uiautomator dump /data/local/tmp/wu.bench.ui >/dev/null 2>&1
      echo "uiautomator dump  : $(( $(now_ms) - t ))ms"
      t=$(now_ms); input --help >/dev/null 2>&1
      echo "input (spawn)     : $(( $(now_ms) - t ))ms"
      i=$((i+1))
    done
    exit 0
    ;;
esac

if [ "$1" = "--check" ]; then
  t=$(now_ms)
  watch_online >/dev/null && online=yes || online=no
  bt_ms=$(( $(now_ms) - t ))
  cur=$(wifi_state)
  own=$(printf '%s' "$cur" | cut -d'|' -f1)
  cur_b=$(printf '%s' "$cur" | cut -d'|' -f2)
  cur_s=$(printf '%s' "$cur" | cut -d'|' -f3)
  wtr=no
  wifi_trusted && wtr=yes
  mac=$(awk '{print $1}' $HIT 2>/dev/null | sed 's/(.*//')
  if [ -z "$mac" ]; then
    firstkw=$(echo "$WATCH_NAME" | cut -d, -f1)
    mac=$(match_line "$firstkw" | awk '{print $1}' | sed 's/(.*//')
  fi
  load_state
  left=$((${paused_until:-0} - $(date +%s)))
  [ "$left" -lt 0 ] && left=0
  pleft=$((${pause_until:-0} - $(date +%s)))
  [ "$pleft" -lt 0 ] && pleft=0
  if [ -n "$TARGETS" ]; then
    echo "targets     : $(enabled_targets | wc -l) 启用 / $(echo "$TARGETS" | tr ';' '\n' | grep -c '^[01]|') 全部"
  else
    echo "watch_name  : ${WATCH_NAME:-（用 MAC 末四位）}"
  fi
  echo "watch_mode  : ${WATCH_MODE:-any}"
  echo "watch_hit   : ${WATCH_HIT:-0}/${WATCH_TOTAL:-0}"
  echo "match_mac   : ${mac:-未匹配到设备}"
  echo "watch_online: $online"
  echo "bt_check_ms : ${bt_ms}ms"
  echo "rssi        : $(rssi_value)"
  echo "rssi_min    : ${RSSI_MIN:-0}"
  echo "wifi_unlock : ${WIFI_UNLOCK:-0}"
  echo "wifi_required: ${WIFI_REQUIRED:-0}"
  echo "sim_guard   : ${SIM_GUARD:-0}"
  echo "wifi_ssid   : ${own:-（未连接）}"
  echo "wifi_bssid  : ${cur_b:-（未知）}"
  echo "wifi_sec    : ${cur_s:-?}"
  echo "wifi_trusted: $wtr"
  echo "presence_live: ${PRESENCE_LIVE:-0}"
  echo "a17_compat  : ${A17_COMPAT:-1}"
  echo "trigger_mode: ${TRIGGER_MODE:-none}"
  echo "wake_reason : $(wake_reason)（1=电源键 2=通知 3=手势 5=插电；空=系统未提供）"
  echo "screen_off  : ${SCREEN_OFF_ON_LEAVE:-0} (1 = 失去解锁条件后熄屏)"
  echo "leave_done  : $([ -f $LEAVE_DONE ] && echo yes || echo no) (yes = 本次离开已处理，条件恢复后自动清)"
  echo "inject_fix  : confirm_enter=${CONFIRM_ENTER:-1} retype_on_miss=${RETYPE_ON_MISS:-1} tap_to_focus=${TAP_TO_FOCUS:-1}"
  echo "bouncer_wait: ${BOUNCER_SETTLE:-0.1}s (拉起密码页后、注入前的最短等待；上滑模式跳过)"
  echo "swipe_div   : ${SWIPE_DIV:-12} (阈值 $(swipe_th)px / 屏高 $(screen_h))"
  echo "touch_dev   : $(touch_dev 2>/dev/null || echo 不可用)"
  echo "touch_btn   : $(has_btn_touch 2>/dev/null && echo yes || echo no)"
  echo "protect     : ${PROTECT_ENABLED:-0} (mac_strict=${MAC_STRICT:-1} fallback=${MAC_NAME_FALLBACK:-0} bssid=${WIFI_BIND_BSSID:-1} allow_open=${WIFI_ALLOW_OPEN:-0})"
  echo "identity    : $(cat $IDENT 2>/dev/null | head -n1)"
  echo "extended    : $([ -f $EXT ] && echo yes || echo no)"
  echo "extend_pin  : $(ext_pin_ok && echo ok || echo missing)"
  echo "locked      : $(locked && echo yes || echo no)"
  echo "awake       : $(awake && echo yes || echo no)"
  echo "pin_len     : ${#PIN_TEXT}"
  echo "status      : $status"
  echo "reason      : $reason"
  echo "cooldowns   : $cooldowns"
  echo "cooldown_in : ${left}s"
  echo "pause_in    : ${pleft}s"
  exit 0
fi

# 原子目录锁：mkdir 成功才算抢到；旧式 wu.lock 只作为兼容展示
if [ -d $LOCKDIR ]; then
  old=$(cat $LOCKDIR/pid 2>/dev/null)
  if [ -n "$old" ] && kill -0 "$old" 2>/dev/null; then
    log "already running (pid $old)"; exit 0
  fi
  rm -rf $LOCKDIR 2>/dev/null
fi
mkdir $LOCKDIR 2>/dev/null || { log "already running (lockdir), exit"; exit 0; }
echo $$ > $LOCKDIR/pid
echo $$ > $LOCK

# 抢到锁后清掉上一次守护留下的孤儿：mksh 会为 logcat|while 管道 fork 一个
# 「长得和主进程一样」的子 shell，老版本用 ps 判断重复会把它误当成守护。
# 只清理 NF==3 的常驻脚本进程（--present/--check 等一次性调用有参数，不误杀）。
for p in $(ps -A -o PID,ARGS 2>/dev/null | grep -v grep \
  | awk -v me=$$ 'NF == 3 && $2 ~ /^(sh|\/system\/bin\/sh|\/bin\/sh)$/ \
      && $3 ~ /(^|\/)wu-daemon\.sh$/ && $1 != me {print $1}'); do
  kill -9 $p 2>/dev/null
done
for p in $(ps -A -o PID,ARGS 2>/dev/null | grep 'logcat -b events' | grep -v grep | awk '{print $1}'); do
  kill -9 $p 2>/dev/null
done

load_state
last=0
log "daemon started (pid $$) status=$status mode=${WATCH_MODE:-any} rssi_min=${RSSI_MIN:-0} wifi_unlock=${WIFI_UNLOCK:-0} wifi_required=${WIFI_REQUIRED:-0} sim_guard=${SIM_GUARD:-0} protect=${PROTECT_ENABLED:-0} extend=${EXTEND_UNLOCK:-0} presence_live=${PRESENCE_LIVE:-0} a17=${A17_COMPAT:-1} trigger=${TRIGGER_MODE:-none} offleave=${SCREEN_OFF_ON_LEAVE:-0}"
if [ "$status" = "disabled" ]; then
  log "state=disabled, refuse to start；请核对密码后重新部署"
  rm -rf $LOCKDIR 2>/dev/null
  rm -f $LOCK
  exit 0
fi

# 延长解锁安全兜底：重启/开机后若还残留「密码已关闭」状态，
# 但功能已关闭或 extpin 丢失，立刻恢复，避免手机长期处于无锁状态
if [ -f $EXT ]; then
  if [ "$EXTEND_UNLOCK" != "1" ] || ! ext_pin_ok; then
    log "extend: 启动时发现残留延长状态（功能关闭或 extpin 缺失），立即恢复密码"
    extend_restore
  elif ! present_ok_fast; then
    log "extend: 启动时判定不在线，进入三次确认"
    extend_check_offline || true
  fi
fi

# 启动时刷新一次在线缓存；之后主要由应用收到「蓝牙连接/断开广播」时调用 --present 维护。
# 但广播不可靠（国产 ROM 会拦、应用可能被冻结），所以下面还有一条「离开检测」兜底轮询——
# 它只在屏幕亮着（或延长解锁生效）时才查，屏幕上黑着就睡。
( presence_refresh ) >/dev/null 2>&1 &

now=$(date +%s)
if [ "$pause_until" -gt "$now" ]; then
  log "paused (until $pause_until), skip startup unlock"
elif [ "$paused_until" -gt "$now" ]; then
  log "cooling down (until $paused_until), skip startup unlock"
elif awake && locked && present_ok_fast; then
  last=$now; TRIGGER_SRC=start; do_unlock_guarded
fi

# Android 17 / HyperOS 4 起系统不再输出 power_screen_state 事件，logcat 监听会一直空转；
# 应用在后台时收不到 ACTION_SCREEN_ON（HyperOS 会拦），也不能只靠应用。
# 这里用一次 dumpsys window policy 同时取亮屏和锁屏状态，低频轮询兜底。
# 只在确实需要的 ROM 上开启：policy 里还有 mIsShowing 的老系统沿用 logcat 事件，
# 不必每 0.9 秒跑一次 dumpsys 白耗电。
# 轮询进程始终存在，但 A17_COMPAT=0 时只空转不查询，方便在应用里开关后立即生效。
POLL_NEEDED=0
dumpsys window policy 2>/dev/null | grep -q 'mIsShowing' || POLL_NEEDED=1
if [ "$POLL_NEEDED" = "1" ]; then
(
  last_on=""
  while :; do
    load_state
    reload_conf
    if [ "$A17_COMPAT" != "1" ]; then
      last_on=""
      sleep 1.5
      continue
    fi
    [ "$status" = "disabled" ] && exit 0
    p=$(dumpsys window policy 2>/dev/null)
    case "$p" in
      *interactiveState=INTERACTIVE_STATE_AWAKE*) on=1 ;;
      *) on=0 ;;
    esac
    if [ "$on" = "1" ]; then
      if [ "$last_on" != "1" ]; then
        last_on=1
        now=$(date +%s)
        if [ "$pause_until" -le "$now" ] && [ "$paused_until" -le "$now" ]; then
          case "$p" in
            *showing=true*)
              reload_conf
              # power 模式：只有当这次亮屏来自电源键才注入；否则这一次亮屏直接放弃
              # （连重试也不做，避免在「抬手亮屏」上反复试）
              if [ "$TRIGGER_MODE" = "power" ]; then
                if ! wake_by_power; then
                  continue
                fi
                TRIGGER_SRC=power
              else
                TRIGGER_SRC=fallback
              fi
              QUIET_ALREADY=0
              do_unlock_guarded
              # 失败后再补两次
              n=0
              while [ $n -lt 2 ] && locked; do
                sleep 0.6; do_unlock_guarded; n=$((n+1))
              done
              ;;
          esac
        fi
      fi
    else
      last_on=0
    fi
    sleep 0.9
  done
) &
fi

# touch 触发模式：常驻监听触摸屏，只有用户「上滑」才解锁。
# 进程始终存在但 TRIGGER_MODE 不是 touch 时只空转，方便在应用里改了开关后即时生效。
(
  warned=0
  swipe=1
  while :; do
    load_state
    reload_conf
    if [ "$TRIGGER_MODE" != "touch" ]; then
      warned=0
      swipe=1
      sleep 2
      continue
    fi
    if ! td=$(touch_dev); then
      if [ "$warned" = "0" ]; then
        log "touch: 找不到触摸屏设备，暂时只靠亮屏触发"
        warned=1
      fi
      sleep 10
      continue
    fi
    if [ "$warned" = "1" ]; then
      log "touch: 触摸屏 $td 可用"
      warned=0
    fi
    # 有 BTN_TOUCH 才能判「按下 / 抬起」，才谈得上判上滑方向；
    # 老机型或特殊触摸屏没有这个键码时退回「碰一下」，否则会永远解不了锁。
    if ! has_btn_touch; then
      if [ "$swipe" != "0" ]; then
        log "touch: 触摸屏不上报 BTN_TOUCH，无法判上滑方向，退回「碰一下」触发"
        swipe=0
      fi
    elif [ "$swipe" != "1" ]; then
      log "touch: 触摸屏可用，恢复「必须上滑」触发"
      swipe=1
    fi
    # 最多阻塞 120 秒后重来一次，让开关切换最多 2 分钟内生效
    if [ "$swipe" = "1" ]; then
      wait_swipe 120
    else
      wait_touch 120
    fi
    if [ $? -eq 0 ]; then
      load_state
      reload_conf
      [ "$TRIGGER_MODE" = "touch" ] || continue
      [ "$status" = "disabled" ] && exit 0
      now=$(date +%s)
      [ "$pause_until" -gt "$now" ] && continue
      [ "$paused_until" -gt "$now" ] && continue
      # 只有「亮着屏 + 还锁着」时上滑才算「想解锁」；黑屏误触直接忽略
      awake || continue
      locked || continue
      TRIGGER_SRC=touch
      QUIET_ALREADY=0
      do_unlock_guarded
      # 吃掉同一次上滑剩下的 MOVE / UP 事件，避免连开多次
      sleep 0.6
    fi
  done
) &

# 离开检测兜底：不依赖广播，自己确认「解锁条件是否仍然成立」。
# 为什么需要它：主路径是「蓝牙断开广播 → 应用 → --present」，但国产 ROM
# 经常拦掉 ACL_DISCONNECTED（广播丢了、应用被冻结、Shizuku 掉了），
# 表现就是「走了却不熄屏」，而解锁本身照常工作（守护是常驻的）。
# 这里自带一条不依赖应用的通路：屏幕亮着才查，屏幕黑了就睡，开销可忽略。
# 延长解锁期间必须照看（屏幕黑着也要把密码写回去），所以那种情况不睡。
# 判定依据始终是「整体解锁条件」（全部启用设备 + WiFi 规则），
# 不是「某台设备断了」——一次 presence_now 就把多设备与 WiFi 一起算完。
(
  while :; do
    load_state
    reload_conf
    [ "$status" = "disabled" ] && exit 0
    _ext=0
    [ -f $EXT ] && _ext=1
    if [ "$SCREEN_OFF_ON_LEAVE" != "1" ] && [ "$_ext" != "1" ]; then
      rm -f $LEAVE_DONE; sleep 6; continue
    fi
    # 非延长解锁场景：屏幕黑着时熄屏没有意义，直接睡过去。
    # 同时把「本次离开」记为已处理：否则用户亮屏的瞬间会因条件仍不满足
    # 被立刻熄屏，看起来像手机自己在关屏。
    if [ "$_ext" != "1" ] && ! awake; then
      [ -f $LEAVE_DONE ] || : > $LEAVE_DONE
      sleep 6; continue
    fi
    cur=$(presence_now)
    case "$cur" in
      yes)
        # 条件恢复：允许下一次离开再熄屏
        rm -f $LEAVE_DONE
        ;;
      unknown)
        # 读不准就不下结论：不写标记，下一轮再判
        ;;
      no)
        if [ "$_ext" = "1" ]; then
          extend_check_offline || true
        else
          leave_screen_off_check || true
        fi
        ;;
    esac
    # 还没处理完（unknown / 三次确认被否）就快查；处理完再退回慢查，
    # 只为了发现「设备又回来了」以便清掉标记。
    if [ "$cur" = "no" ] && [ -f $LEAVE_DONE ]; then sleep 20; else sleep 6; fi
  done
) &

while :; do
  # -T 1：最多回放缓冲区里最后 1 条，避免重启时把历史亮屏事件全部重放；
  # -v epoch + 时间过滤：丢掉启动前的事件，防止息屏状态下去注入 PIN
  run_ts=$(date +%s)
  logcat -b events -s power_screen_state,wifi_network_state_changed -T 1 -v epoch 2>/dev/null \
    | while read -r line; do
    line="${line#"${line%%[! ]*}"}"
    ets=${line%% *}; eint=${ets%%.*}
    case "$eint" in ''|*[!0-9]*) eint=0;; esac
    if [ "$eint" -gt 0 ] && [ "$eint" -lt $((run_ts - 1)) ]; then continue; fi
    case "$line" in
      *power_screen_state*"[1,"*) ev=screen ;;
      *power_screen_state*"[0,"*) ev=screen_off ;;
      *wifi_network_state_changed*) ev=wifi ;;
      *) continue ;;
    esac
    # 息屏不参与防抖：否则「锁屏后 2 秒内又亮屏」会被上一次事件吞掉
    if [ "$ev" = "screen_off" ]; then last=0; continue; fi
    load_state
    reload_conf
    if [ "$status" = "disabled" ]; then
      log "state=disabled, stop daemon"
      kill $$ 2>/dev/null
      for p in $(ps -A -o PID,ARGS 2>/dev/null | grep 'logcat -b events' | grep -v grep | awk '{print $1}'); do kill $p 2>/dev/null; done
      continue
    fi
    now=$(date +%s)
    if [ "$pause_until" -gt "$now" ]; then
      log "paused, skip (left $((pause_until-now))s)"
      continue
    fi
    # 亮屏事件本来就不会连发，用 2 秒短防抖即可；长防抖只留给 WiFi 触发，
    # 否则「锁屏后 6 秒内又亮屏」会被直接吞掉（表现为偶发不解锁）
    if [ "$ev" = "screen" ]; then deb=2; else deb=$DEBOUNCE; fi
    [ $((now - last)) -lt $deb ] && continue
    last=$now
    case "$ev" in
      wifi)
        # WiFi 没被用于解锁时不因 WiFi 事件触发，省一次 dumpsys
        [ "$WIFI_UNLOCK" = "1" ] || [ "$WIFI_REQUIRED" = "1" ] || continue
        wifi_trusted || continue
        awake || continue
        locked || continue
        log "trigger: 连上可信 WiFi $(wifi_ssid)"
        TRIGGER_SRC=wifi
        ;;
      screen)
        log "event: screen on"
        TRIGGER_SRC=screen
        # power 模式：旧系统走这条事件通道，同样要求「本次亮屏来自电源键」
        if [ "$TRIGGER_MODE" = "power" ]; then
          wake_by_power || continue
          TRIGGER_SRC=power
        fi
        ;;
    esac
    if [ "$paused_until" -gt 0 ] && [ "$now" -lt "$paused_until" ]; then
      log "cooling down, skip (left $((paused_until-now))s)"
      continue
    fi
    do_unlock_guarded
  done
  log "logcat exited, restart in 1s"
  sleep 1
done
