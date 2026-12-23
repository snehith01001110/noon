# Noon's brand

Noon's look comes from one idea: the sun at its highest point, when nothing is
in shadow. That's the product's promise too: you can see where every agent is
working. The logo, the app and [thenoonlight.com](https://thenoonlight.com)
share everything here.

## The logo

A lowercase **n** drawn as the sun's path across the sky, with the sun at the
top of it. The two legs stand side by side, like the agents.

- **Logo:** the word, with the sun inside its first n,
  [`brand/noon-logo.svg`](brand/noon-logo.svg). Both n's are the same arch, so the
  word reads the same from either end. It has an `-on-light` version with dark
  letters and an orange sun. Use this wherever there's room for the name.
- **Mark:** the n and sun alone, [`brand/noon-mark.svg`](brand/noon-mark.svg), for
  small squares such as favicons. Never set it, or the app icon, beside or above
  the logo: that reads as "n noon".
- **App icon:** the mark on a warm near-black tile lit from above,
  [`brand/noon-icon-1024.png`](brand/noon-icon-1024.png). At 32 px and under the
  arch is drawn heavier, so the gap around the sun stays open.

Keep the sun inside the arch and the arch's feet square: a disc above an arch
reads as a person, and round feet as a magnet. Don't recolour the mark with
agent colours, add a shadow, or use it smaller than 16 px.

`scripts/render-brand.swift` draws all of this from one set of numbers; change
the logo there. In the app, the `NoonMark` view repeats the display numbers.

## Colours

The colours are the **noonlight** theme
([themes](https://github.com/snehith01001110/snehithnayak.github.io/tree/main/themes)):
a warm near-black, cream text, and amber light. Names below are the theme's.

| Role | Colour | Theme key |
| --- | --- | --- |
| Background | `#0f0e0c` | `editor.background` |
| Sidebar, toolbar | `#0b0a08` | `panel.background` |
| Panel, card | `#181511` | `elevated_surface.background` |
| Raised, hover | `#211d18` | `element.hover` |
| Line | `#332f29` | `border` |
| Text | `#ebdbb2` | `text` |
| Muted text | `#a89984` | `text.muted` |
| Accent, attention | `#d8a657` | `text.accent`, `warning` |
| Accent under the pointer | `#e78a4e` | `button.hoverBackground` |
| On the accent | `#0f0e0c` | `button.foreground` |
| Working, links | `#7daea3` | `info`, `link_text` |
| Success, new files | `#a9b665` | `created` |
| Error, deleted files | `#ea6962` | `error` |

**A user's theme** (Settings → Appearance) is a Zed theme file, read by
`ThemePalette` in AtlasCore; `AtlasTheme` and the terminals draw in the one
chosen. The keys above give its colours, and what a file leaves out comes from
its nearest colour. The meanings below hold in every theme: `warning` is the
accent too, never the theme's own `text.accent`, which in many is blue like an
agent at work; agents' colours never change. Dark themes only. New drawing code
reads `AtlasTheme` where it draws, never into a stored property;
`render_screens.sh --theme scripts/fixtures/themes/blueprint.json` shows what
doesn't follow.

**What each colour means:**
- **Amber** is what's waiting for you (a question, an approval, attention, a
  warning, a modified file) and the primary action. On the map it also outlines
  the selected system, frame or file, where nothing else is amber; a selected
  row in a list is a neutral fill, so a selected task never looks like a
  waiting one (UI3, November 6).
- **Aqua** is an agent at work, and a link (one link colour everywhere). It's
  never amber, which would read as waiting.
- **Agents** are aqua, pink, green, blue (`#7c9fd4`), violet (`#b497d6`), teal,
  in that order. The website's demos use the first three. None is amber, amber
  under the pointer or red, so no agent looks selected, stuck or failed (UI3
  replaced orange, which was the accent's hover colour, and cream, which was
  the text's). An agent's colour only marks it; it never fills a card.
- **Red** in the interface is what failed (errors, refused operations, a
  failed merge) and deletions; never amber. In code it's the theme's keyword
  colour.
- **A file's mark** (ED5: the Explorer, tabs, the path over a file, Go to File,
  Search) takes the code palette's colours, by language, as VS Code's file icons
  do; never its red, which beside a name would read as a failure. On the map
  files keep plain symbols: colour there is an agent.

**Text on amber is dark, never white.** White on amber has a contrast of 2.2:1;
dark has 8.7:1. Use `AtlasProminentButtonStyle` and `AtlasSegmentedControl`, not
the system's prominent button or segmented control: they draw a white label, and
the button turns grey in an inactive window.

**Where Noon differs from the theme,** in each case for legibility (the app
keeps text at 4.5:1 or more; the tests check it):
- Comments use `terminal.dim_foreground` (`#928374`, 5.3:1), as `comment`
  (`#7f7567`) is 4.3:1.
- ANSI bright black uses the same colour, as the theme's (`#665c54`) is 3.0:1
  and agents print grey text with it.
- System controls, through the asset catalog's accent colour and the app's tint,
  use `terminal.ansi.dim_yellow` (`#a88754`). macOS draws white text on them, for
  example in alerts, so it's darker than the app's own accent (3.4:1, against
  2.2:1).
- Selected terminal text is `text` on `element.selected`, as SwiftTerm draws
  selections in one colour.

## Type

- **App:** the system font, with SF Mono in terminals and the editor.
- **Website:** the system font for text, JetBrains Mono for small labels and
  code.
- **The name:** in sentences it's "Noon". The lowercase form is only the
  drawn logo. "Atlas" stays the codebase's name and is never shown to users.
