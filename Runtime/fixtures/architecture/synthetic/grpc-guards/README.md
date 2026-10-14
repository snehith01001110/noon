# grpc-guards (synthetic)

Written by hand for SM16.2; every fact cites `files.json`. A Skaffold config
builds three Go workloads (`web`, `echo`, `api`) and deploys them through one
Kustomization.

## Expected

- **One resolved chain:** `web` → `demo.Echo` (`Say`).
  - `mustMapEnv(&s.echoAddr, "ECHO_ADDR")` and `mustConnGRPC(ctx,
    &s.echoConn, s.echoAddr)` are the fields' only writes.
  - `ECHO_ADDR = "echo:7000"` reaches Service `echo`, which selects workload
    `echo`.
  - `echo` registers `demo.Echo` (`RegisterEchoServer`).
- **Interfaces (complete):** `demo.Echo` under `echo`, and `other.Api` under
  `api`. Each has a `serves`.

## Guards: each client reaches no interface

| Client field | Guard | Why no call |
| --- | --- | --- |
| `extraConn` | Extra field write | `s.extraConn = nil` is a second write, so the field has no single resolved write. |
| `dynConn` | Dynamic helper input | `mustMapEnv(&s.dynAddr, key)`: the key is computed, not a literal. |
| `otherConn` | Unmatched namespace | `OTHER_ADDR = "echo.prod:7000"`: no Service `echo` in namespace `prod`, so no endpoint. |
| `missingConn` | Missing binding | `MISSING_ADDR` is not set in the Deployment, so no endpoint. |
| `paramConn` | Write through a parameter | `rewire(ctx, s)` runs `mustConnGRPC(ctx, &t.paramConn, t.apiAddr)` on its parameter `t`. Writes count by field name across the package, so the field has two writes. |
| `initConn` | Another container's env | `INIT_ADDR` is set only in the `setup` init container. The Go container never receives it. |
| `apiConn` | Colliding short name | `web` calls `demo.Api` through `API_ADDR`. The workload it reaches registers `other.Api`, which shares only the short name `Api`. |

`demo.Unused` is generated in both `demo` packages, and no server registers
it, so it is no interface (an unused proto). These give `call_unresolved`
notes on `web`. `calls` and `serves` are complete.
