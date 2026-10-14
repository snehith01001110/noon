# SM16.2 — the Go gRPC chain: handoff

**Result:** Online Boutique explains its Go cross-service interactions.

**In the default view:**
- The frontend calls ProductCatalogService (`GetProduct, ListProducts`),
  ShippingService (`GetQuote`) and CheckoutService (`PlaceOrder`).
- Checkout calls ProductCatalogService (`GetProduct`) and ShippingService
  (`GetQuote, ShipOrder`).
- Each call is drawn to the workload whose code registers the interface.

**The frontend → productcatalog chain:**
1. The env value `PRODUCT_CATALOG_SERVICE_ADDR` (`frontend.yaml:70`).
2. The Service selector, through SM16.1's endpoint.
3. The Skaffold artifact `src/productcatalogservice`.
4. `pb.RegisterProductCatalogServiceServer` (`server.go:143`).
5. In the frontend:
   - `mustMapEnv` (`main.go:132`) writes the address field;
   - `mustConnGRPC` (`main.go:142`) writes the connection field;
   - `pb.NewProductCatalogServiceClient(fe.productCatalogSvcConn).ListProducts`
     (`rpc.go:46-47`).

Calls to the C#, Node.js, Python and Java servers stay unresolved, with notes.
`SHOPPING_ASSISTANT_SERVICE_ADDR` makes no connection.

This completes SM16 and, with it, Checkpoint C's automated work (SM14–SM16).
Model: Claude Opus 5.5 / xhigh (session metadata), matching the plan's Opus
5.5 / high tag.

## Oracle (written first, committed `ec926f7`)

- **`online-boutique` (SM16.2):**
  - 3 interfaces, 3 `serves`, 5 `calls`, each with method labels;
  - `interface`, `calls` and `serves` are complete;
  - forbidden: CartService and PaymentService interfaces, and any call or
    `serves` in `kroot`.

  Each call's citations were reviewed line by line, and no other writes to the
  connection or address fields exist.
- **`synthetic/grpc-guards` (new):** one resolved chain, plus every guard the
  plan names, each confirmed to withhold for its own reason (its note):
  - the unused proto `demo.Unused`;
  - the colliding short name (`demo.Api` vs `other.Api`);
  - the unmatched namespace (`echo.prod`);
  - the dynamic helper input (a computed key);
  - the extra field write (`s.extraConn = nil`);
  - the missing binding (`MISSING_ADDR`).

## Runtime

- **`go_grpc`** (`architecture/grpc.rs`, VERSION 1, part of the code level):
  the rules and bounds are in PROTOCOL.
  - **Helper summaries come from the syntax tree.** A unit test caught a
    substring check accepting `*target = os.Getenv(key) + ":80"`. Each helper
    needs exactly one write, with exactly the recognized value.
- **SM16.1's `kubernetes` adapter** now exports `Declarations.workloads`:
  - each workload's entity and context;
  - its Skaffold artifact source, with the artifact and image lines;
  - its resolved endpoints, with their proof.

  Artifacts keep their `image`/`context` citation sites.

## Checks

- Rust 300 (after the repairs), including the helper-summary test (near
  misses not summarized) and the write, nesting and scaling guards.
- Oracles at SM16.2: 23 pass, 1 skipped. Citations: 24 cases OK.
- The Swift validator accepts 46/46 dumps. The FastAPI and Atlas outputs are
  unchanged.
- Core 209: the Boutique test now checks the 5 drawn calls with their labels,
  on the refreshed fixture.
- The projection check (852 files).
- Live suites at `877ef83`: worker, protocol, determinism and refresh pass.
  Task context passes, with its opt-in pre-SM12 migration test skipped.

## Limits

- **Go only.** Interfaces need Go server registrations; other languages' gRPC
  servers are not analyzed.
- **Aliased imports only.** Clients and registrations are followed only
  through an aliased import of a module-local generated package.
- **The package at the artifact directory only.** Its subpackages are not
  read.
- **Two helper forms.** No other helper shapes, wrappers or interface-typed
  connections are followed.
- **Conservative by name.** A field is withheld when any name it is read
  through is reassigned anywhere in the package, or when any struct holding
  it is replaced.
- **Reflection elsewhere is not seen.** Another package's decoder filling the
  same struct (`json.Unmarshal`) is not detected. It matters only when the
  same field is also set with `mustMapEnv`.

## Review

One light fresh review of `c153783` confirmed:
- the 5 Boutique calls and their labels are complete and correct against
  source;
- the colliding-name and unused-proto guards hold;
- the SM16.1 export changes no emitted record.

It reproduced 4 majors, each a false `calls`:

1. **Missed writes.** Only writes through a typed receiver or local counted.
   Parameters, aliases, `&x.F` held elsewhere, positional literals, range
   targets, `(*s).F` and package-level closures were missed.
   - **Now:** writes are counted by field name across every node of every
     file. That covers assignments, increments, range targets, keyed and
     positional literals, and `&x.F` anywhere except a recognized helper
     argument.
   - A pointer write outside a helper, or a `reflect`/`unsafe` import,
     withholds the whole package.
2. **Partly read packages still claimed.**
   - **Now:** any non-test `.go` file of the directory that was not kept, a
     parse failure, a spent node budget or too many calls withholds all calls
     from the package, with a `call_unresolved` note. Interfaces from seen
     registrations stay.
3. **Helper inputs rewritten.**
   - **Now:** a summary requires the key or address parameter and the
     target or connection parameter never to be reassigned or addressed. Writes
     to `*target` are matched structurally, through parentheses.
4. **Another container's env.** Endpoints from an init or sidecar container
   were credited to the Go container.
   - **Now:** each endpoint records its container, and only the env of the
     container that runs the artifact counts.

**Also:**
- the calls' proof keeps every endpoint step, including the Service
  selector;
- line lookups use a per-file newline index (they were quadratic on hostile
  single-line files).

**New guards:**
- in `synthetic/grpc-guards`: a field rewritten through a function
  parameter, and an address set only in an init container;
- unit tests for aliases, positional literals, package-level closures, range
  targets, taken addresses, pointer writes, reflection, unread files and
  rewritten helper inputs.

**After the repairs:**
- Rust 297, clippy clean.
- Oracles at SM16.2: 23 pass, 1 skipped. Citations: 24 cases OK.
- The Swift validator accepts 46/46 dumps.
- Online Boutique: the same relations; only the calls' proof gained the
  selector steps.
- Core 209, on the refreshed fixture.
- The projection check, and the worker suite.

**Confirmation round 1** (`6c78273`, fresh release build): all four original
majors are fixed. Every repro is withheld for its intended reason. Two new
issues, now repaired:

- **A, the local-client check:** it re-walked the whole function for every
  `cl := …` (quadratic and uncharged; 10,000 declarations timed out at
  120 s).
  - **Now:** each function or function literal gets one cached table of
    bindings and method uses, charged to the package node budget.
  - 10,000 declarations take about 0.5 s in a debug test.
  - There is also a deadline check after parsing.
- **B, nested struct values:** replacing a nested struct value
  (`s.c = clients{}`, `s.c = o.c`) did not count as writing its fields.
  - **Now:** fields record their declared types, embedded fields included.
    Writing a field that holds a package struct (by value or pointer) writes
    every field inside it, transitively.
  - The same applies to taking its address, to keyed literals, and to
    replacing a struct-typed variable (`z = o`, `t = &server{}`, a
    redeclaring `:=`).

**Tests:**
- `replacing_a_struct_value_writes_every_field_it_holds`: a zero value, a
  copy, a replaced variable, a new value, an embedded struct; plus the
  control that a nested field written once still resolves.
- `many_local_clients_are_read_in_linear_time`.

**Kept:** a decoder writing the same struct by reflection from another
package (`json.Unmarshal`) is not seen. It matters only when the same field
is also set with `mustMapEnv`.

**After the repairs:**
- Rust 299.
- Oracles at SM16.2: 23 pass, 1 skipped.
- The Swift validator accepts 46/46 dumps.
- Online Boutique unchanged.
- The worker suite.

**Confirmation round 2** (`88dbd88`, fresh release build): A and B are
fixed. 10,000 local clients publish in 0.4 s, and both nested-struct repros
claim no call. Two more issues, now repaired:

- **Memory:** each whole-value replacement pushed one write per field it
  held. 3,000 fields × 3,000 assignments reached 1.8 GB.
  - **Now:** each field keeps at most two writes (two never resolve).
    Replacements only collect struct types, which are expanded once at the
    end with a visited set.
  - Test: 3,000 × 3,000 stays bounded and fast.
- **A `:=` variable replaced through a function result** (`c = fresh()`)
  was not counted.
  - **Now:** every field selected through a name (`x.F`, `x.c.F`, method
    calls excluded) is recorded package-wide. Any reassignment of that name
    (`=`, a range target, a redeclaring `:=`) writes all of them, and the
    structs they hold. No type information is needed.
  - Tests: a function result, and a range target.

**After the repairs:**
- Rust 300, clippy clean.
- Oracles at SM16.2: 23 pass, 1 skipped.
- The Swift validator accepts 46/46 dumps.
- Online Boutique byte-identical.
- The worker suite.

**Confirmation round 3** (`877ef83`, fresh release build): **PASS**, with
no remaining blockers or majors.

| Probe | Result |
| --- | --- |
| 3,000 fields × 3,000 `z = o` | 24 MB peak, 0.3 s (was 1.8 GB) |
| 12,000 fields × 30,000 `z = o` | 69 MB peak, 0.4 s (projected about 70 GB before) |
| `c := clients{}`, then `c = fresh()` | no call |
| The same without the reassignment (control) | still calls `demo.Echo` |
| 10,000 local clients in one function | 0.4 s, linear |

In both memory cases the base call still resolves. The reviewer noted the
approach is conservative: a name reassigned anywhere in the package withholds
calls through every field selected via that name. Online Boutique loses no
true call.

**Integrated:** merge `MERGE_SM16_2`.
