#!/usr/bin/env bash
set -euo pipefail

# Bootstrap-safe: Bash reads this heredoc before Python modifies any files,
# so a patch can update this script itself.
project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
exec python3 - "$project_root" "$@" <<'PY'
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(sys.argv[1])
MANIFEST = ".aowis-patch-delete.txt"


def git(*args):
    return subprocess.check_output(["git", "-C", str(ROOT), *args])


def submodule_paths():
    result = []
    for entry in git("ls-files", "--stage", "-z").split(b"\0"):
        if not entry:
            continue
        meta, name = entry.split(b"\t", 1)
        mode, _, stage = meta.split()
        if stage != b"0":
            raise ValueError("Resolve Git index conflicts before applying patches")
        if mode == b"160000":
            result.append(PurePosixPath(os.fsdecode(name)))
    return result


def validated_path(relative, links, *, directory=False):
    if (not relative or relative.startswith("/") or "\\" in relative
            or any(ord(char) < 32 for char in relative)):
        raise ValueError(f"Invalid patch path: {relative!r}")
    segments = relative.split("/")
    if any(segment in ("", ".", "..", ".git") for segment in segments):
        raise ValueError(f"Protected or invalid patch path: {relative!r}")
    logical = PurePosixPath(relative)
    if any(logical == link or link in logical.parents for link in links):
        raise ValueError(f"Refusing patch entry inside submodule: {relative}")
    # Prevent redirection through an existing symlink, including at the
    # final destination, and reject existing non-directory ancestors.
    path = ROOT
    for index, segment in enumerate(segments):
        path /= segment
        if path.is_symlink():
            raise ValueError(f"Refusing symlinked patch path: {relative}")
        if index < len(segments) - 1 and path.exists() and not path.is_dir():
            raise ValueError(f"Patch path has a non-directory ancestor: {relative}")
    if path.exists() and (path.is_dir() if not directory else not path.is_dir()):
        raise ValueError(f"Patch path has conflicting file type: {relative}")
    return path


def deletion_paths(text, links):
    paths = []
    for relative in text.splitlines():
        # Deletions are file-only. Never remove hidden files or metadata.
        if relative.startswith(".") or relative.endswith("/"):
            raise ValueError(f"Unsafe deletion path: {relative!r}")
        paths.append(validated_path(relative, links))
    return paths


def finish_deletions(links):
    manifest = validated_path(MANIFEST, links)
    if not manifest.exists():
        print("No pending patch deletions.")
        return
    paths = deletion_paths(manifest.read_text(encoding="utf-8"), links)
    for path in paths:
        path.unlink(missing_ok=True)
    manifest.unlink()
    print(f"Removed {len(paths)} obsolete file(s) listed by patch.")


def apply(archive, links):
    entries = {}
    directories = set()
    for info in archive.infolist():
        name = info.filename
        if name != info.orig_filename:
            raise ValueError(f"Invalid patch member filename: {info.orig_filename!r}")
        prefix = ROOT.name + "/"
        if not name.startswith(prefix):
            raise ValueError(f"Invalid patch root: {name}")
        relative = name[len(prefix):]
        if not relative and info.is_dir():
            continue
        directory = info.is_dir()
        relative = relative[:-1] if directory else relative
        target = validated_path(relative, links, directory=directory)
        mode = info.external_attr >> 16
        kind = stat.S_IFMT(mode)
        if kind not in (0, stat.S_IFDIR if directory else stat.S_IFREG):
            raise ValueError(f"Refusing symlink or special patch entry: {name}")
        if target in entries or target in directories:
            raise ValueError(f"Duplicate patch entry: {name}")
        if directory:
            directories.add(target)
        else:
            entries[target] = info

    if not entries:
        raise ValueError("Patch archive has no files")
    for path in entries.keys() | directories:
        if any(parent in entries for parent in path.parents):
            raise ValueError(f"Patch path conflicts with file entry: {path}")
    if bad := archive.testzip():
        raise ValueError(f"Corrupted patch entry: {bad}")

    manifest = ROOT / MANIFEST
    if manifest.exists() and manifest not in entries:
        raise ValueError("Pending deletion manifest; run ./tools/apply_patch.sh --finish")
    if manifest in entries:
        paths = deletion_paths(archive.read(entries[manifest]).decode("utf-8"), links)
        if any(path == entry or path in entry.parents
               for path in paths for entry in entries.keys() | directories):
            raise ValueError("Deletion manifest conflicts with a patch entry")

    for directory in sorted(directories, key=lambda p: len(p.parts)):
        directory.mkdir(parents=True, exist_ok=True)
    for path, info in entries.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        mode = (info.external_attr >> 16) & 0o777
        if not mode:
            mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o644
        # Fresh timestamps and atomic per-file replacement. Do not retain
        # stored timestamps or privileged/special permission bits.
        temp = None
        try:
            with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
                temp = Path(out.name)
                with archive.open(info) as source:
                    shutil.copyfileobj(source, out)
            temp.chmod(mode)
            os.replace(temp, path)
        finally:
            if temp is not None:
                temp.unlink(missing_ok=True)
    if manifest.exists():
        finish_deletions(links)


def main():
    if len(sys.argv) != 3:
        print("Usage: apply_patch.sh aowis-server-epanet-<description>.zip | --finish", file=sys.stderr)
        return 2
    try:
        if Path(os.fsdecode(git("rev-parse", "--show-toplevel").strip())).resolve() != ROOT:
            raise ValueError("Expected the EPANET Git worktree root")
        links = submodule_paths()
        if sys.argv[2] == "--finish":
            finish_deletions(links)
        else:
            patch = Path(sys.argv[2]).expanduser()
            if not re.fullmatch(r"aowis-server-epanet-.+\.zip", patch.name):
                raise ValueError(f"Refusing patch {patch.name}: expected aowis-server-epanet-<description>.zip")
            with zipfile.ZipFile(patch) as archive:
                apply(archive, links)
            print(f"Applied {patch} with fresh file timestamps.", flush=True)
        # Use the updated snapshot tool if the patch replaced it.
        status = subprocess.run(["bash", str(ROOT / "tools/zip_epanet.sh")]).returncode
        if status:
            print("Patch changes are applied, but refreshing epanet.zip failed.", file=sys.stderr)
        return status
    except (OSError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile, RuntimeError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1


sys.exit(main())
PY
