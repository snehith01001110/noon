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

- Rust 295, including the helper-summary test (near misses not summarized).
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

REVIEW_PENDING
