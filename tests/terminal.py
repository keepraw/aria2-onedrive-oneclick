"""Drive the real /dev/tty prompts without putting test passwords in argv or logs."""
import ctypes
import errno
import os
from pathlib import Path
import pty
import re
import secrets
import signal
import sys


case, *command = sys.argv[1:]
password = secrets.token_hex(16).encode() + b' $\\!#"'
if case == "long":
    password = b"x" * 73
elif case == "install":
    password = secrets.token_hex(5)[:9].encode()
elif case == "reset":
    password = ("密" + secrets.token_hex(4)).encode()
elif case == "config":
    password = secrets.token_hex(36).encode()
if case in ("choose", "invalid", "auth-error"):
    answers = [("请输入上传用的 remote 名称", b"unknown" if case == "invalid" else b"disk")]
else:
    answers = []
    if case in ("install", "config"):
        answers.append(("请输入公网完整域名", b"Dl.Example.com"))
    if case == "install":
        answers.extend([
            ("请设置 WebUI 密码", password[:8]),
            ("请设置 WebUI 密码", "密".encode() * 8),
            ("请设置 WebUI 密码", "密".encode() * 25),
            ("请设置 WebUI 密码", b" " * 9),
            ("请设置 WebUI 密码", password),
            ("请再次输入 WebUI 密码", password + b"x"),
        ])
    answers.append(("请设置 WebUI 密码", password))
    if case != "long":
        answers.append(("请再次输入 WebUI 密码", password + (b"x" if case == "mismatch" else b"")))
    if case in ("long", "mismatch"):
        answers.append(("请设置 WebUI 密码", None))  # 重新提示后按 Ctrl+D 退出
    if case == "config":
        answers.append(("模拟 rclone config", b"cloud"))

pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", *command])

signal.alarm(45)
output = b""
offset = 0
while True:
    try:
        part = os.read(fd, 4096)
    except OSError as error:
        if error.errno != errno.EIO:
            raise
        break
    if not part:
        break
    output += part
    if answers and answers[0][0].encode() in output[offset:]:
        offset = len(output)
        answer = answers.pop(0)[1]
        os.write(fd, b"\x04" if answer is None else answer + b"\n")
_, status = os.waitpid(pid, 0)
assert not answers, "missing tty prompts"
if case == "install":
    assert output.count("请输入公网完整域名".encode()) == 1
    assert output.count("请再次输入 WebUI 密码".encode()) == 2
    assert "两次密码不一致".encode() in output
success = case in ("install", "upgrade", "reset", "choose", "config")
assert (status == 0) == success, "unexpected interactive exit status"
env = Path(".env").read_bytes()
site = Path(os.environ["work"], "caddy/sites/keepraw-download.caddy")
assert password not in output and password not in env
assert not site.exists() or password not in site.read_bytes()
for path in Path("data/webui").glob("site.*/**/*"):
    if path.is_file():
        assert password not in path.read_bytes()
if case in ("choose", "invalid", "auth-error"):
    assert b"disk:" in output.splitlines() and b"o:" in output.splitlines()
elif success:
    hashed = re.search(rb"^WEBUI_PASSWORD_HASH='([^']+)'$", env, re.M)[1]
    assert hashed in site.read_bytes() and hashed not in output
    crypt = ctypes.CDLL("libcrypt.so.1").crypt
    crypt.restype = ctypes.c_char_p
    assert crypt(password, hashed) == hashed
    assert b"https://dl.example.com/" in output and b"admin" in output
with open(Path(os.environ["work"], "out"), "ab") as log:
    log.write(output)
