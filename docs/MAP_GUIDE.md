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
- **All, Interactions, Dependencies:** the map shows every connection it has
  (All). *Interactions* keeps only how running systems talk to each other,
  and *Dependencies* only which code imports or references which. The numbers
  say how many of each this view has.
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
| More than 50,000 files | No map is built. Atlas says the repository is too large to map, and keeps any earlier map. Turning on **Read everything** in Map coverage (ⓘ) maps up to 250,000 files. |
| More than 256 MiB of text, or files over 1 MiB | Atlas reads build and deployment files first, then source code, then everything else. When your own code goes unread, the map says **"Partial map"** and why, and Map coverage lists the files. Unread images, fonts and data, and minified, vendored or generated code, don't make a map partial. **Read everything** raises this to 512 MiB, and to 8 MiB per file. |
| Files over 16 MiB | Identified by size only, not read. |
| An analysis taking over two minutes | The update stops, and the previous map stays. |
| A view too large to lay out in a few seconds | A simpler layout is used, labelled "Basic layout". |

Symbolic links are never followed, and only the repository's own ignore rules
apply. Your global Git excludes don't hide files from the map.

**How fast:** on an Apple Silicon Mac, maps of typical repositories appear in
under a second. A 7,700-file monorepo is read completely in about 3 to 5
seconds. A 31,000-file repository (Kubernetes) takes about 7 to 11 seconds,
with one test file over 1 MiB left unread, so its map says "Partial map" and
names it; Read everything reads it too. The map updates by itself a few
seconds after files change, and Atlas stays responsive while it works.

**Read everything:** a per-project choice in Map coverage (ⓘ). It reads up to
250,000 files and 512 MiB of text. Large projects then take longer to map and
use more memory: about 15 seconds for a 96,000-file kernel, and about 50
seconds for 250,000 files. Map coverage shows what the last map took. The
choice is kept when Atlas restarts, and when the folder is removed and added
again.

## When a map is incomplete

- **"Partial map":** some of your code wasn't read, either a file over 1 MiB
  (named) or files past the 256 MiB Atlas reads in all. Coverage lists them
  and gives the reading order. Read everything reads more.
- **"Structure ready. Mapping supported connections…":** the folder structure
  is shown while connections are still being worked out.
- **"Source structure ready. Connections for this stack aren't mapped
  yet."**: Atlas doesn't recognize this project's technology beyond its
  folders and packages.
- **"Map update didn't finish. Showing the previous map."**: the latest
  update failed. Retry, or keep working with the previous map.
- **"Files changed while mapping."**: Atlas waits for the files to settle,
  then maps again.
