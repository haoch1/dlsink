#!/usr/bin/env bash
set -euo pipefail

# 支持通过环境变量自定义，默认每天北京时间 03:00 后台刷 5GB、限速约 20Mbps
RUN_TIME="${RUN_TIME:-03:00}"                   # 每天执行时间（北京时间 24 小时制 HH:MM）
CRON_TIME="${CRON_TIME:-}"                      # 可选：自定义完整 5 段 cron（留空则按 RUN_TIME 北京时间自动换算）
SIZE_GB="${SIZE_GB:-${DEFAULT_GB:-5}}"          # 默认每次流量（GB，支持小数）
RATE_MBPS="${RATE_MBPS:-${DEFAULT_MBPS:-20}}"   # 默认下载速率（Mbps，支持小数）
BIN_PATH="/usr/local/bin/dlsink"

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "请使用 root 权限运行（如在 bash 前加 sudo）"
  exit 1
fi

if [[ "${1:-}" == "uninstall" || "${1:-}" == "--uninstall" ]]; then
  if [[ -x "${BIN_PATH}" ]]; then
    "${BIN_PATH}" stop >/dev/null 2>&1 || true
  fi
  if command -v crontab >/dev/null 2>&1; then
    (crontab -l 2>/dev/null | grep -v "${BIN_PATH}" || true) | crontab -
  fi
  rm -f "${BIN_PATH}"
  echo "dlsink 已彻底卸载，无残留。"
  exit 0
fi

command -v curl >/dev/null 2>&1 || { echo "缺少 curl，请先安装"; exit 1; }
command -v awk >/dev/null 2>&1 || { echo "缺少 awk，请先安装"; exit 1; }
command -v crontab >/dev/null 2>&1 || { echo "缺少 crontab，请先安装 cron"; exit 1; }

awk -v g="$SIZE_GB" -v m="$RATE_MBPS" 'BEGIN { exit !(g > 0 && m > 0) }' || {
  echo "参数无效：SIZE_GB(${SIZE_GB}) 和 RATE_MBPS(${RATE_MBPS}) 必须大于 0"
  exit 1
}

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
fi

cat > "${BIN_PATH}" <<EOF
#!/usr/bin/env bash
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
DEFAULT_GB="${SIZE_GB}"
DEFAULT_MBPS="${RATE_MBPS}"
EOF

cat >> "${BIN_PATH}" <<'EOF'
IS_BG=0
if [[ "${1:-}" == "--bg" ]]; then
  IS_BG=1
  shift
fi

if [[ "${1:-}" == "status" ]]; then
  PIDS=$(pgrep -f '[/]usr/local/bin/dlsink --bg' 2>/dev/null || true)
  if [[ -n "$PIDS" ]]; then
    echo "dlsink 正在后台运行（PID: ${PIDS//$'\n'/ }）"
  else
    echo "dlsink 当前未运行"
  fi
  exit 0
fi

if [[ "${1:-}" == "stop" ]]; then
  PIDS=$(pgrep -f '[/]usr/local/bin/dlsink --bg' 2>/dev/null || true)
  if [[ -n "$PIDS" ]]; then
    for pid in $PIDS; do
      pkill -P "$pid" 2>/dev/null || true
      kill "$pid" 2>/dev/null || true
    done
    echo "已停止后台运行的 dlsink 任务"
  else
    echo "当前没有正在运行的 dlsink 任务"
  fi
  exit 0
fi

SIZE_GB="${1:-$DEFAULT_GB}"
RATE_MBPS="${2:-$DEFAULT_MBPS}"
[[ "$SIZE_GB" == "-" ]] && SIZE_GB="$DEFAULT_GB"
[[ "$RATE_MBPS" == "-" ]] && RATE_MBPS="$DEFAULT_MBPS"

TARGET=$(awk -v g="$SIZE_GB" 'BEGIN {printf "%.0f", g * 1073741824}')
RATE_K=$(awk -v m="$RATE_MBPS" 'BEGIN {printf "%.0f", m * 122}')

(( TARGET > 0 && RATE_K > 0 )) || {
  echo "用法: dlsink [流量GB|-] [速率Mbps|-] | status | stop"
  echo "示例: dlsink / dlsink 2 / dlsink - 50 / dlsink 10 30"
  exit 1
}

# 默认自动转入后台运行（脱壳脱离终端，断开 SSH 不中断，不生成 nohup.out 等任何文件）
if (( IS_BG == 0 )); then
  if command -v flock >/dev/null 2>&1 && ! (exec 9<"$0"; flock -n 9); then
    echo "已有 dlsink 任务正在后台运行，跳过（可用 dlsink status 查看或 dlsink stop 停止）"
    exit 0
  fi
  if command -v setsid >/dev/null 2>&1; then
    setsid "$0" --bg "$SIZE_GB" "$RATE_MBPS" </dev/null >/dev/null 2>&1 &
  else
    nohup "$0" --bg "$SIZE_GB" "$RATE_MBPS" </dev/null >/dev/null 2>&1 &
  fi
  BG_PID=$!
  disown "$BG_PID" 2>/dev/null || true
  echo "[$(TZ=CST-8 date '+%T')] 已在后台启动：目标 ${SIZE_GB} GB，限速约 ${RATE_MBPS} Mbps（PID: ${BG_PID}）"
  exit 0
fi

trap '' HUP

# 后台锁脚本自身防重复运行（零锁文件）
if command -v flock >/dev/null 2>&1; then
  exec 9<"$0"
  flock -n 9 || exit 0
fi

# 中国内地三大云官方镜像站永久 latest 大文件直链（轮询 + 故障自动切换）
URLS=(
  "https://mirrors.aliyun.com/almalinux/9/isos/x86_64/AlmaLinux-9-latest-x86_64-dvd.iso"
  "https://mirrors.cloud.tencent.com/rocky/9/isos/x86_64/Rocky-9-latest-x86_64-dvd.iso"
  "https://mirrors.huaweicloud.com/almalinux/9/isos/x86_64/AlmaLinux-9-latest-x86_64-dvd.iso"
  "https://mirrors.aliyun.com/archlinux/iso/latest/archlinux-x86_64.iso"
)

DONE=0
FAIL=0
IDX=0

while (( DONE < TARGET )); do
  REM=$((TARGET - DONE))
  CHUNK=$(( REM < 1073741824 ? REM : 1073741824 )) # 每次最多拉 1GB，轮换源防断连限流
  URL="${URLS[$((IDX % ${#URLS[@]}))]}"
  IDX=$((IDX + 1))

  OUT=$(curl -fsSL -o /dev/null \
    --limit-rate "${RATE_K}k" \
    --range "0-$((CHUNK - 1))" \
    --connect-timeout 10 \
    --speed-time 30 --speed-limit 10240 \
    -w '%{http_code} %{size_download}' \
    "$URL" 2>/dev/null)

  CODE="${OUT%% *}"
  BYTES="${OUT##* }"

  if [[ ( "$CODE" == "200" || "$CODE" == "206" ) && "$BYTES" =~ ^[0-9]+$ && "$BYTES" -gt 0 ]]; then
    DONE=$((DONE + BYTES))
    FAIL=0
  else
    FAIL=$((FAIL + 1))
    (( FAIL >= ${#URLS[@]} * 2 )) && exit 1
    sleep 3
  fi
done
EOF

chmod +x "${BIN_PATH}"
(crontab -l 2>/dev/null | grep -v "${BIN_PATH}" || true; echo "${CRON_TIME} ${BIN_PATH} --bg >/dev/null 2>&1") | crontab -

echo "安装完成！当前北京时间：$(TZ=CST-8 date '+%F %T')"
if (( USE_BJ_TIME == 1 )); then
  echo "定时规则：每天北京时间 ${RUN_TIME} 自动在后台执行（本机时区 $(date +%z)，对应 cron：${CRON_TIME}）"
else
  echo "定时规则：自定义 cron（${CRON_TIME}，本机时区 $(date +%z)）"
fi
echo "默认参数：流量 ${SIZE_GB} GB | 速率约 ${RATE_MBPS} Mbps"
echo "随时后台调用：dlsink [流量GB|-] [速率Mbps|-] | dlsink status | dlsink stop"
