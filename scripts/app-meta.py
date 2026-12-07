#!/usr/bin/env python3
"""Collects read-only desktop app metadata (pacman package, install date, size, source, userInstalled)."""

import email.utils
import json
import os
import re
import subprocess
import sys
from datetime import datetime

MAX_FILES = 2000

SIZE_UNITS = {
    "B": 1,
    "KiB": 1024,
    "MiB": 1024 ** 2,
    "GiB": 1024 ** 3,
    "TiB": 1024 ** 4,
    "KB": 1000,
    "MB": 1000 ** 2,
    "GB": 1000 ** 3,
}


def parse_size_bytes(raw: str) -> int:
    m = re.match(r"^\s*([0-9]+(?:\.[0-9]+)?)\s*([A-Za-z]+)\s*$", raw)
    if not m:
        return 0
    val = float(m.group(1))
    unit = m.group(2)
    return int(val * SIZE_UNITS.get(unit, 1))


def parse_pacman_date(raw: str) -> int:
    text = raw.strip()
    if not text:
        return 0
    for fmt in (
        "%a %d %b %Y %I:%M:%S %p %Z",
        "%a %d %b %Y %H:%M:%S %Z",
        "%a %b %d %H:%M:%S %Y",
        "%Y-%m-%dT%H:%M:%S%z",
    ):
        try:
            dt = datetime.strptime(text, fmt)
            return int(dt.timestamp() * 1000)
        except ValueError:
            pass
    try:
        dt = email.utils.parsedate_to_datetime(text)
        if dt is not None:
            return int(dt.timestamp() * 1000)
    except Exception:
        pass
    parts = text.rsplit(" ", 1)
    if len(parts) == 2:
        for fmt in ("%a %d %b %Y %I:%M:%S %p", "%a %d %b %Y %H:%M:%S"):
            try:
                dt = datetime.strptime(parts[0], fmt)
                return int(dt.timestamp() * 1000)
            except ValueError:
                pass
    return 0


def read_pacman_info() -> dict:
    env = dict(os.environ)
    env["LC_ALL"] = "C"
    try:
        res = subprocess.run(
            ["pacman", "-Qi"],
            capture_output=True,
            text=True,
            timeout=10,
            env=env,
        )
    except Exception:
        return {}
    if res.returncode != 0:
        return {}

    pkgs = {}
    name = ""
    size_bytes = 0
    installed_at = 0
    explicit = False

    for line in res.stdout.splitlines():
        if not line.strip():
            if name:
                pkgs[name] = {
                    "installedAt": installed_at,
                    "sizeBytes": size_bytes,
                    "explicit": explicit,
                }
            name = ""
            size_bytes = 0
            installed_at = 0
            explicit = False
            continue
        if line.startswith("Name"):
            name = line.split(":", 1)[1].strip()
        elif line.startswith("Installed Size"):
            size_bytes = parse_size_bytes(line.split(":", 1)[1].strip())
        elif line.startswith("Install Date"):
            installed_at = parse_pacman_date(line.split(":", 1)[1].strip())
        elif line.startswith("Install Reason"):
            reason = line.split(":", 1)[1].strip().lower()
            explicit = reason.startswith("explicitly")

    if name:
        pkgs[name] = {
            "installedAt": installed_at,
            "sizeBytes": size_bytes,
            "explicit": explicit,
        }
    return pkgs


def read_pkg_list_file(path: str) -> set[str]:
    out = set()
    try:
        with open(path, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                cleaned = line.split("#", 1)[0].strip()
                if cleaned:
                    out.add(cleaned)
    except OSError:
        pass
    return out


def read_omarchy_defaults(omarchy_path: str) -> tuple[set[str], set[str]]:
    default_pkgs = {"omarchy"}
    try:
        res = subprocess.run(
            ["omarchy-pkg-defaults"],
            capture_output=True,
            text=True,
            timeout=5,
        )
        if res.returncode == 0:
            for line in res.stdout.splitlines():
                pkg = line.strip()
                if pkg:
                    default_pkgs.add(pkg)
    except Exception:
        pass

    install_dir = os.path.join(omarchy_path, "install")
    if len(default_pkgs) <= 1:
        default_pkgs |= read_pkg_list_file(os.path.join(install_dir, "omarchy-base.packages"))
    default_pkgs |= read_pkg_list_file(os.path.join(install_dir, "omarchy-other.packages"))
    default_pkgs |= read_pkg_list_file(os.path.join(install_dir, "omarchy-other-aarch64.packages"))

    stock_desktop_ids = set()
    apps_dir = os.path.join(omarchy_path, "applications")
    if os.path.isdir(apps_dir):
        try:
            for fname in os.listdir(apps_dir):
                if fname.endswith(".desktop"):
                    stock_desktop_ids.add(fname[:-8])
        except OSError:
            pass

    return default_pkgs, stock_desktop_ids


def map_files_to_packages(paths: list[str]) -> dict:
    if not paths:
        return {}
    env = dict(os.environ)
    env["LC_ALL"] = "C"
    try:
        res = subprocess.run(
            ["pacman", "-Qo", *paths],
            capture_output=True,
            text=True,
            timeout=10,
            env=env,
        )
    except Exception:
        return {}
    mapping = {}
    for line in res.stdout.splitlines():
        if " is owned by " not in line:
            continue
        left, right = line.split(" is owned by ", 1)
        pkg = right.strip().split(" ", 1)[0]
        if pkg:
            mapping[left.strip()] = pkg
    return mapping


def read_exec_line(path: str) -> str:
    try:
        with open(path, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                if line.startswith("Exec="):
                    return line[5:].strip()
    except OSError:
        pass
    return ""


def main() -> int:
    home = os.environ.get("HOME", "")
    omarchy_path = os.environ.get("OMARCHY_PATH") or "/usr/share/omarchy"
    xdg_data_home = os.environ.get("XDG_DATA_HOME") or os.path.join(home, ".local/share")
    user_dir = os.path.join(xdg_data_home, "applications")

    xdg_data_dirs = os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
    dirs = [user_dir] + [os.path.join(d, "applications") for d in xdg_data_dirs.split(":") if d]

    desktop_files = {}
    for d in dirs:
        if not os.path.isdir(d):
            continue
        try:
            names = sorted(os.listdir(d))
        except OSError:
            continue
        for fname in names:
            if not fname.endswith(".desktop"):
                continue
            desktop_id = fname[:-8]
            if desktop_id in desktop_files:
                continue
            full = os.path.join(d, fname)
            if os.path.isfile(full):
                desktop_files[desktop_id] = (full, d == user_dir)
            if len(desktop_files) >= MAX_FILES:
                break
        if len(desktop_files) >= MAX_FILES:
            break

    system_paths = [full for (full, is_user) in desktop_files.values() if not is_user]
    file_to_pkg = map_files_to_packages(system_paths)
    pkg_info = read_pacman_info()
    default_pkgs, stock_desktop_ids = read_omarchy_defaults(omarchy_path)

    result = {}
    for desktop_id, (full, is_user) in desktop_files.items():
        try:
            mtime_ms = int(os.path.getmtime(full) * 1000)
        except OSError:
            mtime_ms = 0

        exec_line = read_exec_line(full)
        pkg = file_to_pkg.get(full, "")
        source = "system"
        installed_at = mtime_ms
        size_bytes = 0
        explicit = False

        if re.search(r"omarchy-launch-webapp|omarchy-webapp-handler", exec_line):
            source = "webapp"
        elif re.search(r"(^|\s)(\$TERMINAL|xdg-terminal-exec)\s.*-e(\s|$)", exec_line):
            source = "tui"
        elif "flatpak" in full or exec_line.startswith("flatpak ") or "/flatpak/" in exec_line:
            source = "flatpak"
        elif pkg:
            source = "pacman"
            info = pkg_info.get(pkg)
            if info:
                if info["installedAt"]:
                    installed_at = info["installedAt"]
                size_bytes = info["sizeBytes"]
                explicit = bool(info["explicit"])
        elif is_user:
            source = "user"

        if desktop_id in stock_desktop_ids or desktop_id.startswith("omarchy-"):
            user_installed = False
        elif source == "pacman":
            user_installed = explicit and (pkg not in default_pkgs)
        elif source in ("flatpak", "webapp", "tui", "user", "system"):
            user_installed = True
        else:
            user_installed = False

        result[desktop_id] = {
            "pkg": pkg,
            "installedAt": installed_at,
            "sizeBytes": size_bytes,
            "source": source,
            "userInstalled": user_installed,
        }

    sys.stdout.write(json.dumps(result) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
