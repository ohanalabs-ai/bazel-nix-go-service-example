#!/usr/bin/env python3
"""oci_layer.py: write one reproducible image layer (an uncompressed tar) from Bazel outputs.

LOCAL PROOF TOOL ONLY. It stands in for the layering step the platform would run after `bazel build`
(packaging strategy (i), "post-build packaging outside Bazel"): in ohanalabs-ai/github-platform that
step is TypeScript under actions/oci/, run by actions/github-script. It exists here so the README
commands of the *-binary-only examples are reproducible on a laptop. Python standard library only.

Every entry gets uid/gid 0, mtime 0 and sorted order, so the same inputs give the same layer digest.
Owner 0 is correct: the image runs as 65532, which only needs read (and, for binaries, execute) bits.

usage:
  python3 -I tools/oci_layer.py OUT.tar DEST=SRC[:MODE] ...
    DEST  absolute path in the image, e.g. /usr/local/bin/server
    SRC   a file, or a directory copied recursively (a runfiles tree). In a directory, a RELATIVE symlink
          that stays inside SRC is kept as a symlink (rules_python's venv `bin/python3 -> ../../../<interpreter>`
          must stay a link for the venv to work); every other symlink (Bazel points runfiles at the
          execroot and the source tree with absolute links) is dereferenced, as rules_pkg does.
    MODE  octal mode for a file (default: 0755 if SRC is executable, else 0644); directories are 0755
"""
import io
import os
import sys
import tarfile


def _info(name: str, kind: bytes, mode: int, size: int = 0) -> tarfile.TarInfo:
    ti = tarfile.TarInfo(name)
    ti.type = kind
    ti.mode = mode
    ti.size = size
    ti.mtime = 0
    ti.uid = ti.gid = 0
    ti.uname = ti.gname = ""
    return ti


def _inner_link(path: str, top: str) -> str | None:
    """The target of `path` if it is a relative symlink resolving inside `top`, else None."""
    if not os.path.islink(path):
        return None
    target = os.readlink(path)
    if os.path.isabs(target):
        return None
    resolved = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(path)), target))
    return target if resolved == top or resolved.startswith(top + os.sep) else None


def _entries(dest: str, src: str, mode: str | None):
    dest = dest.lstrip("/")
    if os.path.isdir(src):
        top = os.path.abspath(src)
        for root, dirs, files in os.walk(src, followlinks=True):
            rel = os.path.relpath(root, src)
            base = dest if rel == "." else f"{dest}/{rel}"
            yield base, None, 0o755
            kept = []
            for d in sorted(dirs):
                link = _inner_link(os.path.join(root, d), top)
                if link:
                    yield f"{base}/{d}", ("->", link), 0o777
                else:
                    kept.append(d)
            dirs[:] = kept
            for f in sorted(files):
                path = os.path.join(root, f)
                link = _inner_link(path, top)
                if link:
                    yield f"{base}/{f}", ("->", link), 0o777
                else:
                    yield f"{base}/{f}", path, 0o755 if os.access(path, os.X_OK) else 0o644
    else:
        m = int(mode, 8) if mode else (0o755 if os.access(src, os.X_OK) else 0o644)
        yield dest, src, m


def main(argv: list[str]) -> int:
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    out, specs = argv[1], argv[2:]
    items: dict[str, tuple[str | tuple[str, str] | None, int]] = {}
    for spec in specs:
        dest, _, rest = spec.partition("=")
        src, mode = rest, ""
        head, sep, tail = rest.rpartition(":")
        if sep and tail.isdigit():
            src, mode = head, tail
        for name, path, m in _entries(dest, src, mode or None):
            parts = name.split("/")
            for i in range(1, len(parts)):  # parent directories
                items.setdefault("/".join(parts[:i]), (None, 0o755))
            items[name] = (path, m)
    with tarfile.open(out, "w", format=tarfile.PAX_FORMAT) as tar:
        for name in sorted(items):
            path, m = items[name]
            if path is None:
                tar.addfile(_info(name + "/", tarfile.DIRTYPE, m))
            elif isinstance(path, tuple):
                ti = _info(name, tarfile.SYMTYPE, m)
                ti.linkname = path[1]
                tar.addfile(ti)
            else:
                with open(path, "rb") as fh:
                    data = fh.read()
                tar.addfile(_info(name, tarfile.REGTYPE, m, len(data)), io.BytesIO(data))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
