# pnpm-node-service/: a plain pnpm Node.js service

A Node.js `GET /healthz` service whose dependencies are locked by **pnpm**, with no Bazel and no Nix. It is the end-to-end test input for the npm-default analyzer's `pnpm-lock.yaml` reader (https://github.com/ohanalabs-ai/vionix-codegraph-analyzer/issues/151).

| File | What it does |
|---|---|
| `package.json` | express 5.3.0 (runtime) and @types/express 5.0.6 (dev), both exact. `packageManager: pnpm@12.25.1` pins pnpm |
| `pnpm-lock.yaml` | Written by pnpm 12.25.1, `lockfileVersion: '9.0'`. pnpm 11+ writes **two YAML documents**: first the env document (pnpm's own bootstrap, from `packageManager`), then the project lockfile |
| `server.js` | `GET /healthz` returns `ok` on `$PORT` (default 8080) |
| `test/healthz.test.js` | starts the app on a random port and checks `/healthz` (`node:test`, no test dependencies) |

## Build and run

Node.js 24 or newer. `npx` fetches the pinned pnpm, so no global pnpm is needed.

```console
cd pnpm-node-service
npx -y pnpm@12.25.1 install --frozen-lockfile   # fails if pnpm-lock.yaml does not match package.json
npx -y pnpm@12.25.1 test                        # 1 pass
PORT=8080 node server.js &
curl http://localhost:8080/healthz              # ok
```

CI is not wired for this directory.

## What the npm-default analyzer reports

It reads the project document and skips the env document, so pnpm itself is not reported. It finds 2 direct packages, `pkg:npm/express@5.3.0` (runtime) and `pkg:npm/%40types/express@5.0.6` (dev), plus their transitive closure from `snapshots`.
