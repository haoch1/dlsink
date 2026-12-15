# dlsink

轻量的 Linux 定时下载脚本。默认每天北京时间 **03:00** 下载 **5 GiB**，限速约 **20 Mbps**。支持后台运行、手动停止和多镜像轮换。

- 单文件安装，运行时不保存下载内容、日志或锁文件。通过 `flock` 锁定脚本本身，定时和手动任务不会同时下载。
- 每次请求最多 1 GiB，设置连接、低速和总时长限制。下载中断时计入已收到的数据，切换镜像补足剩余量。连续两轮没有进展就退出。
- 流量目标按响应正文计算。协议开销和缓冲区预读可能让网卡流量略高于目标，不能用作计费硬上限。请只使用有权限访问的下载源，遵守镜像站使用规则。

## 一键安装

需要 Linux、Bash 4.4+、curl、awk、flock、常用系统工具和运行中的 cron 服务。安装器以 root 身份管理 `/usr/local/bin/dlsink` 和 root 的 crontab。建议使用同一账户管理任务。

### 默认配置安装（每天北京时间 03:00 后台刷 5 GiB，限速约 20 Mbps）

```bash
curl -fsSL https://raw.githubusercontent.com/haoch1/dlsink/main/install.sh | sudo bash
```

### 自定义时间（北京时间）、流量与速率安装

通过环境变量传入 `RUN_TIME`（北京时间 24 小时制 `HH:MM`）、`SIZE_GB`（单位 GiB，兼容旧参数名）、`RATE_MBPS`（单位 Mbps，最低 0.01）：

```bash
curl -fsSL https://raw.githubusercontent.com/haoch1/dlsink/main/install.sh | \
  sudo RUN_TIME="02:30" SIZE_GB=8 RATE_MBPS=30 bash
```

两个数值均支持小数。若设置五段 `CRON_TIME`，它会覆盖 `RUN_TIME`，并按服务器本机时区执行。以下示例在本机时间每周一、三、五 03:00 运行。

```bash
curl -fsSL https://raw.githubusercontent.com/haoch1/dlsink/main/install.sh | \
  sudo CRON_TIME="0 3 * * 1,3,5" SIZE_GB=5 RATE_MBPS=20 bash
```

## 随时手动调用（自动后台运行）

安装完成后，在任意目录执行 `dlsink` 都会自动转入后台运行（无需加 `nohup` 或 `&`），支持使用 `-` 占位以保留默认流量或默认速率：

```bash
dlsink          # 立即在后台按默认配置运行（默认流量与默认速率）
dlsink 2        # 立即在后台临时下载 2 GiB（使用默认速率）
dlsink - 50     # 立即在后台按默认流量运行，临时限速约 50 Mbps
dlsink 10 30    # 立即在后台临时下载 10 GiB，限速约 30 Mbps
dlsink 0.1 20   # 后台下载 0.1 GiB 快速测试链路是否通畅
dlsink config   # 查看默认流量、限速和当前用户的定时规则
dlsink help     # 查看用法
dlsink status   # 查看后台是否正在运行
dlsink stop     # 立即停止后台运行的任务
```

## 修改配置说明

- 重新运行安装命令即可更新。任务正在下载时，请等待结束或先执行 `dlsink stop`。读取 crontab 异常时会中止，写入失败时会恢复原脚本。
- `RUN_TIME` 按安装时的时区偏移换算。服务器更改时区或切换夏令时后，请重新安装以对齐北京时间。

## 一键卸载

卸载时会自动停止后台正在运行的任务、清理 crontab 并删除脚本本身：

```bash
curl -fsSL https://raw.githubusercontent.com/haoch1/dlsink/main/install.sh | sudo bash -s -- uninstall
```

## 回归测试

在 Linux 仓库目录运行 `python3 test.py`。测试使用临时目录、模拟 crontab 和本机 HTTP 服务，无需 root，不访问外部镜像。Python 只用于测试。
