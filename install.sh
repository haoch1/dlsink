#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

RUN_TIME="${RUN_TIME:-03:00}"
CRON_TIME="${CRON_TIME:-}"
SIZE_GB="${SIZE_GB:-${DEFAULT_GB:-5}}"
RATE_MBPS="${RATE_MBPS:-${DEFAULT_MBPS:-20}}"
BIN_PATH=/usr/local/bin/dlsink

die() { echo "$*" >&2; exit 1; }
(( EUID == 0 )) || die "请使用 root 权限运行"
(( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4) )) || die "需要 Bash 4.4 或更新版本"
case ${1:-} in
  uninstall|--uninstall) uninstall=1 ;;
  '') uninstall=0 ;;
  *) die "用法: bash install.sh [uninstall]" ;;
esac
for tool in awk crontab flock; do
  command -v "$tool" >/dev/null || die "缺少 $tool"
done

# 安装和运行共用校验。保留旧版本的 GiB 计量，速率直接换算成字节/秒。
limits() {
  local decimal='^([0-9]+([.][0-9]+)?|[.][0-9]+)$'
  [[ $1 =~ $decimal && $2 =~ $decimal ]] || return 1
  awk -v g="$1" -v m="$2" 'BEGIN {
    bytes = g * 1073741824; rate = m * 125000
    if (bytes < 1 || bytes > 9007199254740991 || m < 0.01 || rate > 2147483647) exit 1
    printf "%.0f %.0f\n", bytes, rate
  }'
}

# 只移除本脚本生成的任务（兼容旧版），读表失败时保留原配置。
tmp=$(mktemp -d "${BIN_PATH%/*}/.dlsink.XXXXXXXX")
trap 'rm -f "$tmp"/{old,err,cron,bin,previous}; rmdir "$tmp"' EXIT
if ! crontab -l >"$tmp/old" 2>"$tmp/err"; then
  [[ ! -s $tmp/old && $(<"$tmp/err") == "no crontab for root" ]] ||
    { cat "$tmp/err" >&2; die "无法读取 crontab，已取消操作"; }
fi
awk -v bin="$BIN_PATH" '
  NF == 9 && $1 !~ /^#/ && $6 == bin && $7 == "--bg" && $8 == ">/dev/null" && $9 == "2>&1" { next }
  { print }
' "$tmp/old" >"$tmp/cron"

if (( uninstall )); then
  if [[ -x $BIN_PATH ]]; then "$BIN_PATH" stop; fi
  if ! cmp -s "$tmp/old" "$tmp/cron"; then crontab - <"$tmp/cron"; fi
  rm -f "$BIN_PATH"
  echo "dlsink 已卸载"
  exit 0
fi

command -v curl >/dev/null || die "缺少 curl"
limits "$SIZE_GB" "$RATE_MBPS" >/dev/null || die "流量或速率无效，请输入正数，速率至少 0.01 Mbps"

USE_BJ_TIME=0
if [[ -z "${CRON_TIME}" ]]; then
  if [[ ! "${RUN_TIME}" =~ ^([0-9]{1,2}):([0-9]{2})$ ]]; then
    echo "时间格式无效：RUN_TIME(${RUN_TIME}) 请使用 24 小时制 HH:MM（如 03:00）"
    exit 1
  fi
  BJ_H=$((10#${BASH_REMATCH[1]}))
  BJ_M=$((10#${BASH_REMATCH[2]}))
  if (( BJ_H > 23 || BJ_M > 59 )); then
    echo "时间超出范围：RUN_TIME(${RUN_TIME}) 应在 00:00 ~ 23:59 之间"
    exit 1
  fi

  # 自动将北京时间（UTC+8）换算为当前服务器时区的 cron，无需改动系统全局时区
  SRV_TZ=$(date +%z)
  TZ_SIGN="${SRV_TZ:0:1}"
  TZ_OFF=$((10#${SRV_TZ:1:2} * 60 + 10#${SRV_TZ:3:2}))
  if [[ "${TZ_SIGN}" == "-" ]]; then
    TZ_OFF=$((-TZ_OFF))
  fi
  LOCAL_TOTAL=$(( (BJ_H * 60 + BJ_M - 480 + TZ_OFF + 2880) % 1440 ))
  CRON_TIME="$((LOCAL_TOTAL % 60)) $((LOCAL_TOTAL / 60)) * * *"
  USE_BJ_TIME=1
else
  [[ $CRON_TIME != *$'\n'* && $CRON_TIME =~ ^[a-zA-Z0-9*/,?-]+([[:blank:]]+[a-zA-Z0-9*/,?-]+){4}$ ]] ||
    die "CRON_TIME 必须是单行五段 cron 表达式"
fi
printf '%s %s --bg >/dev/null 2>&1\n' "$CRON_TIME" "$BIN_PATH" >>"$tmp/cron"

cat >"$tmp/bin" <<EOF
#!/usr/bin/env bash
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
DEFAULT_GB="$SIZE_GB"
DEFAULT_MBPS="$RATE_MBPS"
EOF
declare -f limits >>"$tmp/bin"
cat >>"$tmp/bin" <<'EOF'

# 仅识别持有本脚本描述符的后台 Bash，避免按命令行子串误杀。
worker() {
  local fd pid args
  for fd in /proc/[0-9]*/fd/9; do
    [[ $fd -ef $0 ]] || continue
    pid=${fd#/proc/}
    pid=${pid%%/*}
    mapfile -d '' -t args 2>/dev/null <"/proc/$pid/cmdline" || continue
    [[ ${args[0]##*/} == bash && ${args[1]} -ef $0 && ${args[2]} == --bg ]] || continue
    echo "$pid"
    return
  done
}

usage="用法: dlsink [流量GiB|-] [速率Mbps|-] | status | stop | config"
case ${1:-} in
  status|stop)
    pid=$(worker)
    if [[ -z $pid ]]; then
      echo "dlsink 当前未运行"
    elif [[ $1 == status ]]; then
      echo "dlsink 正在后台运行（PID: $pid）"
    else
      kill -TERM "$pid" || exit 1
      flock -w 5 "$0" true || { echo "等待任务停止超时" >&2; exit 1; }
      echo "已停止 dlsink 任务"
    fi
    exit 0 ;;
  config)
    echo "默认流量 $DEFAULT_GB GiB，限速 $DEFAULT_MBPS Mbps"
    crontab -l 2>/dev/null | awk -v bin="$0" '$6 == bin && $7 == "--bg" { print "本机 cron:", $1,$2,$3,$4,$5 }'
    exit 0 ;;
  -h|--help|help)
    echo "$usage"
    exit 0 ;;
  --bg) bg=1; shift ;;
  *) bg=0 ;;
esac

SIZE_GB="${1:-$DEFAULT_GB}"
RATE_MBPS="${2:-$DEFAULT_MBPS}"
[[ $SIZE_GB == - ]] && SIZE_GB=$DEFAULT_GB
[[ $RATE_MBPS == - ]] && RATE_MBPS=$DEFAULT_MBPS
if (( $# > 2 )) || ! read -r TARGET RATE < <(limits "$SIZE_GB" "$RATE_MBPS"); then
  echo "$usage" >&2
  exit 1
fi

# 前台获得的锁随文件描述符传给后台，cron 直接启动时自行加锁。
if [[ ! /proc/$$/fd/9 -ef $0 ]]; then exec 9<"$0" || exit 1; fi
flock -n 9 || { echo "已有 dlsink 任务，跳过"; exit 0; }
trap '' HUP
if (( ! bg )); then
  launch=()
  if command -v setsid >/dev/null; then launch=(setsid); fi
  "${launch[@]}" "$0" --bg "$SIZE_GB" "$RATE_MBPS" </dev/null >/dev/null 2>&1 &
  echo "已在后台启动：目标 $SIZE_GB GiB，限速 $RATE_MBPS Mbps（PID: $!）"
  exit 0
fi

# read 可立即响应停止信号。停止时一并结束当前 curl 或 sleep。
trap 'if [[ -n $! ]]; then kill "$!" 2>/dev/null; wait "$!" 2>/dev/null; fi; exit 0' TERM INT

URLS=(
  "https://mirrors.aliyun.com/almalinux/9/isos/x86_64/AlmaLinux-9-latest-x86_64-dvd.iso"
  "https://mirrors.cloud.tencent.com/rocky/9/isos/x86_64/Rocky-9-latest-x86_64-dvd.iso"
  "https://mirrors.huaweicloud.com/almalinux/9/isos/x86_64/AlmaLinux-9-latest-x86_64-dvd.iso"
  "https://mirrors.aliyun.com/archlinux/iso/latest/archlinux-x86_64.iso"
)

# 旧版 curl 对长度未知的响应无法边下边限量，用有上限的管道兜底。
read -r _ version _ < <(curl -q --version)
IFS=. read -r major minor _ <<<"$version"
slow=$((RATE / 4 < 10240 ? RATE / 4 : 10240))
done_bytes=0
failures=0
index=0
while (( done_bytes < TARGET )); do
  chunk=$((TARGET - done_bytes))
  (( chunk > 1073741824 )) && chunk=1073741824
  url=${URLS[index++ % ${#URLS[@]}]}
  timeout=$((60 + 3 * chunk / RATE))
  output=/dev/null
  if (( major < 8 || (major == 8 && minor < 4) )); then
    exec 8> >(head -c "$chunk" >/dev/null)
    output=/dev/fd/8
  fi
  read -r bytes < <(exec curl -q -fsSL -o "$output" \
    --range "0-$((chunk - 1))" --max-filesize "$chunk" --limit-rate "$RATE" \
    --connect-timeout 10 --max-time "$timeout" --speed-time 30 --speed-limit "$slow" \
    -w '%{size_download}\n' "$url" 2>/dev/null)
  wait "$!" 2>/dev/null || :
  if [[ $output == /dev/fd/8 ]]; then exec 8>&-; fi

  # 中断前已经收到的字节也要计入总量。
  if [[ $bytes =~ ^[0-9]+$ ]] && (( bytes > 0 )); then
    (( done_bytes += bytes ))
    failures=0
  else
    (( ++failures >= ${#URLS[@]} * 2 )) && exit 1
    sleep 3 & wait "$!"
  fi
done
EOF

bash -n "$tmp/bin"
chmod 755 "$tmp/bin"
if [[ -e $BIN_PATH ]]; then
  exec 9<"$BIN_PATH"
  flock -n 9 || die "任务正在运行，请先执行 dlsink stop"
  ln "$BIN_PATH" "$tmp/previous"
fi
mv -f "$tmp/bin" "$BIN_PATH"
if ! crontab - <"$tmp/cron"; then
  if [[ -e $tmp/previous ]]; then mv -f "$tmp/previous" "$BIN_PATH"; else rm -f "$BIN_PATH"; fi
  die "写入 crontab 失败，已撤销脚本更新"
fi
echo "安装完成，默认流量 $SIZE_GB GiB，限速 $RATE_MBPS Mbps"
if (( USE_BJ_TIME )); then echo "每天北京时间 $RUN_TIME"; fi
echo "本机 cron ($(date +%z))：$CRON_TIME"
echo "管理命令：dlsink status | dlsink stop | dlsink config"
