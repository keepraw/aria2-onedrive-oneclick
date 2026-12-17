"""Exercise the native service and upload hook without sudo, Internet or cloud credentials."""
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
import time
from urllib.request import build_opener, ProxyHandler


class Origin(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *args):
        pass


def wait_for(check):
    for _ in range(150):
        assert process.poll() is None, "aria2c stopped unexpectedly"
        if check():
            return
        time.sleep(0.1)
    raise AssertionError("timed out waiting for local service")


def rpc(method, *args):
    body = json.dumps(dict(jsonrpc="2.0", id="test", method="aria2." + method,
                           params=["token:" + secret, *args])).encode()
    with client.open("http://127.0.0.1:8141/jsonrpc", body, timeout=2) as response:
        return json.load(response)["result"]


assert os.geteuid() != 0, "Run as a regular user"
with closing(socket.socket()) as probe:
    probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    probe.bind(("127.0.0.1", 8141))
repo = Path(__file__).resolve().parents[1]
payload = os.urandom(65536)
client = build_opener(ProxyHandler({}))
with TemporaryDirectory() as tmp, ThreadingHTTPServer(("127.0.0.1", 0), Origin) as server:
    Thread(target=server.serve_forever, daemon=True).start()
    work = Path(tmp)
    project = work / "project"
    config = project / "data/config"
    downloads = project / "data/downloads"
    remote = work / "remote"
    target = remote / "RemoteDownloads"
    config.mkdir(parents=True)
    remote.mkdir()
    for path in ("install.sh", "run.sh", "lib.sh", "upload.sh", ".env.example"):
        shutil.copy2(repo / path, project)
    env = {k: v for k, v in os.environ.items() if not k.startswith("RCLONE_") and not k.lower().endswith("_proxy")}
    env.update(HOME=tmp, XDG_CONFIG_HOME=tmp, XDG_CACHE_HOME=tmp)
    (config / "rclone.conf").write_text(f"[disk]\ntype = alias\nremote = {remote}\n")
    subprocess.run(["bash", "install.sh", "--prepare"], cwd=project, env=env, check=True)
    secret = next(line.split("=", 1)[1] for line in (project / ".env").read_text().splitlines()
                  if line.startswith("ARIA2_RPC_SECRET="))
    assert len(secret) == 64 and target.is_dir()
    # Like ProtectSystem=strict, allow writes only within the two data directories.
    project.chmod(0o500)
    (project / "data").chmod(0o500)
    try:
        with (work / "output").open("wb") as output:
            process = subprocess.Popen(["bash", "run.sh"], cwd=project, env=env,
                                       stdout=output, stderr=subprocess.STDOUT)
            try:
                def ready():
                    try:
                        return rpc("getVersion")["version"]
                    except OSError:
                        return False

                wait_for(ready)
                proc = Path("/proc") / str(process.pid)
                assert proc.stat().st_uid == os.getuid()
                assert (proc / "exe").resolve().name == "aria2c"
                assert all(secret.encode() not in (proc / name).read_bytes() for name in ["cmdline", "environ"])
                assert (config / "native.conf").stat().st_mode & 0o777 == 0o600
                listener = subprocess.check_output(["ss", "-H", "-ltn", "sport = :8141"], text=True)
                assert [line.split()[3] for line in listener.splitlines()] == ["127.0.0.1:8141"]
                name = "本地 test #1.bin"
                url = f"http://127.0.0.1:{server.server_port}/file"
                gid = rpc("addUri", [url], {"out": name})
                wait_for(lambda: (target / name).is_file() and not (downloads / name).exists())
                assert (target / name).read_bytes() == payload
                assert rpc("tellStatus", gid, ["status"])["status"] == "complete"
            finally:
                process.terminate()
                process.wait(timeout=15)
        assert secret.encode() not in (work / "output").read_bytes()
        assert (config / "aria2.session").is_file()

        # Supply synthetic multi-file RPC responses, still using a real rclone local remote.
        mock = work / "curl"
        mock.write_text('#!/bin/sh\ncat >/dev/null\ncat "$HOME/status"\n')
        mock.chmod(0o700)
        env["PATH"] = tmp + ":" + env["PATH"]

        def hook(files, success, status="complete"):
            result = dict(status=status, files=[
                dict(path=str(path), length="4", completedLength="4", selected=selected)
                for path, selected in files])
            (work / "status").write_text(json.dumps(dict(id="keepraw", result=result)))
            run = subprocess.run(["./upload.sh", gid, str(len(files)), str(files[0][0])],
                                 cwd=project, env=env, capture_output=True, timeout=60)
            assert (run.returncode == 0) == success
            assert secret.encode() not in run.stdout + run.stderr

        sub = downloads / "folder"
        sub.mkdir()
        a, b, other = [sub / fname for fname in ("a", "#b", "unrelated")]
        for f in (a, b, other):
            f.write_bytes(b"test")
        link = sub / "link"
        link.symlink_to(project / ".env")
        for invalid in (link, project / ".env", sub / ".." / "folder/a"):
            hook([(a, "true"), (invalid, "true")], False)
            assert a.exists()
        hook([(a, "true")], False, "active")
        a.write_bytes(b"changed since download")
        hook([(a, "true")], False)
        a.write_bytes(b"test")
        (sub / "a.aria2").touch()
        hook([(a, "true")], False)
        (sub / "a.aria2").unlink()
        hook([(a, "true"), (b, "true"), (other, "false")], True)
        assert all((target / "folder" / path.name).read_bytes() == b"test" and not path.exists() for path in (a, b))
        assert other.exists() and not (target / "folder/unrelated").exists()
        # Simulate an unavailable destination without making any external connection.
        (config / "rclone.conf").write_text("[disk]\ntype = local\n")
        (config / "script.conf").write_text(f"drive-name=disk\ndrive-dir={other}/unwritable\n")
        hook([(other, "true")], False)
        assert other.read_bytes() == b"test"
    finally:
        project.chmod(0o700)
        (project / "data").chmod(0o700)
        server.shutdown()
print("原生下载、自动上传及文件边界测试通过。")
