# bazel-rules-js-pnpm/: a Node.js service built by Bazel with rules_js and pnpm

The same `GET /healthz` service as [`../pnpm-node-service/`](../pnpm-node-service/), built by **Bazel with rules_js**. rules_js reads `pnpm-lock.yaml` through `npm_translate_lock` and fetches every package it pins. Bazel never runs `pnpm install`. This is the `bazel-js-pnpm` shape that the Bazel analyzer PRD asks for (https://github.com/ohanalabs-ai/vionix-codegraph-analyzer/pull/149, §15 set E). It is the end-to-end input for the npm-default `pnpm-lock.yaml` reader (https://github.com/ohanalabs-ai/vionix-codegraph-analyzer/issues/151).

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | aspect_rules_js 3.6.1 and rules_nodejs 6.7.7, with a hermetic Node.js 24.22.1 toolchain. `npm.npm_translate_lock(pnpm_lock = "//:pnpm-lock.yaml")` |
| `MODULE.bazel.lock` | The resolved module graph. `--lockfile_mode=error` passes |
| `package.json` | express 5.3.0 (runtime) and @types/express 5.0.6 (dev), both exact. `packageManager: pnpm@12.25.1` |
| `pnpm-lock.yaml` | Written by `pnpm@12.25.1 install --lockfile-only`, `lockfileVersion: '9.0'`, two YAML documents (the env document, then the project) |
| `pnpm-workspace.yaml` | Only `allowBuilds: {}`. rules_js requires the list to be explicit. No dependency here runs an install script |
| `BUILD.bazel` | `npm_link_all_packages`, `//:server` (`js_binary`), `//:healthz_test` (`js_test`) |
| `server.js`, `test/healthz.test.js` | the service and its test (`node:test`) |
| `.bazelignore` | `node_modules`, which rules_js checks for (`verify_node_modules_ignored`) |

## Build, test, run

```console
cd bazel-rules-js-pnpm
bazel build //:server //:healthz_test
bazel test //:healthz_test                     # PASSED
PORT=8080 bazel run //:server &
curl http://localhost:8080/healthz             # ok
bazel build --lockfile_mode=error //:server    # MODULE.bazel.lock is current
```

To change a dependency, edit `package.json` and run `npx -y pnpm@12.25.1 install --lockfile-only`. Then rebuild: rules_js reads the new lock.

CI is not wired for this directory.

## What the npm-default analyzer reports

It finds the same 76 `pkg:npm` packages as `../pnpm-node-service/`, because both dirs lock the same dependencies. There are 2 direct packages, `pkg:npm/express@5.3.0` (runtime) and `pkg:npm/%40types/express@5.0.6` (dev), plus 74 transitive ones. pnpm itself, from the env document, is not reported. The Bazel files are not npm-default's input. The Bazel analyzer (`bazel-module-deps`) reads them and lists this lock in its `ecosystem-locks.json` artifact.
