"""Install the public Jack's Tokei release for this macOS user. Python 3.8+."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import sys
import tempfile
import time

RELEASES = "https://github.com/kkklBJ/tokei/releases"
APP = "Jack's Tokei.app"
BUNDLE = "com.kkklbj.jackstokei"
DIRECTORIES = (Path("/Applications"), Path.home() / "Applications")
EXECUTABLE = Path("Contents/MacOS/Tokei")


class Blocked(Exception):
    pass


def run(*args):
    return subprocess.run(args, check=True, stdout=subprocess.PIPE, text=True).stdout


def fetch(url, path):
    run("/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
        "--connect-timeout", "15", "--max-time", "180", "--retry", "2", "-o", path, url)


def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value):
        raise Blocked("无法识别版本号，停止安装。")
    return tuple(map(int, value.split(".")))


def release(work):
    meta = work / "latest.json"
    fetch(RELEASES + "/latest/download/latest.json", meta)
    info = json.loads(meta.read_bytes())
    if not isinstance(info, dict):
        raise Blocked("无法解析更新信息。")
    tag = info.get("tag_name")
    if not isinstance(tag, str) or not tag.startswith("v"):
        raise Blocked("无效的版本标签。")
    version(tag[1:])
    url = RELEASES + "/download/" + tag + "/Jacks-Tokei.dmg"
    digest = info.get("sha256")
    if (info.get("download_url") != url or not isinstance(digest, str)
            or not re.fullmatch("[0-9a-f]{64}", digest)):
        raise Blocked("更新来源或文件摘要不符合预期。")
    return tag[1:], url, digest


def verify(app, expected=None):
    if app.is_symlink() or not app.is_dir():
        raise Blocked(f"目标路径异常，未覆盖 {app}")
    with (app / "Contents/Info.plist").open("rb") as f:
        info = plistlib.load(f)
    number = info.get("CFBundleShortVersionString")
    version(number)
    if (info.get("CFBundleIdentifier") != BUNDLE or info.get("CFBundleExecutable") != "Tokei"
            or not os.access(app / EXECUTABLE, os.X_OK) or info.get("TokeiLocalBuild")
            or (expected and number != expected)):
        raise Blocked(f"发现本地修订版或应用身份、版本不符，未覆盖 {app}")
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    return number


def destination():
    existing = [d / APP for d in DIRECTORIES if os.path.lexists(d / APP)]
    if len(existing) > 1:
        raise Blocked("两个应用程序目录都有 Jack's Tokei，请先确定要保留的副本。")
    if existing:
        return existing[0]
    system, user = DIRECTORIES
    if os.access(system, os.W_OK):
        return system / APP
    user.mkdir(exist_ok=True)
    return user / APP


def running(target):
    processes = run("/bin/ps", "-U", str(os.getuid()), "-o", "comm=").splitlines()
    paths = {p.strip() for p in processes if p.strip().endswith("/Contents/MacOS/Tokei")}
    if paths - {str(target / EXECUTABLE)}:
        raise Blocked("另一份 Tokei 正在运行。请关闭原版开机启动并正常退出，再重试。")
    return bool(paths)


def preflight():
    if sys.platform != "darwin" or int(platform.mac_ver()[0].split(".")[0]) < 13:
        raise Blocked("仅支持 macOS 13 及以上。")
    if os.geteuid() == 0:
        raise Blocked("请以当前桌面用户运行，不要使用 sudo。")
    # Match DataLoader.swift, including its preference over virtual environments.
    for path in ("/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
        if Path(path).exists():
            if path == "/usr/bin/python3":
                run("/usr/bin/xcode-select", "-p")
            run(path, "-I", "-c", "import sys, sqlite3, ssl; sys.exit(sys.version_info < (3, 8))")
            print("PYTHON", path)
            return
    raise Blocked("未找到应用可用的 Python 3，请查看 INSTALL.md。")


def stage(work, candidate, number, url, digest):
    dmg = work / "release.dmg"
    fetch(url, dmg)
    if hashlib.sha256(dmg.read_bytes()).hexdigest() != digest:
        raise Blocked("安装包与发布信息不匹配，未挂载。")
    mount = work / "mount"
    mount.mkdir()
    run("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-quiet", "-mountpoint", mount, dmg)
    try:
        verify(mount / APP, number)
        run("/usr/bin/ditto", mount / APP, candidate)
        verify(candidate, number)
    finally:
        run("/usr/bin/hdiutil", "detach", mount, "-quiet")


def install(work, target):
    active = running(target)
    current = verify(target) if os.path.lexists(target) else None
    number, url, digest = release(work)
    if current and version(current) >= version(number):
        return current, "CURRENT"
    if active:
        raise Blocked("旧版正在运行。请从设置升级，或正常退出后重试安装。")
    with tempfile.TemporaryDirectory(prefix=".jacks-stage-", dir=target.parent) as tmp:
        candidate = Path(tmp) / APP
        stage(work, candidate, number, url, digest)
        if running(target) or os.path.lexists(target) != bool(current):
            raise Blocked("安装期间应用状态发生变化，请重试。")
        if current:
            if verify(target) != current:
                raise Blocked("安装期间已有其他更新，请重试。")
            # Keep rollback outside the auto-cleaned staging directory.
            backup = Path(tempfile.mkdtemp(prefix=".jacks-previous-", dir=target.parent)) / APP
            target.rename(backup)
        try:
            candidate.rename(target)
            verify(target, number)
        except BaseException:
            if target.exists() and not candidate.exists():
                target.rename(candidate)
            if current:
                backup.rename(target)
                backup.parent.rmdir()
            raise
        if current:
            print("PREVIOUS", backup)
    return number, "INSTALLED"


def launch(target):
    if not running(target):
        run("/usr/bin/open", target)
    for _ in range(20):
        time.sleep(0.5)
        if running(target):
            time.sleep(1)
            if running(target):
                return
    raise Blocked("已安装，未确认进程启动。请检查系统安全提示或设备管理策略。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--no-launch", action="store_true", help="Install without opening the app")
    args = parser.parse_args()
    preflight()
    target = destination()
    with tempfile.TemporaryDirectory(prefix="jacks-install-") as tmp:
        number, status = install(Path(tmp), target)
    print(status, number, target, flush=True)
    if not args.no_launch:
        launch(target)
        print("RUNNING", number, target)


if __name__ == "__main__":
    try:
        main()
    except (Blocked, OSError, subprocess.CalledProcessError, ValueError, plistlib.InvalidFileException) as e:
        print("BLOCKED", e, file=sys.stderr)
        sys.exit(1)
