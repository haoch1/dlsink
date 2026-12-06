# dlsink

极简 Linux 后台定时单向下载刷流量脚本，面向中国内地服务器，纯 `bash + curl`，零磁盘残留。

## 特点

- **自动后台运行**：无论定时触发还是随时手动调用，都会自动脱壳在后台运行，断开 SSH 不中断，也不产生 `nohup.out` 等任何文件。
- **默认北京时间**：默认每天**北京时间 03:00** 自动在后台刷 `5 GB`、限速约 `20 Mbps`。安装时自动按服务器当前时区换算 cron，即使服务器使用 UTC 也能准确按北京时间执行，无需改动系统全局时区。
- **时间、流量、速率全面可自定义**：安装时支持通过环境变量自定义，运行后也可随时命令行传入或使用 `status` / `stop` 查看和停止。
- **稳定国内源**：轮询阿里云、腾讯云、华为云官方镜像站永久 `latest` 大文件直链，单源异常自动切换。
- **零磁盘残留**：所有下载数据直入 `/dev/null`，不安装第三方依赖、不写磁盘、不留日志、不留锁文件，卸载零残留。

## 一键安装

### 默认配置安装（每天北京时间 03:00 后台刷 5 GB，限速约 20 Mbps）

```bash
curl -fsSL https://raw.githubusercontent.com/haoch1/dlsink/main/install.sh | sudo bash
```

### 自定义时间（北京时间）、流量与速率安装

通过环境变量传入 `RUN_TIME`（北京时间 24 小时制 `HH:MM`）、`SIZE_GB`（默认流量，支持小数）、`RATE_MBPS`（默认速率，支持小数）：

```bash
curl -fsSL https://raw.githubusercontent.com/haoch1/dlsink/main/install.sh | \
  sudo RUN_TIME="02:30" SIZE_GB=8 RATE_MBPS=30 bash
```

如需自定义执行周期（例如每周一三五执行），也可直接传入 5 段 `CRON_TIME`：

```bash
curl -fsSL https://raw.githubusercontent.com/haoch1/dlsink/main/install.sh | \
  sudo CRON_TIME="0 3 * * 1,3,5" SIZE_GB=5 RATE_MBPS=20 bash
```

## 随时手动调用（自动后台运行）

安装完成后，在任意目录执行 `dlsink` 都会自动转入后台运行（无需加 `nohup` 或 `&`），支持使用 `-` 占位以保留默认流量或默认速率：

```bash
dlsink          # 立即在后台按默认配置运行（默认流量与默认速率）
dlsink 2        # 立即在后台临时下载 2 GB（使用默认速率）
dlsink - 50     # 立即在后台按默认流量运行，临时限速约 50 Mbps
dlsink 10 30    # 立即在后台临时下载 10 GB，限速约 30 Mbps
dlsink 0.1 20   # 后台下载 0.1 GB 快速测试链路是否通畅
dlsink status   # 查看后台是否正在运行
dlsink stop     # 立即停止后台运行的任务
```

## 修改配置说明

- 带新环境变量重新执行一次安装命令即可，脚本会自动覆盖 `/usr/local/bin/dlsink` 并更新对应的 crontab 条目，不会重复添加定时任务。
- 如果后续手动更改过服务器的系统时区，重跑一次安装命令即可重新对齐北京时间。

## 一键卸载（零残留）

卸载时会自动停止后台正在运行的任务、清理 crontab 并删除脚本本身：

```bash
curl -fsSL https://raw.githubusercontent.com/haoch1/dlsink/main/install.sh | sudo bash -s -- uninstall
```
