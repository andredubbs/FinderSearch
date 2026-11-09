# Audit: storage app round r1 (2026-11-09)

Andrew: "these are terrible. theres no way it used all our tools. i need an audit". He's right. This lists every estate design tool or rule that applied, whether round r1 used it, and the evidence. Nothing here is softened.

## Scorecard

| Tool or rule | What it's for | Used in r1? | Evidence |
|---|---|---|---|
| TASTE.md, START-HERE, REFERENCES.md, APP-STUDY.md | His rules and approved work | Text only | Read the text. Never opened the approved images or the app-study strips myself. |
| Approved seeds (graftling engraved world, Plant Journal Reel, portfolio Engraved/Harvest, greenhouse-atlas) | "Seed every new design from approved work" | **No** | Not opened. Directions came from my own metaphors. |
| `recall` (his past asks about this surface) | Build on what he already said | **No** | Installed at `~/.local/bin/recall`; never run. |
| Notion "Fast frontend" plan, "Design pack", Research Library + Oct 31 design digest | The estate's design process and research | **No** | Never fetched. design-and-ship step 00 says read these first. |
| design-and-ship skill | The one path for UI | Partly | Read from git (it isn't installed). Followed the round steps, skipped seeds, research and the tools table. |
| `impeccable` launcher (`scripts/impeccable context`) + `craft-floor.md` | Context loading and quality floor before every UI edit | **No** | The launcher was never run; craft-floor.md was never read. The reviewer agent read critique heuristics only. |
| impeccable polish / distill / bolder / quieter | Refining after critique | **No** | — |
| `shaders` skill / Paper Shaders | Real shader and texture techniques | **No** | Textures were written from memory in `Canvas` (contours, grain, dither). TASTE explicitly cuts this: "Find real shader tools and repos before writing textures from memory." |
| Image route via `claude-push` to Codex | Icon and illustration comps from an image model | **No** | `claude-push` is installed. I wrote "no image route" without checking, so that blocker was false. Icons were typed as code, which TASTE cuts. |
| `prototype` skill | Variants behind a picker, shown one at a time | **No** | — |
| `swiftui-shot` | Headless SwiftUI renders | Yes | 13 renders plus icons and calibration. |
| `SHOT_RENDERER=appkit-offscreen` | Real macOS controls in renders | **No** | I drew fake traffic lights, fake toolbars and fake buttons. |
| Calibration (rebuild the best reference first) | Prove the craft before inventing | Yes | DaisyDisk rebuild, side by side. |
| Are.na `design-feed.py` | His reference library | Weak | A subagent ran it. The hits were mostly off-topic, and none was named as an influence in a direction. |
| References gathered from the subject | Directions grow from references | Backwards | The references arrived after I had already picked the three metaphors. |
| hallmark `sloplint.mjs`, design-taste-frontend `lint.mjs` | Anti-slop lint | **No** | — |
| `design-check` / `live-look` | Mechanical checks plus taste lint | **No** | Installed; never run (mainly for web, but the taste lint and detector parts apply). |
| `apple-design`, `emil-design-eng`, `animate` / motion skills | Native feel, polish, motion | **No** | There is no motion in any direction. |
| `break-ui` | Worst-case catalogue behind a toggle | Partly | One worst-case render for one direction only. |
| Independent critique | A reviewer outside my own reasoning | Yes, weak | One general agent, two passes, judging against rules rather than against his approved work. |
| Open Design / Claude Design bridge / Figma | Real design canvas tools | **No** | Availability was never checked (web-foundry `docs/OPEN_DESIGN_PROTOCOL.md`, `CLAUDE_DESIGN_BRIDGE.md`, `FIGMA_PROTOCOL.md`). |
| web-foundry `packages/tokens` directions | Existing direction sources | **No** | Never checked. |
| `nameLint`, `taste.py`, Notion review page | Names, recording verdicts, where he reads | Yes | — |

Out of about 25 applicable tools and rules: 5 were used properly, 5 partly or weakly, and 15 not at all.

## Root causes

1. **I built my own checklist** from three documents instead of starting at the estate's entry points (Fast frontend plan, Design pack, recall, research digest). So whole layers of tooling never came up.
2. **Everything was hand-made by the model:** the textures, the icons, the window chrome and the illustrations. This is the exact pattern behind his earlier cuts ("like a kid made it", "sterile AI", "use real tools and tech stack").
3. **The directions came from my metaphors,** not from his approved work or from references he picked. References were collected afterwards to justify them.
4. **The critique graded against rules, not against his taste.** A reviewer with the same blind spots signed off on fixes to surface defects. The directions themselves were never compared with the work he approved.
5. **The layouts are still dashboards:** a chart plus columns of rows. That's what APP-STUDY says not to open on.
6. **I declared blockers without checking them:** "no image route", "design-tools missing". That made gaps look like the environment's fault.

## What a real round needs

1. **Read first:** recall on this surface; Notion Fast frontend, Design pack and the latest digest; the approved seed images; the APP-STUDY strips.
2. **Run the impeccable launcher** and read craft-floor before any UI.
3. **References before directions:** Are.na queries he can pick from, named in the brief.
4. **Real techniques:** a ported shader from Paper Shaders or the Shaders library for each direction; icon and illustration comps through the image route; real controls via `appkit-offscreen`.
5. **Variants in the `prototype` picker.** Motion from `apple-design` and `emil-design-eng`.
6. **Run `sloplint`, the taste lint and full `break-ui`.**
7. **Critique** each render against his approved work and the reference app screens. Block on any no.
