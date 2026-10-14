# UI21 — opened systems lay out unconnected cards as a grid

## The defect

The user reported, with a screenshot, that opening a system on the map showed
its children as one tall column. The overview, by contrast, packs them into a
rectangle. Their example was `paloma-data`, with 16 folders and no connections.

**Cause:**
- **Focus scenes** use ELK `layered` with `INCLUDE_CHILDREN`, laid out to the
  right. The layered algorithm puts every node without edges in its first
  layer, so every unconnected child landed in one column.
- **The overview** is flat (`SEPARATE_CHILDREN`), so ELK's component packing
  arranges the same cards in rows.
- **Native engine:** it already packs unconnected components into 1,600 pt
  shelves.

## The change

**Layout profile 2** (`elkjs-0.12.0+atlas-profile-2`), in
`Helpers/AtlasLayout/Sources/AtlasLayoutEngine/ELKGraph.swift`:
- **Which cards:** a group's cards that no edge touches and that have no ports.
  When a group has at least two, they become one grid block (`k<group>`), which
  takes the place of the first such card in ELK's input.
- **After layout:** each card gets its precomputed offset within the block.
- **The grid:**
  - cards in canonical order, whatever order ELK is given;
  - columns as wide as the widest card, 32 pt apart both ways;
  - the column count nearest a 1.6 aspect ratio.
- **Routes:** ELK routes around the block. The conversion's existing checks still
  refuse a route through an unrelated card, and the validator still checks the
  geometry.
- **Cached geometry:** the engine version bump means profile-1 geometry is not
  reused.
- **Cards with ports stay out of the grid.** The first run without that rule
  dropped two random corpus scenes ("missing a port").

## Checks

**Helper tests**, with two new ones:
- **Sixteen unconnected cards** make a 4 × 4 grid. The group's aspect ratio is
  between 1.2 and 2.4, and the grid is the same for any input order.
- **Six unconnected cards beside connected ones,** with boundary ports in both
  directions, form two columns inside the group, with clear routes.

**Corpora:**
- **The mixed corpus** exercises blocks: 138 of its 308 focus scenes have one.
  ELK lays out 248, against 249 before. Seed 288, a block of two cards, is now
  refused for a cross-hierarchy elbow and falls back cleanly to native. The
  test now requires at least 248.
- **The SM01 focus corpus** is unchanged at 58 of 68, but none of its scenes
  has a block.

**Review:** a light fresh review passed. Its probe ran 676 focus scenes, 286 of
them with blocks, and found no overlaps, diagonals or routes through cards,
and byte-identical output for shuffled input.

**The rest:** Core with the release helper and runtime; the layout fd, layout
workspace, canonical-scene, projection-fixture, projection and architecture-map
harnesses; the private Debug build. Logs are in `build/UI21/`.

## Pending for the user

Open a system with many unconnected children, for example a structure-only
repository's root package. It should show a rectangle of cards, not a column.
Then open one with connections, and check that its arrows still read clearly.
