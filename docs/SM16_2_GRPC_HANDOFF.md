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

- Rust 297 (after the repairs), including the helper-summary test (near misses not summarized).
- Oracles at SM16.2: 23 pass, 1 skipped. Citations: 24 cases OK.
- The Swift validator accepts 46/46 dumps. The FastAPI and Atlas outputs are
  unchanged.
- Core 209: the Boutique test now checks the 5 drawn calls with their labels,
  on the refreshed fixture.
- The projection check (852 files).
- Live suites: worker, protocol, determinism and refresh pass. Task context passes, with its opt-in pre-SM12 migration test skipped.

## Limits

- **Go only.** Interfaces need Go server registrations; other languages' gRPC
  servers are not analyzed.
- **Aliased imports only.** Clients and registrations are followed only
  through an aliased import of a module-local generated package.
- **The package at the artifact directory only.** Its subpackages are not
  read.
- **Two helper forms.** No other helper shapes, wrappers or interface-typed
  connections are followed.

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

CONFIRMATION_PENDING
