# online-boutique — Skaffold, Kustomize and Kubernetes (SM16)

- **Corpus:** `microservices-demo` (GoogleCloudPlatform/microservices-demo,
  Online Boutique), commit `38e7348eb289eb5b87c0c6e8cb19ced0449dc389`,
  Apache-2.0 (`LICENSE`).
- **Scope:** `full`. SM16.1 covers deployment declarations; SM16.2 will add the
  Go code level (the gRPC client and server chain).
- **How the facts were written:** from reading `skaffold.yaml`, every
  `kustomization.yaml`, and the manifests at the pinned commit. A small line
  scanner located the cited lines. Every env address and Service was read by
  hand: the Deployments' `*_ADDR` values, and each Service's name, selector and
  ports.

## Expected (SM16.1)

**Contexts (complete, 4):**
- **`skaffold`:** `skaffold.yaml`. Its two configs: `app` (artifacts, plus
  Kustomize `kubernetes-manifests`) and `loadgenerator` (`requires: app`,
  plus raw YAML `kubernetes-manifests/loadgenerator.yaml`).
- **`app`:** Kustomize `kubernetes-manifests/kustomization.yaml`, under
  Skaffold. It is the default context: the Kustomization of the first Skaffold
  config.
- **`loadgen`:** Kubernetes `kubernetes-manifests/loadgenerator.yaml`, the
  `loadgenerator` config's raw manifest, under Skaffold.
- **`kroot`:** Kustomize `kustomize/kustomization.yaml` with its base
  `kustomize/base/kustomization.yaml`. A root kustomization: no other
  kustomization or Skaffold config references it. Its `components:` list is
  commented out, so it is empty (`null`).

**Entities:**
- **In `app`:** 11 workloads, each a Deployment named by `metadata.name`.
  - `redis-cart` is a `datastore` with technology `redis`, from image
    `redis:alpine`.
  - The others are `application`s.
  - Ingress `frontend-external:80` (a LoadBalancer Service), whose parent is
    `frontend`, which its selector matches.
- **In `loadgen`:** `loadgenerator`.
- **In `kroot`:** the same 11, plus `loadgenerator` (`base` lists it), and the
  same ingress.

**Relations (`configured_endpoint`, complete):** a workload's container env
value `name:port` names a Service in the same context. The Service's selector
matches exactly one workload's pod labels, and `port` is one of the Service's
ports. Each relation is labelled with the env name and cites the env lines and
the Service's name, selector and port.
- **In `app` (15):**
  - frontend → productcatalog, currency, cart, recommendation, shipping,
    checkout, ad;
  - checkout → productcatalog, shipping, payment, email, currency, cart;
  - recommendation → productcatalog;
  - cart → redis-cart (`REDIS_ADDR`).
- **In `kroot` (16):** the same 15, plus loadgenerator → frontend
  (`FRONTEND_ADDR`, `frontend:80`).

**Coverage notes (`unresolved_destination`):**
- `frontend`, in `app` and in `kroot`: `SHOPPING_ASSISTANT_SERVICE_ADDR` is
  `shoppingassistantservice:80`, and no Service of that name is in either
  context.
- `loadgenerator`, in `loadgen`: `FRONTEND_ADDR` names Service `frontend`,
  which is declared in `app`, not in `loadgen`.

**Complete:**
- `contexts: true`;
- kinds `datastore` and `ingress`;
- families `configured_endpoint`, `routes` and `starts_after`.

**Forbidden:**
- an application `shoppingassistantservice`;
- an application `loadgenerator` in `app`.

## Expected (SM16.2): the Go gRPC chain

**Interfaces (complete, 3), homed in `app` under their server workload:**
- `hipstershop.ProductCatalogService`, under `productcatalogservice`;
- `hipstershop.ShippingService`, under `shippingservice`;
- `hipstershop.CheckoutService`, under `checkoutservice`.

Each is named by the `ServiceName` in its server's own generated
`genproto/demo_grpc.pb.go`, and cited with the server's
`pb.Register…ServiceServer(srv, svc)`.

**`serves` (complete, 3):** each server workload → its interface. The proof
is the registration, the generated service, and the Skaffold artifact whose
`context` (`src/<service>`) holds that code.

**`calls` (complete, 5),** protocol `grpc`, labelled with the methods called:
- frontend → ProductCatalogService, `GetProduct, ListProducts`;
- frontend → ShippingService, `GetQuote`;
- frontend → CheckoutService, `PlaceOrder`;
- checkoutservice → ProductCatalogService, `GetProduct` (through
  `cl := pb.New…Client(cs.productCatalogSvcConn)`, then `cl.GetProduct`);
- checkoutservice → ShippingService, `GetQuote, ShipOrder`.

**The chain** (frontend → ProductCatalogService):
1. `kubernetes-manifests/frontend.yaml:70`: `PRODUCT_CATALOG_SERVICE_ADDR =
   "productcatalogservice:3550"`.
2. Service `productcatalogservice` selects the Deployment (SM16.1), whose image
   is the Skaffold artifact built from `src/productcatalogservice`.
3. There, `server.go:143` registers ProductCatalogService.
4. In the frontend's code (artifact `src/frontend`), `main.go:132`
   `mustMapEnv(&svc.productCatalogSvcAddr, "PRODUCT_CATALOG_SERVICE_ADDR")`
   writes the address field, and `main.go:142` `mustConnGRPC(ctx,
   &svc.productCatalogSvcConn, svc.productCatalogSvcAddr)` writes the
   connection field from it. These are the only writes of the two fields in
   the package.
5. `rpc.go:46-47` and `:52-53` call `pb.NewProductCatalogServiceClient(
   fe.productCatalogSvcConn)` → `ListProducts` and `GetProduct`.

**Forbidden:**
- interfaces `hipstershop.CartService` and `hipstershop.PaymentService`;
- any `calls` or `serves` in `kroot`.

### Judgment calls (SM16.2)

1. **Go only.** Interfaces come from Go server registrations. Calls to the
   C#, Node.js, Python and Java servers (cart, currency, payment, email,
   recommendation, ad) stay unresolved. Generated client code in a Go module is
   not a server.
2. **Package-scoped field flow.**
   - A field (struct type and name) must have exactly one write in its
     package: `mustMapEnv(&x.F, "LITERAL")` or `mustConnGRPC(ctx, &x.C, x.F)`.
     These are small local helpers whose bodies are read: `*target =
     os.Getenv(key)`, and `*conn, err = grpc.NewClient(addr, …)`.
   - Any other write, a computed key or an unread helper withholds the field.
3. **Client forms:** `pb.NewXClient(r.C).Method(…)`, or a local `cl :=
   pb.NewXClient(r.C)` never reassigned, then `cl.Method(…)` in the same
   function.
4. **Matching.** The client's generated `NewXClient` names the full service.
   The call reaches an interface only when its address env:
   - is a literal in the client workload's manifest;
   - names a Service that selects a workload (the SM16.1 endpoint);
   - and that workload's artifact code registers the same full service name.
5. **SHOPPING_ASSISTANT_SERVICE_ADDR** is mapped (`main.go:139`) but never
   connected, and no Service of its name exists, so there is no call.

## Judgment calls

1. **The literal Kustomize subset.** A kustomization is read only when every
   key is `apiVersion`, `kind`, `metadata` or `resources`, and `components` is
   absent, null or empty.
   - `resources` entries are relative YAML files, or directories holding a
     `kustomization.yaml` (a base, read the same way; its inputs follow its
     parent's). Remote URLs are not read.
   - Anything else (`components`, `patches`, `images`, `namespace`,
     `namePrefix`, labels, generators) can change the objects, so the context is
     withheld with a note. This covers the three `kustomize/tests/*`
     kustomizations.
   - `kind: Component` files are not contexts.
2. **Contexts are what a tool deploys:**
   - Skaffold configs and their manifests;
   - root kustomizations, which nothing else includes.

   YAML no context reaches is not read: `release/kubernetes-manifests.yaml`,
   `istio-manifests/`, and the Helm chart (templates). So copies of the same
   objects do not multiply.
3. **The loadgenerator is not in `app`,** although its file sits beside the
   kustomization: `kustomization.yaml` lists ten resources and not
   `loadgenerator.yaml`. Skaffold deploys it as raw YAML from the
   `loadgenerator` config, which is its own context.
4. **No relation across contexts.** A `configured_endpoint` needs its context,
   and both ends must be homed there (PROTOCOL). In a cluster, `loadgen` and
   `app` share a namespace, so the loadgenerator does reach the frontend. That
   connection is recorded as an unresolved note, not claimed.
5. **Services are not entities.** A ClusterIP Service is how a name reaches
   pods, so it appears in the endpoint's proof. A LoadBalancer or NodePort
   Service is an `ingress` named `<service>:<port>`, under the one workload
   its selector matches.
6. **The default context.** Defaultness was a Compose notion. It now also
   marks the Kustomize or raw context of the first Skaffold config, so the map
   opens on what `skaffold run` deploys.
7. **Images and artifacts.**
   - A workload's container image that equals a Skaffold artifact `image`, in
     a context of that Skaffold file, is built from the artifact's `context`
     directory. This is recorded in the workload's detail, and SM16.2
     attributes the code there to the workload.
   - In `kroot`, the images are registry-qualified release images
     (`us-central1-docker.pkg.dev/…/frontend:v0.10.7`), not artifacts, so no
     source is claimed.

## Not enumerated

- **Go modules and code (SM16.2):** gRPC servers, clients, and the
  `mustMapEnv`/`mustConnGRPC` field flow in `src/frontend/main.go`.
- **Skaffold profiles:** `gcb`, `debug` (it patches cartservice's
  Dockerfile) and `network-policies` (it adds a Kustomize path). Profiles are
  not evaluated. Only the default config is read.
- **ServiceAccounts, probes, resources and security contexts.**
- **Source groups, and the two npm packages** (`paymentservice`,
  `grpc-currency-service`).
