"""Linux 回归测试。仅使用临时目录、模拟的 crontab 和本机 HTTP 服务。"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SOURCE = (Path(__file__).resolve().parent / "install.sh").read_text()
SIZE = "0.0000152587890625"  # 16 KiB


class Mirror(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        server = self.server
        length = int(self.headers["Range"].split("-")[1]) + 1
        server.requests.append(length)
        mode = server.mode if len(server.requests) == 1 else "normal"
        if mode == "stall":
            server.release.wait(6)
            return
        if mode in ("ignore", "stream"):
            length = 65536
            self.send_response(200)
        else:
            self.send_response(206)
            self.send_header("Content-Range", f"bytes 0-{length-1}/65536")
        if mode != "stream":
            self.send_header("Content-Length", str(length))
        self.end_headers()
        if mode == "partial":
            length //= 2
        self.wfile.write(bytes(length))


class TestSink(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.bin = self.root / "dlsink"
        self.cron = self.root / "cron"
        self.env = dict(os.environ, TZ="UTC0", PATH=f"{self.root}:/usr/bin:/bin",
                        SIZE_GB="5", RATE_MBPS="20", RUN_TIME="03:00", CRON_TIME="",
                        NO_PROXY="*", no_proxy="*", BASH_ENV="")
        self.mock("crontab", """
if [ "$1" = -l ]; then
  if [ "$READ_ERR" = 1 ]; then echo denied >&2; exit 2; fi
  if [ ! -e "$PWD/cron" ]; then echo 'no crontab for root' >&2; exit 1; fi
  cat "$PWD/cron"
else
  [ "$WRITE_ERR" != 1 ] || exit 1
  cat > "$PWD/cron"
fi
""")
        curl = shutil.which("curl")
        self.mock("curl", f"""
if [ "$OLD" = 1 ]; then
  if [ "$2" = --version ]; then echo 'curl 7.88.1'; exit; fi
  # 模拟旧版 curl 对未知长度的响应不执行 --max-filesize 限制。
  n=$#
  while [ "$n" -gt 0 ]; do
    if [ "$1" = --max-filesize ]; then shift 2; break; fi
    set -- "$@" "$1"; shift; n=$((n-1))
  done
fi
exec "{curl}" "$@"
""")
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Mirror)
        self.server.release = threading.Event()
        self.server.requests = []
        self.server.mode = "normal"
        src = SOURCE.replace("(( EUID == 0 ))", "true").replace(
            "/usr/local/bin/dlsink", str(self.bin)).replace(
            "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", self.env["PATH"])
        src = "\n".join(f'  "http://127.0.0.1:{self.server.server_port}/"' if
                        line.strip().startswith('"https://') else line for line in src.splitlines())
        self.assertNotIn("https://", src)
        self.assertIn(f'export PATH={self.root}:', src)
        self.assertNotIn("/usr/local/bin/dlsink", src)
        self.installer = self.root / "install.sh"
        self.installer.write_text(src + "\n")
        threading.Thread(target=self.server.serve_forever, args=(0.02,), daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.addCleanup(self.server.release.set)

    def mock(self, name, body):
        file = self.root / name
        file.write_text("#!/bin/sh\n" + body)
        file.chmod(0o755)

    def call(self, *args, ok=True, **opts):
        result = subprocess.run(args, cwd=self.root, env={**self.env, **opts},
                                text=True, capture_output=True, timeout=10)
        self.assertEqual(result.returncode == 0, ok, (args, result.stdout, result.stderr))
        return result.stdout

    def install(self, *args, **opts):
        return self.call("bash", self.installer, *args, **opts)

    def test_cron(self):
        keep = f"15 1 * * * /bin/backup\n20 1 * * * {self.bin}-helper\n"
        self.cron.write_text(keep + f"1 1 * * * {self.bin} --bg >/dev/null 2>&1\n")
        self.install()
        self.install()
        self.assertEqual(self.cron.read_text(), keep + f"0 19 * * * {self.bin} --bg >/dev/null 2>&1\n")
        self.install(CRON_TIME="0 3 * * 1,3,5")
        self.assertIn("0 3 * * 1,3,5", self.call(self.bin, "config"))
        self.install("uninstall")
        self.assertEqual(self.cron.read_text(), keep)
        self.assertFalse(self.bin.exists())

    def test_errors(self):
        self.install()
        previous = self.bin.read_bytes(), self.cron.read_bytes()
        for opts in (dict(READ_ERR="1"), dict(WRITE_ERR="1", SIZE_GB="7"),
                     dict(SIZE_GB="abc"), dict(SIZE_GB="3GB"), dict(RATE_MBPS="0.001"),
                     dict(RUN_TIME="25:00"), dict(CRON_TIME="0 0 * * *\n0 1 * * *")):
            self.install(ok=False, **opts)
            self.assertEqual(previous, (self.bin.read_bytes(), self.cron.read_bytes()))
        self.call(self.bin, "1GB", ok=False)
        self.call(self.bin, "-", "0", ok=False)
        self.assertFalse(list(self.root.glob(".dlsink.*")))

    def test_download(self):
        self.install()
        for mode, expected in (("normal", [16384]), ("ignore", [16384, 16384]),
                               ("partial", [16384, 8192]), ("stream", [16384])):
            self.server.mode = mode
            self.server.requests.clear()
            self.call(self.bin, "--bg", SIZE, "20")
            self.assertEqual(self.server.requests, expected, mode)
        self.server.requests.clear()
        self.call(self.bin, "--bg", SIZE, "-", OLD="1")
        self.assertEqual(self.server.requests, [16384])

    def test_background(self):
        self.install()
        self.server.mode = "stall"
        self.call(self.bin, SIZE, "-")
        for _ in range(50):
            if self.server.requests:
                break
            time.sleep(0.05)
        self.assertIn("PID", self.call(self.bin, "status"))
        self.assertIn("跳过", self.call(self.bin, "--bg", SIZE))
        self.install(ok=False)
        self.assertIn("已停止", self.call(self.bin, "stop"))
        self.assertIn("未运行", self.call(self.bin, "status"))
        self.assertEqual(self.server.requests, [16384])


if __name__ == "__main__":
    unittest.main()
