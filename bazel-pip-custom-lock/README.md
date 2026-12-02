# bazel-pip-custom-lock/: a `py_binary` whose pip lock has a custom name

**Shape P (Python, pip lock under a custom name)**, an end-to-end fixture for the `ecosystem-locks.json` hand-off of
https://github.com/ohanalabs-ai/vionix-codegraph-analyzer/issues/148 (PRD `okf/prd/bazel-module-deps.md` §9.5,
fixture set E, in https://github.com/ohanalabs-ai/vionix-codegraph-analyzer/pull/149). The pip lock is
`third_party/py.lock`. No file-name rule finds it (`**/requirements*.txt` does not match): only `MODULE.bazel` names
it, in `pip.parse(requirements_lock = "//third_party:py.lock")`.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | rules_python 2.5.2 and platforms 1.1.0, a hermetic Python 3.13 toolchain, and `pip.parse` with hub `@pypi` reading `//third_party:py.lock` |
| `MODULE.bazel.lock` | The resolved module graph (`lockFileVersion` 28). `--lockfile_mode=error` passes. |
| `third_party/py.lock` | The pip requirements lock: `packaging==25.0`, pinned with both PyPI hashes |
| `third_party/BUILD.bazel` | `exports_files(["py.lock"])`, so the label resolves |
| `BUILD.bazel` | `//:server` is a `py_binary` that depends on `@pypi//packaging`. It also defines `//:linux_amd64` and `//:linux_arm64`. |
| `server.py` | `GET /healthz` returns `ok packaging=<version>` on `:$PORT` (default 8080). The version proves the dependency came from the lock. |

## Build and run

```console
cd bazel-pip-custom-lock
bazel build --lockfile_mode=error //:server
PORT=18181 ./bazel-bin/server &
curl http://127.0.0.1:18181/healthz   # ok packaging=25.0
```

Results on 2026-12-02 (macOS arm64, Bazel 9.3.3 through bazelisk):
- `bazel build //:server` succeeded, and so did the re-run with `--lockfile_mode=error`, so the committed lock is current.
- `/healthz` returned `ok packaging=25.0`.

## What an analyzer sees

| Analyzer | Without `ecosystem-locks.json` | With it |
|---|---|---|
| `bazel-module-deps` | lists `third_party/py.lock` in `ecosystem-locks.json`: format `pip-requirements`, owner `python-pip-requirements`, `owner_triggers_match: false` | the same |
| `python-pip-requirements` | no input: the tree has no `requirements*.txt` | reads `third_party/py.lock` and emits `pkg:pypi/packaging@25.0` |

CI is not wired for this shape yet.
