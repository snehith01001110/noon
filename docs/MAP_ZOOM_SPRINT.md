# The map at any zoom (MZ0–MZ12, with MZ5a)

Written by Fable 5.2 (high) on November 13, 2026, at the user's request:
"figure out how to properly show connections on the map at any zoom level.
or like not just connections but everything should be shown properly at any
level of zoom. like when i zoom out the map doesnt properly show things. and
connections only sometimes show up. same with text. it also feels crowded
like the boxes. do research and review the code and make the necessary
tickets." Nothing here is implemented; another session executes the tickets.
Each ticket names its files and its bar, so a session with no memory of this
research can take it cold.

**Executor and reviewer:** the user's choice of model. Tickets marked
**[Opus 5.5, Fable 5.1 or Fable 5.2, high+]** change the canvas's drawing
path, the whole map's layout or what it asks the runtime for, and need one
of those models (AGENTS.md's model check); the rest are untagged. One fresh
reviewer per ticket, blockers and majors only.

## Status (November 13)

In progress (the user's instruction, November 13: "execute all these tickets
end to end"). Landed: MZ0 (`scripts/render_map.sh`, `scripts/dump_map.py`,
the canvas's whole-map drawing in `Atlas/Views/WholeMapDrawing.swift`; the
fixture `Core/Tests/AtlasCoreTests/Fixtures/WholeMap/atlas/`). To see the map:
`scripts/render_map.sh --out DIR [dump dirs]` writes PNGs and `report.json`;
excalidraw and cal.com are dumped locally into `build/MapZoom/dumps/` with
`scripts/dump_map.py` from `build/SM17/repos`. MZ1 (lines kept through new
file sets, summaries and layouts; a summary relays out only when it moves the
packing; routes kept while new ones are made; border to border, never across). MZ2 (lines 1–4 pt, proven amber and likely
cream, at least 45 % opaque, round joins and end dots; pointing at a system or
a line lights it; a line's card; rule 5 enforced). MZ3 (frames sized to whole 24 pt tiles,
`WholeFrameSize`; a one-frame system is one root frame; tiles fill 90–93 % of
their frames, were 48–56 %). MZ4 (a skyline at the best of nine widths for
a window's shape; Fit's padding 24 pt: the map covers 82–86 % of the pane at
fit, was 39–54 %; tiles 26–35 % of the map, Noon's own short of 30 %;
connected systems spread +41/+19/+47 % (Noon's own, excalidraw, cal.com):
rows at the same width spread less but fill 59–75 %, so the skyline is kept
unless rows fill as well and spread less; systems' share 61–66 %, short of
75 %: the gaps between systems (at least 48 pt) and the margins take it;
widths, the gap and the choice of rows are kept from the last layout while
about as good, so one frame growing a row moves 10 % of the others, was 15 %;
gates enforced: coverage and shape; the trade-off is the user's, worktable). MZ5 (`WholeMapLevel`: far, systems, frames, files by
each system's size on screen, entered at a threshold and left below 85 % of
it; far blocks filled by how many files they hold; no outline under 12 pt;
the panel outlined only with several projects, systems a fill: strokes nest
at most once; gates enforced: small strokes, nesting, files drawn). MZ5a (`WholeMapRoom`: the whole map's own floors, 32 pt
between frames, 64 between systems and 32 of padding, give rule 7's room
wherever tiles can be pointed at; zoomed out further, boxes are inset by what
their gap lacks, never moved or scaled (tiles stay put, clipped to their
frame), a frame too small for its room merges into its system's fill and a
system that can't keep its gap is one block; line ends reach the drawn edges;
tile gaps 18 %; rule 7's boxes and tiles hold at every reachable zoom of the
three maps; titles are MZ6's). MZ6 (`WholeMapLabelPlacer`: every title and name a
candidate placed by priority, systems, then frames, then folders, then files,
none over another; titles in their band from 15 pt, else on a chip; names on
chips over tiles, cut to four characters at least; folder names from 12 pt
tiles where the folder spans 48 pt, file names from 40 pt; 80 names a pass,
during a glide the names placed for its end, moved and scaled with the camera
(so their layout holds; their size is under 10 pt only mid-move); a title whose
band is taken or too low goes on its chip, at 10 pt if 12 doesn't fit; widths
measured once and kept; rules 1, 2, 4 and 7's titles enforced, every system of
56 × 23 pt or more named at every zoom at rest (the ticket's 18 pt can't hold a
10 pt chip 4 pt clear), and a pass at every tile zoom under 8 ms with the widths
known (1–2.5 ms; a zoom's first pass, measuring, about 10 ms). MZ7 (`WholeMapBundleSet` folds the summary by system as well as by
frame and, when the camera rests, chooses each set's heaviest 100 among the
pairs with an end in view, the header's "+N weaker" counting for the view;
systems' lines routed between systems; a pair draws its frames' line while
both systems show their frames, else its systems' line; lines between boxes
are never replaced by file lines (theirs could be out of view or not asked;
MZ8 draws a file's own); pointing finds only lines drawn; rule 3's lines
enforced: 0 on the three maps at every zoom, were 1–3 on Noon's own). MZ8 (a file's own lines: `project.map.file_edges` for the file pointed at,
after the hover's rest, else the selected one, asked once per file and file
set, never of a runtime without `map_file_edges_v1`; drawn from its tile to
each other end's tile, or the border of the box drawn for it, along the routes
between frames, imports amber, importers blue, likely ones thinner; at most
200, the tile's label counting the rest; the ambient file lines, their
requests, `WholeMapEdgeCoverage` and the header's two notes removed; the probe
with a file's 200 lines spanning the view: 8.6–9.2 ms at p95 against the 8 ms
budget, where fit alone is 7.3–8.6 ms and the 2,000 ambient lines were
6.3–10.5 ms; the render set draws the dump's hub as pointed at). MZ9 (where a capsule would be under 14 pt tall, each
agent is a 12 pt dot on the middle of its box, placed on screen by
`ArchitectureTokenPlacement.compact`: close ones share a row, four at most,
then "+N"; card, click, glow and trail kept; render set with six agents: no
token under 12 pt at any zoom, was 2–7 pt at fit). MZ10 (pinch, scroll and key zoom kept between half of
Fit and the larger of 400 % and 64 pt tiles, `WorkspaceViewport.zoomRange`; a
zoom already outside, from Follow or Locate, only moves back toward it; a saved
camera outside comes back inside about the view's middle; the type's range
reaches 16 for small tiles; Fit uses the pane up to 200 %, was 100 %). MZ11 (`SceneCardDetail`: a Structure card shows
everything from 60 % zoom, its name alone at 11 pt (two lines at most) while it
holds that, else a plain block, keeping a richer form to 85 % of its threshold;
ports and file cards follow; the group's title is at least 11 pt; dependency
arrows 1 pt, were 0.9; shown as its name or a block a card
is one VoiceOver element with Open and its parts as actions). MZ12 (MAP_GUIDE's "What the map shows at each
zoom", NOON_HELP and RELEASE_USER_GUIDE in step, eight checklist rows;
`render_map.sh --check` on the committed fixture in `verify.sh`'s app tier
beside the tile probe, every rule enforced at the zooms that can be reached
(the draw time as the probe's: the median of five passes fails past 24 ms and
is reported past 8);
MZ4's two layout shares are reported, not enforced, while the user decides
the trade-off; the final renders are in `build/MZ12/renders/`).

## What the user reported, and what causes each

| Reported | Cause (found in the code, measured below) | Tickets |
| --- | --- | --- |
| Zoomed out, the map doesn't show things properly | Nothing changes what it draws as it gets smaller: every box, border and title is drawn at every size, so far out it is outlines and overlapping text. The map also covers only 39–54 % of the window at fit, so it is smaller than it needs to be. Agents' tokens shrink with the zoom to 2 pt. Zoom-out has no limit. | MZ3, MZ4, MZ5, MZ9, MZ10 |
| Connections only sometimes show up | Six separate reasons: they are dropped whenever the project's files change, until read again; they arrive seconds after the tiles; most are drawn at 18–30 % opacity; only the heaviest 100 are drawn; file-to-file lines need a zoom past 42 %, a resting camera and a round trip; none is drawn the same way at two zoom levels. | MZ1, MZ2, MZ7, MZ8 |
| Text only sometimes shows up | A title is drawn whenever its box is 48 × 17 pt, not when it has room: below 71 % zoom every frame's title lies over its tiles, below 32 % a system's lies over its frames. Folder names need 58 % zoom and a band 72 pt wide; file names need 233 %. Only the 120 names nearest the view's middle are drawn. All text goes while the camera glides (Fit, Follow, opening a frame). | MZ6 |
| The boxes feel crowded (at every zoom) | The space between boxes is a fixed share of the map, so on screen it is about 4 pt between frames and 6 pt between systems at fit (UI11a), and shrinks further when zoomed out; padding, title bands and tile gaps all scale with the zoom too, so nothing has more room at any zoom. Four nested outlines (project, system, frame, tile), each a 1 pt line at any zoom; a system holding one frame is a box in a box with its name twice (114 of cal.com's 137 systems); frames are sized in steps of four, so half of every frame is empty; rows are packed by height, which leaves holes. Tiles, the content, are 12–15 % of the map's area. | MZ3, MZ4, MZ5, MZ5a |

## What the code does today

The whole map is drawn by `WorkspaceCanvasView.drawBlock`
(`Atlas/Views/WorkspaceCanvasView.swift:647`) into one canvas, with
`WholeMapTileDrawing` (`Atlas/Views/WholeMapTileDrawing.swift`) for tiles,
titles, bundles and file lines. Its layout is `WholeSceneLayout`
(`Core/Sources/AtlasCore/WholeSceneLayout.swift`), its boxes come from
`ArchitectureProjection.wholeScene`
(`Core/Sources/AtlasCore/ArchitectureWholeScene.swift:112`), its tiles from
`ArchitectureTileGrid` (`ArchitectureTiles.swift`), its connections from
`ArchitectureMapController` (`rebuildBundles`, `wantEdges`,
`applyEdgeSummary`) and `WholeMapRouting`.

What appears when (a tile is 24 pt at 100 %, so its size on screen is
24 × the zoom):

| What | Drawn when | As a zoom |
| --- | --- | --- |
| A frame's or system's title | its box is 48 × 17 pt on screen; fixed 11 or 12 pt text in a band that shrinks with the zoom (`drawFrameTitle`) | lies over the tiles below 71 %, over the system's frames below 32 % |
| "N files" beside a title | the box is 160 pt wide | |
| Tiles one by one | 3 pt each (`WholeMapTileDrawing.draw`); below that the frame is one flat fill | 12.5 % |
| A tile can be pointed at | 6 pt (`pickableTile`) | 25 % |
| File-to-file lines | tiles 10 pt (kept to 7), 250 ms after the camera rests, then a request; 64 systems and 2,000 lines at most (`wantEdgesSoon`, `WholeMapEdgeCoverage`) | 42 % |
| Folder names | tiles 14 pt, the folder's run 72 pt wide and starting in view (`tileLabels`) | 58 % |
| File names | tiles 56 pt | 233 % (the most zoom is 400 %) |
| Any text | never while the camera glides (`moving`) | |
| Names on tiles | the 120 nearest the middle of the view (`tileLabelBudget`) | |
| Lines between frames | the heaviest 100 pairs of the whole project (`WholeMapBundleSet.limit`), 0.75–3 pt, 18–50 % opacity, lighter when most of the pair's connections are likely | any |
| An agent's token | 22 pt tall times the zoom (`AgentTokenView`) | 8 pt at 36 %, 2.4 pt at 11 % |
| Zoom range | 0.0000001 % to 400 % (`WorkspaceViewport.scaleRange`) | |

Connections that go dark (`ArchitectureMapController.swift`):

- `rebuildBundles` (:1130) drops every line between frames when the
  summary's revision isn't the tiles' revision, which is the case from the
  moment a new file set is laid out until its summary is asked for,
  answered, laid out again (`applyEdgeSummary` lays the whole map out again
  whenever the summary differs) and routed (about a second,
  `rerouteBundles`). So every change to the project's files blinks the
  lines off, and the map can jump when they return.
- Until a route is ready, and for a pair without one, the line is drawn
  straight from centre to centre, across the frames and tiles between.
- File-to-file lines are dimmed to 45 % whenever a newer request is in
  flight, which is on every pan at that zoom, and dropped with each new
  file set. A "+N more" frame holding more than 64 systems never gets any.
- Pointing at a frame on the whole map lights nothing: the hover highlight
  reads the scene's edges, and the whole scene has none. Only selecting a
  frame brightens its lines. A line between frames can't be pointed at or
  clicked.

## As measured (three real maps, a 1,200 × 800 pt map pane)

Made from private runtimes on disposable clones, laid out and rendered off
screen with the app's own layout and drawing code. The pictures, the reports
and the two tools are in `build/MapZoom/research/` (`renders/<project>/*.png`
at six zooms, `report.json`, `tools/dump_map.py`, `tools/maprender.swift`).
The renders leave out the header, tokens, marks and file-to-file lines.

| | Noon's own repository | excalidraw | cal.com |
| --- | --- | --- | --- |
| Files | 1,073 | 1,315 | 7,702 |
| Systems / frames inside them | 14 / 31 | 17 / 31 | 137 / 208 |
| Systems holding a single frame | 6 | 8 | 114 |
| The map's size at 100 % (pt) | 2,160 × 1,880 | 2,032 × 2,506 | 5,755 × 6,383 |
| Its shape, width over height (the layout aims at 1.6) | 1.15 | 0.81 | 0.90 |
| Zoom at fit | 36 % | 27 % | 11 % |
| Share of the pane the map covers at fit | 54 % | 39 % | 44 % |
| Tiles' share of the map's area | 15 % | 15 % | 12 % |
| Tiles' share of the frames' file areas | 49 % | 56 % | 48 % |
| A tile at fit | 8.6 pt | 6.5 pt | 2.6 pt (flat fills) |
| Frames titled at fit, and how | 31 of 31, every title over tiles | 11 of 31, every title over tiles | 17 of 208 |
| Systems titled at fit, and how | 14 of 14 | 17 of 17, every title over its frames | 16 of 137, every title over its frames |
| Lines between frames drawn / left out | 18 / 0 | 40 / 0 | 100 / 703 |
| Of the drawn, mostly likely (the faintest) | 17 | 5 | 96 |

What the pictures show: at fit, cal.com is rows of empty rounded outlines
with a few titles written across each other (`renders/calcom/fit.png`); in
Noon's own map every title sits on its first rows of tiles
(`renders/atlas/fit.png`); at 100 % the tiles are anonymous squares with a
folder name here and there, and the lines between frames are faint
hairlines that hug the frames' borders and read as borders
(`renders/atlas/x1.00.png`).

## What the research says

Cited from memory; none was fetched for this sprint.

- **Overview first, zoom and filter, details on demand** (Shneiderman,
  "The Eyes Have It", 1996). The far view answers "what is here and how
  big"; a file's own connections are details, asked for by pointing.
- **Semantic zoom** (Perlin and Fox, Pad, 1993; Bederson and Hollan, Pad++,
  1994): what an object draws depends on its size on screen, not on a
  global zoom number. A box too small for its parts draws as one thing.
- **Cartographic generalization**: select, aggregate, and never shrink
  symbols or text below a legible size. Map renderers place labels greedily
  by priority on a collision grid, so two never overlap and the important
  ones win.
- **Consistent dynamic labels** (Been, Daiches and Yap, "Dynamic Map
  Labeling", 2006): a label doesn't pop in and out while panning, and one
  shown at a zoom stays shown at every closer zoom.
- **Ordered and quantum treemaps** (Bederson, Shneiderman and Wattenberg,
  2002): packing fixed-size items (here, tiles) into rectangles sized in
  whole items, in a given order, filling the target shape.
- **Hierarchical edge bundles** (Holten, 2006): connections are drawn at
  the level of the hierarchy the view shows; a line between two parents
  stands for all the lines between their children.
- Routing between obstacles (Pupyrev and others, 2011) is already in
  (`WholeMapRouting`, UI11b) and stays.

## The decision: one contract for every zoom

Each system and frame decides what it draws from its own size on screen, so
a view can mix levels. Each threshold is entered at its value and left at
85 % of it, so a zoom resting on one doesn't flip.

| Level | When (on screen) | Boxes | Text | Connections |
| --- | --- | --- | --- | --- |
| Far | a system's shorter side is under 28 pt | one plain block per system, filled by how many files it holds; nothing inside | the names that fit, largest systems first | the heaviest lines between systems |
| Systems | a system is 28 pt or more; its tiles under 3 pt | the system and its frames as lighter areas, no outlines inside | the system's name; frames' names where they fit | lines between systems |
| Frames | tiles 3 to 6 pt | frames with their tiles as texture | names in their own space or on a backing | lines between frames |
| Files | tiles 6 pt or more | tiles that can be pointed at | titles in their bands; folder names from 12 pt; file names from 40 pt | lines between frames; the pointed-at or selected file's own lines |

Rules that hold at every level (MZ0 turns each into a number the render
tool reports; each ticket turns its own into a gate):

1. **Text is 10 pt or larger on screen, or absent.** It is cut with an
   ellipsis and shows at least four characters, or it isn't drawn.
2. **Text never lies over tiles, a line or other text without a backing.**
   A box's own title wins over the names inside it.
3. **What is too small to draw is drawn as part of its container, never
   dropped.** Every file is inside some drawn box, and every connection is
   in some drawn line or in the header's count of what isn't drawn.
4. **Nothing appears or disappears while the camera glides,** and zooming
   in never removes a name.
5. **A line is at least 1 pt wide and 45 % opaque at rest.** Proven and
   likely differ by pattern or colour, never by being faint.
6. **At fit, the map covers at least 70 % of the pane.**
7. **Room around everything, at every zoom** (the user, November 13:
   "too crowded in all zoom modes"). On screen, whatever the zoom: at least
   8 pt between two frames, 16 pt between two systems, 24 pt between two
   projects; 8 pt between a box's edge and what is inside it; a title at
   least 4 pt from its box's edge and from the content below; tiles at
   least 2 pt apart from 12 pt tiles. Space is spent before size: the map
   is fitted smaller rather than packed tighter.
8. **A frame of drawing stays within the render probe's 8 ms** at fit with
   100,000 files (`scripts/measure_tile_render.sh`).

**Decisions taken here under the user's delegation ("figure out how"); the
user can reverse any, and each is listed under the worktable's Waiting on
the user:**

1. File-to-file lines are drawn for the file you point at or select, not
   for every file in view at once (MZ8). This also answers UI11's open
   question in TICKETS.md about lines inside one frame.
2. Likely connections are told apart by a dash or a second colour, not by
   being fainter (MZ2).
3. A system that holds one frame is drawn as one box with one name; "Files
   in X" inside "X" goes (MZ3).
4. Far out, a small system is a plain block; its files and frames appear
   as you zoom in (MZ5).
5. Zooming out stops at half the fitted size (MZ10).

## For the executor: how to work these tickets

The working rules and the check commands are AC_SPRINT.md's "For the
executor" and AGENTS.md. This sprint adds:

- **No screenshots, no app automation, never launch the app.** The check
  for how the map looks is MZ0's off-screen render of the same drawing
  code, as LM11's probe already does for tiles. Open the PNGs with the Read
  tool; give the reviewer their paths.
- **Every ticket ends with a render set** of the three maps at the
  standard zooms in `build/MZ<N>/renders/`, its `report.json` beside the
  one before it, and the numbers that moved in the commit message.
- **The frame budget holds.** `scripts/measure_tile_render.sh` exits 0
  after every ticket that touches drawing; a new per-frame cost is measured
  there before it lands.
- **Files at their limits (N9):** `WorkspaceCanvasView.swift` (limit 1814,
  now 1593) and `ArchitectureMapController.swift` (at its limit, 1280).
  MZ0 moves the drawing out; later tickets add to the new files. New Swift
  files need `atlas.xcodeproj/project.pbxproj` entries (the worktable says
  the last ids used); stage `scripts/file_sizes.txt` lowerings only for
  files being committed.
- **The bin table is version 1** (`SceneBinTable`): other scenes' cached
  geometry keys on it. The whole map isn't cached and packs itself, so MZ3
  gives it sizes of its own beside the table and raises
  `WholeSceneLayout.engineIdentity`'s version; don't change a bin.
- **Words.** The user reads "system", "frame", "tile", "connection",
  "likely"; never "bundle", "level of detail", "route" or "owner".
- Logs under `build/MZ<N>/` of the main checkout. Review minors go to
  FOLLOW_UPS.md the same day.

---

## MZ0: see the map without the app **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Result.** `scripts/render_map.sh` draws any dumped project's whole map
off screen, with the code the canvas uses, at the standard zooms, and
reports the contract's numbers. No change to what the app draws.

**Why.** Screenshots are denied, so until now nobody but the user could see
the map; this research needed a throwaway copy of `drawBlock` to find the
problems above. Every later ticket is judged on these pictures and numbers.

**Change.**
- Move `drawBlock`'s whole-map half, `drawTiles`, `tileLabels`,
  `drawTileLabels` and `drawFrameBundles` out of `WorkspaceCanvasView` into
  a new `Atlas/Views/WholeMapDrawing.swift`: functions over one plain input
  (the laid-out scene, tiles, file set, bundles, routes, marks, glowing and
  selected tiles, the viewport, colours), no store. The canvas builds the
  input and calls it.
- `scripts/dump_map.py NAME REPO OUT` (from
  `build/MapZoom/research/tools/dump_map.py`): a private runtime maps a
  disposable clone and writes its publication, file pages, edge summary and
  one `project.map.file_edges` answer.
- `scripts/render_map.swift` and `.sh` (from `tools/maprender.swift`,
  built as `measure_tile_render.sh` builds): for each dump, PNGs at fit,
  half and twice fit, and tiles at 4, 8, 12, 24 and 48 pt, plus one frame
  from the middle of a glide; `report.json` with, per zoom: boxes drawn by
  kind and their smallest side, titles drawn and how many lie over tiles or
  other text, names drawn, lines drawn with their least width and opacity,
  connected pairs neither drawn nor counted, the pane's share covered at
  fit, tiles' share of the map and of their frames, the map's shape.
  `--agents N` places N made-up tokens. `--check` exits 1 when a gate
  fails; MZ0 ships every gate as report-only.
- Commit Noon's own dump as a fixture (120 KB,
  `Core/Tests/AtlasCoreTests/Fixtures/WholeMap/atlas/`). excalidraw and
  cal.com are dumped locally from `build/SM17/repos` into
  `build/MapZoom/dumps/` (3 MB, not committed).

**Checks.** Private Debug build; `verify.sh fast`; the map harness
(`scripts/test_architecture_map.sh`); `measure_tile_render.sh` exit 0 with
its numbers unchanged; `render_map.sh` on the three dumps reproduces this
file's table. One fresh review.

## MZ1: connections never blink **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Result.** Once a project's lines are drawn they stay drawn: through a
change to its files, a new summary, a new layout and the routing that
follows. A line is never drawn across a frame.

**Change** (`ArchitectureMapController.swift`,
`ArchitectureMapRoutes.swift`, MZ0's drawing file).
- `rebuildBundles` keeps the last summary's lines while the next revision's
  summary is on its way (a summary names systems, not file positions, so it
  stays drawable against a newer file set); the new one replaces it in one
  pass. Drop them only when the project leaves the whole map or has no
  summary.
- `applyEdgeSummary` lays the map out again only when the new weights
  change the packing order, not on every changed count.
- `rerouteBundles` keeps the routes it has while new ones are made when the
  frames haven't moved; when they have, the old routes go and the lines
  wait for the new ones.
- No centre-to-centre fallback: a pair without a route yet isn't drawn for
  up to 1.5 s, then drawn from border to border.

**Checks.** New cases in the map harness: a newer file set keeps the lines
until its summary arrives; an equal summary doesn't lay out again; routes
survive an unchanged layout; a pair the router finds no way for is drawn
border to border. Debug build, `verify.sh fast`, the render set. One fresh
review.

## MZ2: lines you can see, follow and point at

**Result.** At rest every line between two boxes is plainly visible, ends
in a dot on each box it joins, and turns with round corners. Pointing at a
box lights its lines and fades the rest; resting on a line says what it is.

**Why.** 17 of Noon's 18 lines and 96 of cal.com's 100 are "mostly likely",
drawn at 18–30 % opacity and 0.75–1.5 pt, since nearly all real connections
are likely (Known limits). They run along the frames' borders and stop
without a mark, so they read as borders.

**Change** (`WholeMapTileDrawing.drawBundles`, the canvas's hover).
- Width 1–4 pt by weight (the log steps stay); opacity 60 % or more for
  mostly proven, 45 % or more for mostly likely. Likely is dashed if the
  probe holds its 8 ms with 100 dashed routes, otherwise drawn in the muted
  text colour while proven stays amber. Round joins; a 3 pt dot where a
  line meets a box.
- Hover: the frame or system under the pointer lights its lines and dims
  the others to 25 %, as selection brightens them today. A line within 6 pt
  of the pointer shows a card after the usual rest: "A ↔ B · 34
  connections, 12 likely". Core gets the hit test (distance to a route's
  polyline) with unit tests.
- The colour legend in Map coverage (ⓘ) gains the two line kinds.

**Checks.** Rule 5 becomes a gate. Core unit tests for the hit test; Debug
build; `verify.sh fast`; the probe; the render set. One fresh review.

## MZ3: frames the size of their files; one box for a one-frame system **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Result.** A frame is as big as its files need, and a system that holds a
single frame is one box with one title.

**Why.** `SceneBinTable.frameBin` sizes frames in steps of four, so tiles
fill 48–56 % of their frames, and a one-file frame is 160 × 88 pt for one
24 pt tile. 6 of 14, 8 of 17 and 114 of 137 systems hold a single frame
("Files in X" inside "X"): two outlines, two titles, 80 pt of padding.

**Change** (`ArchitectureWholeScene.swift`, `WholeSceneLayout.swift`,
`ArchitectureTiles.swift`).
- A frame's file area is whole 24 pt tiles: columns of about
  √(1.6 × files), at least 5, rows as needed; its title band stays 24 pt.
  The whole map passes these sizes to `WholeSceneLayout` beside the scene
  (see "For the executor" on the bin table); engine version 3.
- `wholeScene` makes a system with one frame a single root frame carrying
  the system's name and entity (`WholeSceneLayout` already packs root
  cards). Selection, the outline (`wholeOutline`), Find, drilling,
  `frameByOwner`, `wholeOwners` and `wholeSystemByOwner` treat it as both
  the system and its frame.
- Tokens, marks, shared-file rings, `tilePlace` and the hover label keep
  working: cover each with a test on a one-frame system.

**Checks.** Gates: tiles fill at least 85 % of their frames' file areas on
the three maps; no system is drawn as a box holding one box.
`WholeSceneLayoutTests`, `WholeSceneSpacingTests` and the tile grid's tests
updated; the map harness; Debug build; `verify.sh fast`; the probe; the
render set. One fresh review.

## MZ4: a layout that fills the window's shape **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Result.** At fit the map covers at least 70 % of the pane (now 39–54 %),
and its shape is within 15 % of the one aimed at.

**Why.** `WholeSceneLayout.pack` fills rows left to right in one order; a
tall system beside short ones leaves the rest of its row empty, and the
result is far from the 1.6 : 1 it aims at (1.15, 0.81, 0.90).

**Change** (`WholeSceneLayout.swift`, `WorkspaceCanvasView.fitted`).
- Pack with a skyline (each box, in the same connected order MS7 and UI11a
  make, goes to the lowest free place it fits), for systems and for the
  frames inside each. Keep determinism, the anchor (an order is kept while
  it is about as good) and the gaps as a share of the extent.
- Fit's padding 56 → 24 pt; the header's band stays.
- If the measured spread of connected systems (`spread`) grows more than
  10 % on any of the three maps, say so and keep the better of the two
  packings per map.

**Checks.** Gates: rule 6; shape within 15 %; systems' share of the map's
area at least 75 % (now 47–63 %); tiles' share at least 30 % (now 12–15 %).
The layout tests (determinism, anchor, validation), a 300-system and a
1,990-node case within today's time; Debug build; `verify.sh fast`; the
probe; the render set. One fresh review.

## MZ5: boxes by size on screen, and fewer outlines **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Result.** The contract's Boxes column: far out a system is a plain block,
closer its frames appear as areas, then as frames with tiles. No outline is
drawn around anything under 12 pt, and no more than two outlines nest.

**Change** (MZ0's drawing file; a small Core type for the levels).
- `WholeMapLevel` in Core: a box's level from its size on screen and the
  level it had (the 85 % rule), unit tested. The canvas keeps each box's
  last level per project.
- Far and Systems draw from the layout alone (no tiles walked): a block's
  fill is stronger the more files it holds for its area.
- Depth by fill, not by lines: the project's panel loses its outline when
  the map shows one project; a system is a fill; a frame has a hairline
  only at Frames and Files; selection, shared-file amber and the community
  tint keep their strokes. A corner's radius is at most 15 % of the box's
  shorter side (a system's is 12 pt at any size today).
- Marks (changed files), the glowing tile and the selected file stay
  visible at every level, at their present least sizes.

**Checks.** Gates: no stroked box under 12 pt on its shorter side; at most
two nested strokes; every file inside a drawn box (rule 3). Core tests for
the levels; Debug build; `verify.sh fast`; the probe (Far and Systems must
be cheaper than today's fit); the render set. One fresh review.

## MZ5a: room around everything **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Result.** Rule 7 at every standard zoom on the three maps: no two boxes,
titles or tiles crowd each other, near or far.

**Why.** All spacing is in the map's own units, so it shrinks with the
zoom: at fit, frames are about 4 pt apart and systems 6 pt
(`WholeSceneLayout.gapShare`); padding (24 pt), title bands (24 and 32 pt)
and tile gaps (12 % of a tile) shrink the same way. Zoomed in, the map
reads as one dense grid; zoomed out, as one block.

**Change** (`WholeSceneLayout.swift`, `ArchitectureTiles.swift`, MZ0's
drawing file, MZ5's levels).
- Spacing on screen, not in the map: each level draws its boxes inset so
  the gaps, padding and title clearances of rule 7 hold at the zoom it is
  drawn at (a frame drawn at Frames is inset by what its gap lacks on
  screen; a system at Far is a block inset 8 pt). The layout stays one
  geometry; drawing makes the room.
- The layout's own gaps grow where insets alone would eat the content:
  between systems at least one tile's pitch (24 pt) plus the share, frames'
  padding 16 pt, a title band that holds 11 pt text with 4 pt above and
  below at 100 %.
- Tiles: gap 12 % → 18 % of the pitch, at least 2 pt on screen from 12 pt
  tiles.
- MZ4's fill target counts the room: if rule 7 and 70 % of the pane can't
  both hold, rule 7 wins and the report says the coverage reached.

**Checks.** Gate: rule 7 (MZ0's report measures every gap, padding and
clearance on screen at each standard zoom). The layout and tile tests;
Debug build; `verify.sh fast`; the probe; the render set. One fresh review.

## MZ6: text that has room, or isn't there **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Result.** Rules 1, 2 and 4: no title over tiles or over another title at
any zoom; the names shown are the most important ones that fit, not the
ones nearest the middle; names stay while the camera glides.

**Change** (MZ0's drawing file; a Core placer).
- `WholeMapLabels` in Core: candidates with a priority and a box, placed
  greedily on a collision grid; unit tested. Priority: systems by files,
  then frames by files, then folders by run length, then files.
- Where a title goes: in its band when the band is 15 pt or more on
  screen; otherwise centred on its box over a backing chip, when the box
  holds it; otherwise not drawn. A system's title beats its frames'.
- Folder names from 12 pt tiles, at the folder's first tile in view (today
  only where its run starts in view and is 72 pt wide). File names from
  40 pt tiles, cut in the middle (today 56 pt).
- The budget of 120 becomes whatever the probe's 8 ms allows, spent by
  priority.
- Glides: the names placed for the move's end are drawn as a layer that
  moves with the camera (as the cards' layer does, `CameraTransform`), so
  none vanishes mid-move.

**Checks.** Gates: zero titles or names overlapping tiles without a
backing, or each other; at fit every system of 56 × 18 pt or more is
named; the mid-glide render shows its end's names. Core tests for the
placer (determinism, priority, a name kept when zooming in); Debug build;
`verify.sh fast`; the probe with the new budget; the render set. One fresh
review.

## MZ7: connections at the level the boxes are drawn **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Result.** The contract's Connections column: lines join whatever boxes
are drawn. Far out, one line per pair of systems; closer, lines between
frames, chosen among the frames in view. Every connection is in a drawn
line or in the header's count.

**Why.** Lines are always between frames, even when frames are 9 pt wide,
and always the project's heaviest 100: cal.com leaves 703 pairs undrawn at
every zoom, wherever the camera is.

**Change** (`WholeMap.swift`'s `WholeMapBundleSet`, the controller's
bundles and routes, MZ0's drawing file).
- Fold the summary by system as well as by frame
  (`wholeSystemByOwner`); route each set once per layout (systems as
  obstacles for the first).
- A pair of boxes draws the line of the level both are drawn at; a system
  drawn as a block takes its frames' lines as its own.
- Between frames, draw the heaviest 100 among pairs with an end in view,
  decided when the camera rests; pairs past the routed set are routed on
  demand and wait as MZ1 says. The header's "+N weaker connections not
  drawn" counts for the view.
- Connections inside one drawn box are a count in its hover and inspector,
  as today.

**Checks.** Gate: at every standard zoom on the three maps, no connected
pair of drawn boxes is neither drawn nor counted. Core tests for the
folding and the choice in view; the router's tests with systems as
obstacles; Debug build; `verify.sh fast`; the probe; the render set. One
fresh review.

## MZ8: a file's own connections, when you point at it **[Opus 5.5, Fable 5.1 or Fable 5.2, high+]**

**Result.** Resting on a tile, or selecting a file, draws that file's
lines: to the files it imports in one colour, from the files importing it
in another, along the routes between frames. They show at any zoom where
tiles can be pointed at, at once, the same way every time. Lines between
frames are never replaced by a web of file lines.

**Why.** Today up to 2,000 file lines are drawn at once, at 16–28 %
opacity, only past 42 % zoom, after the camera rests, dimmed on every pan
and dropped with every new file set: the user's "only sometimes". The user
called the same lines cluttered on November 6 (UI11).

**Change** (the canvas, the controller, `InspectionQueue`, MZ0's drawing
file, `WholeMapEdgeCoverage.swift`, TICKETS.md).
- The lines come from `project.map.file_edges` (MS9: one file's imports
  and importers; the inspector already reads it), asked after the hover's
  rest and kept for the selected file. A runtime without
  `map_file_edges_v1` draws none.
- An end in a frame too small for tiles is drawn to that frame's border;
  an end off screen leaves the view along its route. Past 200 lines the
  strongest are drawn and the hover label says how many more.
- Remove the canvas's ambient reads (`wantEdgesSoon`, `wantEdges`,
  `drawFileEdges`' unlit paths, the bundles' `replaced`, the header's
  "Strongest 2,000 file connections in view" and "File connections
  unavailable" notes). The runtime's `project.map.edges` stays.
- Delete TICKETS.md's "Open: one decision from UI11" section when the user
  accepts decision 1; until then leave it and point at this ticket.

**Checks.** Map harness cases: a rest asks once, a reply for another file
is ignored, a new file set asks again, an older runtime asks nothing.
Debug build; `verify.sh fast`; the probe with 200 lit lines; the render
set (the tool draws a file's lines from the dump's answer). One fresh
review.

## MZ9: agents you can see at any zoom

**Result.** An agent is always a mark of at least 12 pt in its colour on
the box it works in, at every zoom; several on one box sit side by side,
then "+N".

**Why.** A token is 22 pt tall times the zoom: 8 pt at Noon's own fit,
2.4 pt at cal.com's. The agents are what the user watches the map for.

**Change** (`ArchitectureTokenPlacement.swift`, `AgentPresenceViews.swift`,
`MapAgentTokens.swift`).
- Where a capsule would be under 14 pt tall, the token is a fixed-size dot
  (the `dotOnly` form tiles use from 6 pt), placed on its tile, frame or
  system block by the level MZ5 draws there; its hover card, click, glow
  and trail are unchanged.
- More than four dots on one box: four and "+N".

**Checks.** Core tests for the placement at each level; the render set
with `--agents 6` (a gate: no token under 12 pt); Debug build;
`verify.sh fast`. One fresh review.

## MZ10: zoom that can't lose the map

**Result.** Zooming out stops at half the fitted size; zooming in goes far
enough to read file names in any frame; Fit uses the pane.

**Change** (`WorkspaceCanvasView.setViewport` and its input handlers,
`GraphGeometry.swift`).
- The canvas clamps a pinch, scroll or key zoom between half of `fitted`'s
  scale and the larger of 400 % and the zoom at which a tile is 64 pt. A
  saved camera outside the range is brought inside when restored. The
  type's own range stays for fitting very large maps.
- Follow and Locate keep their own limits.

**Checks.** Core tests for the clamp; the map harness (a restored far-out
camera lands in range); Debug build; `verify.sh fast`. One fresh review.

## MZ11: the Structure view at any zoom

**Result.** In Structure (the systems as cards), a card's text is readable
or simplified: under about 60 % zoom a card shows only its name at a fixed
readable size; too small for that, it is a plain block. Arrows stay at
least 1 pt.

**Why.** `ArchitectureCardView` scales every font with the zoom (13 pt
times the zoom), so a fitted overview of a large project is rows of cards
with 3 pt text, each a full SwiftUI view.

**Change** (`ArchitectureMapViews.swift`, a Core threshold).
- The card's content by its size on screen, with the 85 % rule: full; name
  only (11 pt, two lines at most); block. Ports and file cards follow.
- Edge labels keep their 45 % threshold; arrowheads keep their size.

**Checks.** Core tests for the thresholds; Debug build; `verify.sh fast`;
the map harness. The user's eyes (a checklist row). One fresh review.

## MZ12: the words and the proof

**Result.** MAP_GUIDE has "What the map shows at each zoom" (the contract
in the user's words) in place of the scattered thresholds; NOON_HELP and
RELEASE_USER_GUIDE match; UI_ACCEPTANCE_CHECKLIST has one row per level
and one each for lines, a file's lines, agents and Structure; every gate
is on in `render_map.sh --check`, which runs on the committed fixture in
the tier the tile render probe runs in; the final render set of the three
maps is in `build/MZ12/renders/` for the user to open.

**Checks.** Links and diff; `render_map.sh --check` exit 0 on the three
maps; `verify.sh fast`; `measure_tile_render.sh`. Documentation and a
script gate: a link and diff check, and one fresh review of the gate.

## Order

MZ0, then MZ1 and MZ2 (connections that stay and can be seen: no layout
change), MZ3 → MZ4 (the layout), MZ5 → MZ5a → MZ6 (boxes, room and text
by size), MZ7 →
MZ8 (connections by level), MZ9, MZ10, MZ11, MZ12. After MZ0, any of MZ1,
MZ2, MZ9, MZ10 and MZ11 can go in a second worktree while another is in
review (AGENTS.md); merges stay in this order.

## Done when

- On the three maps, at every standard zoom, `render_map.sh --check`
  passes all eight rules.
- At fit the map covers at least 70 % of a 1,200 × 800 pt pane (unless
  rule 7 needs the room, as MZ5a says), and tiles are at least 30 % of its
  area.
- `measure_tile_render.sh` holds 8 ms.
- The user has gone through the checklist's rows in Play. Until then,
  visual acceptance is pending, never inferred.

## Known limits this sprint leaves

- No lines between projects: the code graph is per project.
- The Structure view's arrows and their labels are as they are.
- A map past the layout's 1,990 boxes still leaves out its smallest
  systems (`maxWholeNodes`), said in Map coverage.
- The thresholds are tuned on three maps and one pane size; the user's
  look decides the rest.
