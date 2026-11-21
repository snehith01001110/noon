# The systems map

Noon draws each project as a map of its systems: the packages, services,
apps and routes it is built from, and how they connect. The map is built from
your repository's files. Noon never runs your code, and never reads secret
values (for `.env` files it reads the names only).

## Reading the map

- **First screen:** a project opens on its whole map: every system as a
  group of frames holding its files as tiles, with the connections between
  them. The grid button beside the project's name switches to the
  structure (the systems as cards, with what their manifests declare) and
  back; Noon remembers the choice for each project.
- **At each zoom:** see "What the map shows at each zoom" below: what is
  drawn, named and connected from far out to a file's tile.
- **Tiles:** each file is a tile in the frame of the system holding it, in
  bands by folder. A frame is as big as its files need; a system whose files
  are all in one frame is that one box, named for the system. Far out, a
  system too small for its frames is one plain block, darker the more files
  it holds; its frames, then its files, appear as you zoom in. Zoom in and the folders' names, then the files' names,
  appear; rest on a tile to see its file, click it to select the file, and
  double-click it to open it. The tiles come from Noon's index of the
  project's files, made after its map (see "While the whole map loads"
  below).

- **Cards** are systems. A card lists a preview of what it contains, largest
  source folders first; "+N more" means there is more inside. A folder's card
  says how many source files it has.
- **Folders no system holds** are cards of their own beside the systems.
  The repository's card, listed last and named after the repository, holds
  the rest: the files at the top of the repository, documentation, hidden
  folders and the Xcode project bundle. So every file in the repository is on
  a card of the whole-repository view. Opening the repository's card shows
  just those folders; the packages drawn beside it aren't repeated inside it.
- **A project with one system and no loose folders** opens on that system's
  inside, so you see its folders and how they connect straight away. Back
  shows the overview.
- **Arrows** are connections:
  - solid arrows are proven in code, such as calls, registrations and
    imports;
  - dashed arrows come from configuration: an address one service is given
    for another, or a proxy route;
  - lighter, thinner arrows are dependencies: which code imports or
    references which.
- **Connections in the details (whole map):** a selected system lists its
  imports of other systems and theirs of it, with how many are likely; a
  selected file lists the files it imports and the files importing it, each
  opening that file; the project's details list its most imported files.
- **Colours on the whole map's tiles:** a file a task changed is filled in
  its agent's colour (a deleted one dashed in it); a file two tasks changed
  has a dashed amber ring, a possible conflict; the selected file has an
  amber outline; the file an agent is on now glows in its colour; folders
  are bands a shade apart. Rest on a tile to see who changed it ("Changed
  by “Fix the parser” and “Add a cache”"). Map coverage (ⓘ) lists the colours too. Only
  tasks listed in Tasks mark files; an archived task's changes aren't drawn.
- **Communities (the palette button):** colours the whole map's systems by
  community: systems whose files import each other more than they import the
  rest. A community isn't a system or a team, just where the imports cluster;
  the header names the largest, and their most imported files show on
  hover.
- **Placement on the whole map:** systems that import each other most sit
  next to each other, across rows as well as along them, and keep their
  places when the map is made again unless the connections changed a lot.
  Each system goes to the highest free place it fits, so the map fills a
  window-shaped area without holes beside tall systems, and Fit leaves a
  narrow margin.
  Systems and their files keep room on screen at every zoom: about 8 points
  between files' boxes, 16 between systems and 8 inside a system; zoomed out,
  boxes are drawn a little smaller to keep it, and a system too small to keep
  room around its parts is one block.
- **Connections on the whole map:** lines join the systems whose files import
  each other, thicker for more imports (amber when mostly proven, light cream
  when mostly likely, a dot where each meets its system), running in the gaps between the
  systems (never across one) and merging where they share a way. They stay
  drawn while Noon reads changed files and maps them again; a new line waits
  a moment for its way between the systems, and if none is found it runs
  from one system's edge to the other's. The heaviest 100 are drawn, and the
  line beside the Whole map button counts them all, how many are likely, and
  the imports Noon couldn't resolve, by language. Point at a system (or select
  it) to brighten its lines while the others step back; rest on a line to see
  the two systems it joins and how many imports it stands for. What isn't
  drawn is said beside the counts: the lighter connections past the heaviest
  100 with an end in view.
- **A file's own connections:** rest on a file's tile (or select the file) and
  its lines are drawn at once: amber to the files it imports, blue from the
  files importing it, along the ways between the systems; thinner when only
  likely. A file in a box too small for tiles is reached at that box's edge,
  and one off screen leaves the view along its way. Past 200, the strongest
  are drawn and the file's label says how many more. The lines between boxes
  stay as they are.
- **Likely connections (whole map):** a lighter, thinner line between files means Noon
  matched a name to the one place it is declared (a Swift type called or
  used inside an extension, a file behind conditional compilation) without
  proving it as a compiler would. A stronger one is proven. Names declared in
  more than one place are never guessed: they are counted under Map
  coverage (ⓘ).
- **Whole repository:** every project shows all mapped connections across its
  build and deployment contexts. The header keeps navigation, activity and
  Map coverage (ⓘ) together, without filters to configure.
- **Opening a system:** double-click a card, click its chevron, or select it
  and press Return. Back (⌘[), the Back button or the breadcrumbs return to
  the previous view.
- **Down to files:** a folder with no systems inside opens the same way, and
  its inside is its files: one small card per file (its name and a kind
  icon; files the map doesn't read for systems are dimmed; a name two files
  share shows each one's subfolder), in name order: up to 120, the first by
  name among the first 200 files listed, then an "and N more" card that
  selects the folder (its details list every file). Click a file card for its details (path, its folder,
  Open, Reveal in Explorer, Open in your editor, Copy Path, and the agents
  whose last read or edit was this file); double-click it, or press Return,
  to open it in a tab. An agent whose last touch is a file in the open folder
  stands on that file's card. The files are read when the folder opens (and
  again when the map is republished or you open it again), never by
  themselves.
- **Moving around:** drag anywhere to pan. + and − zoom, and F fits the view.
- **Hovering:** point at a system and its connections light up, with the
  systems at their other ends outlined; its other connections fade. Rest on a
  connection and a card names its two ends, what kind it is (proven in code,
  from configuration, or a dependency), the connections it stands for and
  where its evidence is; click it for the full details and source. Panning or
  zooming clears the hover.
- **Zoom, Follow and Find:** pinch or scroll to zoom (+ and − with the map
  focused); Fit (F) shows everything. Follow keeps every agent on screen:
  one agent sits in the middle, zoomed onto the system (on the whole map,
  the frame) it works in, and the camera glides after it as it moves; several
  are framed together, zooming out as far as needed; with none, the map
  fits. Panning, zooming, Fit, Locate on Map or navigating turns Follow off.
  Find (⌘F) searches systems and connections across projects.
- **Several projects:** the map shows the projects you choose (the sidebar's
  eyes, the toolbar's menu). Noon arranges them in rows to fit the window's
  shape, in the sidebar's order, each computer's projects together, the
  first one's title naming the computer ("This Mac", or the computer's name)
  when more than one computer is shown. Noon arranges them again when you
  change what the map shows, press Fit, or resize the window while the map
  is fitted, and keeps that arrangement until then (it is saved with the
  camera); a project whose map changes moves only the projects after it; a
  collapsed project keeps its place in the order as its header alone.
- **The inspector:** select a system or connection to see what it is, what it
  contains and connects to, and the evidence: the files and lines Noon read.
  "Show Source" shows those lines, with secret values redacted.
- **Map coverage (ⓘ):** what Noon mapped for each technology, and every
  place it chose not to guess, with the reason.
- **An agent in another project:** when a task's agent reads or edits a
  file of another project in Noon, its token moves to that file in that
  project, with a trail; if the map doesn't show that project, Noon adds it
  (the camera stays). Its row and card say where it is: "in backend", "in
  another task's copy of backend", or, in amber, "in backend's own folder,
  not a copy" (an edit there isn't reviewed or merged with the task). Hide
  the project again and the token waits beside the task's own project,
  saying where it is. A task that also works in other projects ("Also works
  in") works in its own copy of each, so its token moves onto their tiles
  without the amber flag, and its changed files light in each project.
  Only projects in Noon count, and only what the
  agents' hooks report (their file tools, plain shell reads and writes,
  Codex's patches).
- **Agents on the map:** each task is an agent with a color and one name,
  the task's (the title the agent gives its conversation, until you rename
  it). Its small token
  stands on the system holding the file it last read, searched, edited or
  changed, shows that file's name while the task runs, and moves, with a
  short trail, when the agent moves. A file at the top of the repository or in
  `docs/` puts it on the repository's card. Before any activity it waits on
  the system you selected for the task, or beside its project, as it does
  when the view is inside a system that doesn't hold its file (one you
  opened, or the one a single-system project opens on). When several agents work in one
  system, each keeps its own token, side by side along its top edge in
  agent-number order. A token keeps its size on screen at every zoom: where
  its name fits at 10 pt or more it is a tag (a capsule with the agent's dot
  and name, and the file on a wide one) that stops growing at 100 %; elsewhere
  (a crowded system, below about 90 %, on a file's tile) it is the agent's
  mark, a 16 pt disc of its colour on a dark rim. While the agent works a
  halo of its colour surrounds the mark and a ring leaves its edge every
  1.5 s, travelling 10 pt out as it fades (a tag's outline does the same).
  Settings → Notifications → Agent attention makes this louder: Bold widens
  the halo and the ring's travel; Loud draws a working token huge: a mark
  sits on a disc of its colour about 60 pt across, and a tag in a band of its
  colour 12 pt wide, beating with the ring (they cover the tiles under them,
  never the other agents' tokens, and take no clicks).
  The mark is circled when selected and carries an amber badge when the
  agent needs you (red when it failed). On the whole map an agent's mark sits
  on the middle of its file's tile; zoomed out until a tag would be under
  14 pt, every agent's mark sits on the middle of the box it works in. Marks
  close together sit side by side, four at most, then "+N". Its card, click
  and trail are the same.
  - **Rest on a token** to see the agent's card: its name and state, its task,
    what it last did and how long ago, how many files it changed and which
    files another agent changed too, with Open Task and Show Changes. The card
    stays while the pointer is on it.
  - A system lights up briefly, in the agent's color, when an agent reads,
    searches or edits a file in it; its badge shows the agents with work
    there and counts files read (an eye) or edited (a pencil). Only activity
    from the last few seconds lights up.
  - Reads made with shell commands count when the command plainly names the
    file, as in `cat`, `sed -n` or `rg`, and certainly ran.
  - **Every save counts, whatever the agent:** Noon watches each task's
    workspace, so a file any program writes there (the agent's tools, a shell
    command like `sed -i`, Codex, Gemini CLI, OpenCode, a custom command, a
    formatter) moves the agent's token within about a second, unless the
    repository ignores the file. A task Noon has no hooks for (Gemini CLI,
    OpenCode, a custom command, Codex without hooks) shows Working, with the
    token glowing, while its files change and its terminal prints (your own
    save into an idle task's folder doesn't count), and a terminal mark
    otherwise; Noon sees its edits but not its reads.
  - **Tasks** in the navigator lists each agent with what it last did and how
    many files it changed; Locate shows it on the map. Shared-file details
    appear in Changes. Click a token or a row to open the task.
  - **Rename an agent** by clicking its name at the top of the task, or with
    Rename… in its menu. Leave the name empty to go back to the title the
    agent gave its conversation. A removed task's color goes to the next new
    one.
  - **Shared files:** when two agents change the same file, both Changes
    lists say so by name, the merge check names them, and the system's badge
    shows their two colors overlapping; its tooltip names the shared files.
    That's a possible conflict, not a confirmed one: merge one task, then
    check the other.

## What the map shows at each zoom

The whole map decides what to draw from how big each box is on screen, not
from a zoom setting, so the same system can be a block while a larger one
beside it already shows its files. Each step is taken a little later on the
way back (at 85 % of where it came), so a zoom resting on a threshold
doesn't flicker.

| How big on screen | Boxes | Names | Lines | Agents |
| --- | --- | --- | --- | --- |
| A system under 28 pt and its tiles under 3 pt | One plain block, darker the more files it holds | The system's name on a chip when the block holds it | One line per pair of systems | A 16 pt mark in its colour on the block |
| A system from 28 pt | The system, its frames as areas | Its name in its band, else on a chip | Lines between systems still one block, between frames once both systems show theirs | Marks while a tag would be under 14 pt |
| Tiles from 3 pt | Each file a tile in its frame, in bands by folder | Frames' names; folders' from 12 pt tiles where the folder spans 48 pt | As above | Marks on the files' tiles, 16 pt at every zoom |
| Tiles from 6 pt | Tiles you can point at, click and double-click | Files' names on their tiles from 40 pt tiles | A file you point at or select draws its own lines | As above |

- **Names** are 10 pt or more, never over each other or over tiles without
  their own backing; a name that doesn't fit is cut with "…" (a file's in
  the middle) to four characters at least, or waits until you zoom in. The
  most important win when there isn't room for all: systems, then frames,
  then folders, then files. Names stay while the map glides.
- **Room:** at every zoom you can reach, about 8 pt between frames, 16 between
  systems, 8 inside a system and 4 around a title.
- **Lines** stay drawn through new files, summaries and layouts, never cross a
  box, and are never fainter than 45 %; the heaviest 100 with an end in view
  are drawn, the rest counted beside the Whole map button.
- **Zoom:** out to half the fitted size, so the map can't get lost; in until a
  file's tile is 64 pt (at least 400 %). Fit fills the pane, up to 200 % for
  a small map.
- **Structure (the grid button):** from about 60 % a system's card shows
  everything; below that only its name at 11 pt; too small for that, a plain
  block. Ports and file cards follow; arrows stay at least 1 pt.

## What the map understands

Every repository gets its folders grouped into systems, and the packages its
manifests declare. On top of that, Noon draws a connection only when the
whole chain of evidence is in the files. Anything else is listed under Map
coverage with a reason.

| Stack | Mapped | Not mapped yet |
| --- | --- | --- |
| Docker Compose | Services and their technology, published ports, configured addresses between services, start order | Values from `.env` or `env_file`; services across separate Compose files |
| Dockerfile, Traefik | Build stages, files copied between stages and images, Traefik routes, a Dockerfile of its own as an image that packages the code it copies | What `RUN` steps produce; development-environment Dockerfiles |
| Supabase | Edge functions, the Postgres database the migrations declare and its tables, which functions read or write which tables | Queries whose table is computed or whose database connection isn't the project's own; GitHub Actions and Cloud Run |
| Python, FastAPI | Routers and their prefixes, how the app is served, settings used by each service, imports between folders | Outgoing HTTP calls (`requests`, `httpx`); imports inside functions or conditions; projects packaged with Poetry, `setup.py` or another backend than Hatch or setuptools |
| TypeScript, JavaScript | Workspaces, Next.js routes, Express and Fastify routes, generated API-client calls, imports (lazy `import("./file.js")` too), web pages, Cloudflare Workers | Dynamic imports with a computed target, most CommonJS, imports of other projects' packages |
| Swift, Rust | Swift packages, Xcode targets (with the folders they compile, in older projects too) and Cargo packages with their dependencies, the outside Swift packages an app uses, how a Swift app's folders use each other's types, an app launching a bundled program. On the whole map, which Swift files use which (lighter where Noon matched a type's name rather than proving it), and which Rust files declare or use which modules (lighter for `use` paths and conditional modules) | On the systems map, links between files of different packages; a type name declared in several places; a folder two targets compile from stays a folder of its own |
| Go, Kubernetes | Skaffold, Kustomize resources, Kubernetes manifests, workloads, ingress, addresses through Services, gRPC calls between Go services | Helm templates, Kustomize patches and overlays, Skaffold profiles, gRPC servers written in other languages |
| Anything else | Folders and files | — |

## Connections between files (the whole map)

The whole map's lines come from Noon's index of each project's files, which
reads every file's imports. A proven connection is one the language's own
tools would make the same way; a likely one is Noon's best reading where it
can't prove it. Likely connections are drawn lighter (and thinner between files)
and counted apart in Map coverage (ⓘ) and the details. A name declared in more
than one place is never guessed.

| Language | Proven | Likely | Left unresolved |
| --- | --- | --- | --- |
| TypeScript, JavaScript | Relative imports and `require`s, `tsconfig` `paths` and `baseUrl`, workspace packages through their `package.json` | A workspace package found by its name alone; imports through a configuration Noon could read only leniently; Node-style lookup when `moduleResolution` is omitted; the nearest configuration for a file outside its declared scope | npm packages, assets, and `tsconfig` shapes Noon doesn't read yet (common in large monorepos) |
| Python | Imports between your own modules and packages | A script's import of a module beside it (scripts run from their own folder); imports inside functions or conditions; files that change `sys.path` or the import machinery | Third-party and standard-library modules, by design |
| Swift | A type declared once, used from a Swift package target Noon read in full | The same in an Xcode app's folders, or where Noon matched a type's name (a call, an extension) | Names declared in several places; very large generated files |
| Rust | `mod` declarations with one file | `use` paths, including other crates of the repository by their library name; conditional and `#[path]` modules | Crates from outside the repository |
| Go | (none yet: Go's module rules aren't proven) | A file importing a package of its own module, to that package's files | Modules outside the repository |
| Java, Kotlin | An import of a declaration exactly one file declares: a Java class, interface, enum or record (also a nested type, or the class of a static import), a Kotlin class, object, alias, or top-level function or property; Java and Kotlin import each other's | A wildcard import (`a.b.*`), to the files of `a.b` declaring a name the file uses; a declaration of the file's own package it names (in Kotlin also a top-level function it calls); a name several modules declare, to the one nearest the file; a Java type a file Noon couldn't read may also declare | The JDK, the Kotlin standard library and other libraries; a name several files declare with none nearest; Gradle's `.kts` scripts |
| C#, C++, Ruby, PHP, Dart | — | — | Their files are tiles, without connections |

TypeScript and JavaScript configuration is read as data, never executed.
Relative JSON/JSONC `extends` chains preserve each config's path origins;
`paths` supports one wildcard and ordered fallback targets, with `baseUrl`
when supplied. A shared config found by a workspace package's unique name
is likely. Missing `moduleResolution` uses Node-style lookup only as likely,
as does applying the nearest config to an excluded file (imports can bring
excluded files into a program). Ambiguous aliases and duplicate package names
are not guessed. External npm packages and absent generated files remain
unresolved; after a fallback, the failure reason describes that attempt rather
than the strict resolver's initial configuration refusal. The code graph loads
package manifests, named project configs and their inherited configs before
source files, with other JSON last, within its existing 32 MiB web scan
budget, so a large source tree cannot crowd out its shared configuration.
Sources beyond the remaining budget are reported as partial coverage.

## Limits

| Limit | What happens |
| --- | --- |
| More than 250,000 files | The map holds 250,000 of them: build and deployment files first, then source code, then the rest in path order. It says **"Partial map"** and how many files aren't on it. |
| More than 1,000,000 files | No map is built. Noon says the repository is too large to map, and keeps any earlier map. |
| More than 16,384 source folders, folders nested more than 128 deep, or 25,000 folder groups | Folder groups stop at the deepest level that fits, and the map says **"Partial map: Folder groups stop N folders deep"**. Files in deeper folders are in the enclosing folder's group. |
| More than 512 MiB of text, or files over 8 MiB | Noon reads build and deployment files first, then source code, then everything else. When your own code goes unread, the map says **"Partial map"** and why, and Map coverage lists the files. Unread images, fonts and data, and minified, vendored or generated code, don't make a map partial. Individual analyzers may have smaller parsing limits, reported in coverage. |
| Files over 16 MiB | Identified by size only, not read. |
| Large images, fonts or data Noon doesn't read (over the per-file limit, or past the 512 MiB in all) | Identified by size only, not opened, so gigabytes of assets don't slow the map. |
| A sparse checkout | Files outside it aren't on disk, so they aren't mapped; Map coverage counts them. |
| An analysis taking over two minutes | The update stops, and the previous map stays. On a first map, the folders and packages found before then stay, without connections. |
| A view too large to lay out in a few seconds | A simpler layout is used, labelled "Basic layout", and Help → Troubleshooting → Reveal Logs notes it. When Noon's layout helper itself had failed, the next time you open the view or the map changes after a few seconds it tries its usual layout again. |

Symbolic links are never followed, and only the repository's own ignore rules
apply. Your global Git excludes don't hide files from the map. Files the Mac
and editors write as you work are never part of it, even when committed:
Finder's `.DS_Store`, `._` files, Xcode's window state, and Vim, Emacs,
JetBrains and Kate swap and backup files, and the temporary files their
saves write. Saving them never starts a new map.

**Automatic reading:** every project uses the larger reading budget, including
projects added in older Noon versions. No checkbox is needed. Repository ignore
rules and the limits above still apply; reading a file does not mean every
language feature in it can be analyzed.

**How fast:** large projects take longer to map and use more memory. Prior
measurements of this reading profile took about 8 seconds for Kubernetes,
17 seconds for a 96,000-file kernel, and 51 seconds for 250,000 small files.
Map coverage shows the last map's time and memory. The map updates by itself
a few seconds after files change.

## When a map is incomplete

- **"Partial map":** something the map would show was left out, and the line
  says what: some of your code wasn't read (a file over 8 MiB, named, or files
  past the 512 MiB Noon reads in all), an analyzer reached one of its limits
  (for example a Compose file with more profiles than it reads), or a kind of
  connection was left out because the map would be too large. Coverage lists
  every limit and gives the reading order. If one of Noon's analyzers stops
  unexpectedly, the line says which ("The web import analysis stopped
  unexpectedly…"); what doesn't depend on it is still shown. That is a bug in Noon:
  Help → Troubleshooting → Reveal Logs has where it happened, without your files' contents.
- **"Connections between files in Go aren't mapped yet; the map shows their
  folders and packages."**: a real share of your code is in a language whose
  connections Noon doesn't draw yet; the line names up to four. Its folders
  and packages are on the map, and agents working there still show.
- **While a map is made,** the status line says what Noon is doing ("Reading
  files: 12,345 of 250,000 · 0:42"), or how many other projects' maps go
  first, with **Cancel**. Cancelling keeps the map shown, and no new map
  starts on its own, not even when a task ends, until you choose **Map
  Again** (or reopen Noon). A first map cancelled while its connections were
  mapped keeps its folders and packages ("Mapping was cancelled. Showing
  folders and packages; connections weren't mapped.").
- **While the whole map loads** ("Indexing 12,400 of 31,435 files…", then
  "Reading 31,435 files…"): Noon indexes a project's files after its map is
  made, the first time and whenever a new version of Noon reads files
  differently, then places them as tiles. Until they appear, the frames show
  their systems with "Indexing files…" inside. A large project takes a few
  minutes; later updates only read what changed. Indexing pauses while any
  project's map is made ("Indexing paused while a map is made"), and resumes
  by itself. On the whole map this line comes first; the map's own notes (a
  partial map, languages whose connections aren't drawn) follow below it.
- **"The files show once the project's map is complete."**: the map shown
  has folders and packages only (a first map still making its connections,
  or one whose connections failed or were cancelled; the line below says
  which). Files are indexed from a complete map, so the frames read "No
  files yet" until there is one.
- **"No files to show: Noon found none to index in this project."**: an
  empty repository, for example. **Show Structure** shows its systems.
- **"Couldn't index this project's files: …"**: the index failed, for the
  reason given; the whole map keeps the files last indexed, if any. Help →
  Troubleshooting → Reveal Logs has more.
- **"Couldn't read this project's files. Trying again…"**: Noon reads them
  again by itself, a little later each time.
- **"Structure ready. Mapping supported connections…":** a project's first
  map shows its folders and packages as soon as they're found, while
  connections are still being worked out. When a project already has a map,
  that map stays shown until the new one is complete.
- **"Mapping connections took too long. Showing folders and packages."**, or
  **"Couldn't map connections."**: a first map's connections didn't finish;
  its folders and packages are shown. Retry maps them again.
- **"Showing folders and packages; connections weren't mapped."**: the map
  shown has folders and packages only (for example one kept from an older
  version of Noon). Refresh maps its connections.
- **"Map update didn't finish. Showing the previous map."**: the latest
  update failed. Retry, or keep working with the previous map.
- **"Files changed while mapping."**: Noon waits for the files to settle,
  then maps again.
- **"Noon can't read this project's map."**: the map that was
  made doesn't pass the app's checks (a damaged map, or a bug in Noon). Noon
  shows the last map it could read, if any, and tries again only when a new
  map is made. Update Noon if this keeps happening, or send its log (Help →
  Troubleshooting → Reveal Logs), which names what failed.
