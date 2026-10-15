# The systems map

Atlas draws each project as a map of its systems: the packages, services,
apps and routes it is built from, and how they connect. The map is built from
your repository's files. Atlas never runs your code, and never reads secret
values (for `.env` files it reads the names only).

## Reading the map

- **Cards** are systems. A card lists a preview of what it contains, largest
  source folders first; "+N more" means there is more inside. A folder's card
  says how many source files it has.
- **A project with one system** opens on its inside, so you see its folders
  and how they connect straight away. Back shows the one card.
- **Arrows** are connections:
  - solid arrows are proven in code, such as calls, registrations and
    imports;
  - dashed arrows come from configuration: an address one service is given
    for another, or a proxy route;
  - lighter, thinner arrows are dependencies: which code imports or
    references which.
- **Whole repository:** every project shows all mapped connections across its
  build and deployment contexts. The header keeps navigation, activity and
  Map coverage (ⓘ) together, without filters to configure.
- **Opening a system:** double-click a card, click its chevron, or select it
  and press Return. Back (⌘[), the Back button or the breadcrumbs return to
  the previous view.
- **Moving around:** drag anywhere to pan. + and − zoom, and F fits the view.
- **Outline and Find:** the outline beside the map lists every system and
  connection in the current view, and works with the keyboard and VoiceOver.
  Find (⌘F) searches systems and connections across projects.
- **The inspector:** select a system or connection to see what it is, what it
  contains and connects to, and the evidence: the files and lines Atlas read.
  "Show source" shows those lines, with secret values redacted.
- **Map coverage (ⓘ):** what Atlas mapped for each technology, and every
  place it chose not to guess, with the reason.
- **Agents on the map:** each running task has its own card beside the map,
  joined to the system it's working on. When Claude Code or Codex reads,
  searches or edits a file, the system holding it lights up briefly, and its
  badge counts the files read (an eye) or edited (a pencil). Reads made with
  shell commands count when the command plainly names the file, as in
  `cat`, `sed -n` or `rg`, and certainly ran. Only reads from the last few
  seconds light up; earlier ones are counted, not highlighted.

## What the map understands

Every repository gets its folders grouped into systems, and the packages its
manifests declare. On top of that, Atlas draws a connection only when the
whole chain of evidence is in the files. Anything else is listed under Map
coverage with a reason.

| Stack | Mapped | Not mapped yet |
| --- | --- | --- |
| Docker Compose | Services and their technology, published ports, configured addresses between services, start order | Values from `.env` or `env_file`; services across separate Compose files |
| Dockerfile, Traefik | Build stages, files copied between stages and images, Traefik routes, a Dockerfile of its own as an image that packages the code it copies | What `RUN` steps produce; development-environment Dockerfiles |
| Supabase | Edge functions, the Postgres database the migrations declare and its tables, which functions read or write which tables | Queries whose table is computed or whose database connection isn't the project's own; GitHub Actions and Cloud Run |
| Python, FastAPI | Routers and their prefixes, how the app is served, settings used by each service, imports between folders | Outgoing HTTP calls (`requests`, `httpx`); imports inside functions or conditions; projects packaged with Poetry, `setup.py` or another backend than Hatch or setuptools |
| TypeScript, JavaScript | Workspaces, Next.js routes, Express and Fastify routes, generated API-client calls, imports (lazy `import("./file.js")` too), web pages, Cloudflare Workers | Dynamic imports with a computed target, most CommonJS, imports of other projects' packages |
| Swift, Rust | Swift packages, Xcode targets and Cargo packages with their dependencies, the outside Swift packages an app uses, how a Swift app's folders use each other's types, an app launching a bundled program | Links between files of different packages; Swift code behind macros or conditional compilation |
| Go, Kubernetes | Skaffold, Kustomize resources, Kubernetes manifests, workloads, ingress, addresses through Services, gRPC calls between Go services | Helm templates, Kustomize patches and overlays, Skaffold profiles, gRPC servers written in other languages |
| Anything else | Folders and files | — |

## Limits

| Limit | What happens |
| --- | --- |
| More than 250,000 files | No map is built. Atlas says the repository is too large to map, and keeps any earlier map. |
| More than 512 MiB of text, or files over 8 MiB | Atlas reads build and deployment files first, then source code, then everything else. When your own code goes unread, the map says **"Partial map"** and why, and Map coverage lists the files. Unread images, fonts and data, and minified, vendored or generated code, don't make a map partial. Individual analyzers may have smaller parsing limits, reported in coverage. |
| Files over 16 MiB | Identified by size only, not read. |
| An analysis taking over two minutes | The update stops, and the previous map stays. |
| A view too large to lay out in a few seconds | A simpler layout is used, labelled "Basic layout". |

Symbolic links are never followed, and only the repository's own ignore rules
apply. Your global Git excludes don't hide files from the map.

**Automatic reading:** every project uses the larger reading budget, including
projects added in older Atlas versions. No checkbox is needed. Repository ignore
rules and the limits above still apply; reading a file does not mean every
language feature in it can be analyzed.

**How fast:** large projects take longer to map and use more memory. Prior
measurements of this reading profile took about 8 seconds for Kubernetes,
17 seconds for a 96,000-file kernel, and 51 seconds for 250,000 small files.
Map coverage shows the last map's time and memory. The map updates by itself
a few seconds after files change.

## When a map is incomplete

- **"Partial map":** some of your code wasn't read, either a file over 8 MiB
  (named) or files past the 512 MiB Atlas reads in all. Coverage lists them
  and gives the reading order.
- **"Structure ready. Mapping supported connections…":** the folder structure
  is shown while connections are still being worked out.
- **"Source structure ready. Connections for this stack aren't mapped
  yet."**: Atlas doesn't recognize this project's technology beyond its
  folders and packages.
- **"Map update didn't finish. Showing the previous map."**: the latest
  update failed. Retry, or keep working with the previous map.
- **"Files changed while mapping."**: Atlas waits for the files to settle,
  then maps again.
