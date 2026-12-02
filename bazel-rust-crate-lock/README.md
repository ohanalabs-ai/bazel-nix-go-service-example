# bazel-rust-crate-lock/: a `rust_binary` whose Cargo lock has a custom name

**Shape R (Rust, Cargo lock under a custom name)**, an end-to-end fixture for the `ecosystem-locks.json` hand-off of
https://github.com/ohanalabs-ai/vionix-codegraph-analyzer/issues/148 (PRD `okf/prd/bazel-module-deps.md` §9.5,
fixture set E, in https://github.com/ohanalabs-ai/vionix-codegraph-analyzer/pull/149). The crate lock is
`third_party/Cargo.bazel.lock`, a real `Cargo.lock`-format file under another name. No file-name rule finds it
(`**/Cargo.lock` does not match): only `MODULE.bazel` names it, in
`crate.from_cargo(cargo_lockfile = "//third_party:Cargo.bazel.lock")`. There is no file named `Cargo.lock` in this
directory.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | rules_rust 0.75.0 and platforms 1.1.0, a Rust 1.91.1 toolchain, and crate_universe's `crate.from_cargo` with hub `@crates` |
| `MODULE.bazel.lock` | The resolved module graph (`lockFileVersion` 28). `--lockfile_mode=error` passes. |
| `third_party/Cargo.toml` | The crates of `//:server`: `tiny_http = "=0.12.0"` (an empty `lib.rs` makes it a valid package) |
| `third_party/Cargo.bazel.lock` | The Cargo lock: tiny_http 0.12.0 and its 4 dependencies, written by `cargo generate-lockfile` and renamed |
| `third_party/BUILD.bazel` | exports the manifest, the lock and `lib.rs`, so the labels resolve |
| `BUILD.bazel` | `//:server` is a `rust_binary` that depends on `@crates//:tiny_http`. It also defines `//:linux_amd64` and `//:linux_arm64`. |
| `src/main.rs` | `GET /healthz` returns `ok` on `:$PORT` (default 8080) |

## Build and run

```console
cd bazel-rust-crate-lock
bazel build --lockfile_mode=error //:server
PORT=18182 ./bazel-bin/server &
curl http://127.0.0.1:18182/healthz   # ok
```

To change the crates, edit `third_party/Cargo.toml`, then regenerate the lock and rename it back:

```console
cd third_party && cp Cargo.bazel.lock Cargo.lock && cargo update && mv Cargo.lock Cargo.bazel.lock
```

Results on 2026-12-02 (macOS arm64, Bazel 9.3.3 through bazelisk):
- `bazel build //:server` succeeded. The first build fetched the Rust toolchain and took about 4.5 minutes.
- The re-run with `--lockfile_mode=error` succeeded, so the committed lock is current.
- `/healthz` returned `ok`.

## What an analyzer sees

| Analyzer | Without `ecosystem-locks.json` | With it |
|---|---|---|
| `bazel-module-deps` | lists `third_party/Cargo.bazel.lock` in `ecosystem-locks.json`: format `cargo-lock`, owner `rust-cargo-default`, `owner_triggers_match: false` | the same |
| `rust-cargo-default` | finds `third_party/Cargo.toml` but no lock beside it: declared crates only | reads `third_party/Cargo.bazel.lock` as that manifest's lock: `pkg:cargo/tiny_http@0.12.0` and its transitive crates |

CI is not wired for this shape yet.
