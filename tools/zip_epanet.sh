#!/usr/bin/env bash
set -euo pipefail

# Snapshot live EPANET sources and initialized dependencies without build
# products, Git metadata or unused MSX's bundled EPANET 2.2 checkout.
project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
exec python3 - "$project_root" "$@" <<'PY'
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import zipfile


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args])


def require_worktree(repo):
    if not repo.is_dir() or Path(os.fsdecode(git(repo, "rev-parse", "--show-toplevel").strip())).resolve() != repo.resolve():
        raise ValueError(f"{repo} is not an initialized Git worktree")


def gitlinks(repo):
    paths = []
    for entry in git(repo, "ls-files", "--stage", "-z").split(b"\0"):
        if not entry:
            continue
        meta, name = entry.split(b"\t", 1)
        mode, _, stage = meta.split()
        if stage != b"0":
            raise ValueError(f"Unresolved Git index entry: {os.fsdecode(name)}")
        if mode == b"160000":
            paths.append(os.fsdecode(name))
    return paths


def excluded(relative):
    parts = relative.parts
    for part in parts:
        if (part in {".git", ".idea", ".vscode", ".qtcreator", ".vs", ".cache",
                     "CMakeFiles", "Testing", "__pycache__", "build"}
                or part.startswith("build-") or part.endswith(".dSYM")):
            return True
    name = relative.name
    return (name == ".env" or name.startswith(".env.")
            or name in {"CMakeCache.txt", "compile_commands.json", "build.ninja",
                        "rules.ninja", ".ninja_log", ".ninja_deps",
                        ".aowis-patch-delete.txt", ".DS_Store"}
            or name.endswith((".key", ".pem", ".p12", ".pfx", ".pyc", ".pyo",
                              ".o", ".obj", ".a", ".so", ".dll", ".exe",
                              ".dylib", ".pdb")) or ".so." in name)


def collect(repo, prefix, output, archive, root_name):
    require_worktree(repo)
    links = gitlinks(repo)
    names = dict.fromkeys(os.fsdecode(n) for n in
                          git(repo, "ls-files", "--cached", "--others",
                              "--exclude-standard", "-z").split(b"\0") if n)
    count = 0
    for name in names:
        # git ls-files may report an untracked nested repository as a
        # directory; only committed gitlinks are recursed into below.
        if any(name == link or name.startswith(link + "/") for link in links):
            continue
        relative = prefix / name
        path = repo / name
        if excluded(relative) or path.absolute() in (output, Path(archive.filename).absolute()):
            continue
        if not path.parent.resolve().is_relative_to(repo.resolve()):
            raise ValueError(f"Source path escapes worktree: {relative}")
        if path.is_symlink():
            # Store the link itself; never read its target into the archive.
            info = zipfile.ZipInfo(str(Path(root_name) / relative))
            info.create_system = 3
            info.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(info, os.fsencode(os.readlink(path)))
        elif path.is_file():
            archive.write(path, str(Path(root_name) / relative))
        else:
            continue  # Deleted tracked files or untracked directories.
        count += 1

    for name in links:
        relative = prefix / name
        if relative.as_posix() == "external/epanet-msx/EPANET2.2":
            continue  # Not used by AOWIS; intentionally not initialized.
        submodule = repo / name
        try:
            require_worktree(submodule)
        except (OSError, ValueError, subprocess.CalledProcessError) as exc:
            raise ValueError(f"Submodule {relative} is not initialized; run ./git_submodule_init.sh") from exc
        count += collect(submodule, relative, output, archive, root_name)
    return count


def main():
    if len(sys.argv) not in (2, 3):
        print("Usage: zip_epanet.sh [output.zip]", file=sys.stderr)
        return 2
    root = Path(sys.argv[1])
    output = Path(sys.argv[2]).expanduser() if len(sys.argv) == 3 else root.parent / "epanet.zip"
    output = output.parent.resolve() / output.name
    temporary = None
    try:
        if output.suffix != ".zip" or not output.parent.is_dir():
            raise ValueError(f"Expected a .zip output in an existing directory: {output}")
        require_worktree(root)
        # Work next to the destination for an atomic replacement. A failed
        # collection leaves any previous archive untouched.
        fd, tempname = tempfile.mkstemp(prefix=".epanet-", suffix=".zip", dir=output.parent)
        os.close(fd)
        temporary = Path(tempname)
        with zipfile.ZipFile(temporary, "w", zipfile.ZIP_DEFLATED) as archive:
            count = collect(root, Path(), output, archive, root.name)
        if not count:
            raise ValueError("No project files found")
        os.replace(temporary, output)
        print(f"Created {output} ({count} source files; unused MSX EPANET 2.2 excluded).")
        return 0
    except (OSError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


sys.exit(main())
PY
