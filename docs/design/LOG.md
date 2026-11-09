# Storage app design loop: learnings and blockers

Running log for the storage app identity and window work (branch `design/storage-identity`).
Newest entries at the bottom of each section. Times are 2026-11-09.

## Learnings

1. **I skipped the estate design path on the first pass.** I wrote one HTML proposal page straight from my own defaults. Andrew's `~/.claude/design/TASTE.md` and `START-HERE.md` outrank every design skill, and impeccable's local install says so on line 16. Read them before drawing anything.
2. **The first draft broke most of the hard bans:** cards for each name, swatch tiles, off-white "paper" ground (`#F5F2EA`), a tiny brass caps kicker, pill-shaped chips and a pill Basket button, plus a centred column with empty sides. These are TASTE "Cut" items 1, 2, 5 and 6. The draft is kept only as evidence (`storage-identity.html` r0), not as a direction.
3. **One proposal is not a round.** A round has three directions that differ in layout, navigation, main interaction, type and metaphor. Same layout in three colours counts as one.
4. **HTML mockups typed by a model are rejected as output for a native app** ("use real tools and the real tech stack"). This app is SwiftUI, so its directions should render from SwiftUI offscreen (`ImageRenderer`) with fixture data. They should not be HTML pictures of a Mac window.
5. **Icons typed as SVG from memory read as stock art,** unless they grow out of the app's own world and are checked at 60 px on light and dark. The plumb-bob SVG in r0 is a sketch, not a mark.
6. **No flat solid grounds.** Each direction needs its own texture or shader, sourced from a real library, and it can't reuse another product's technique.
7. **Process order:** concept → three directions → design → render at real size → critique for template tells → refine → Andrew picks. Agents do their own references and critique before he sees anything.

8. **`nameLint` passes everything I fed it,** including "Storage Review", "Tally" and "Attic". It only catches category words, so on-the-nose names still need judgement. Its GENERIC list includes "finder", so the FinderSearch name itself would be flagged by the identity guide's intent, if not by the lint.
9. **The headless renderer works for a Mac app.** `bin/swiftui-shot` with `SHOT_W=1440 SHOT_H=900` renders full Mac windows at 2x from plain SwiftUI. Custom fonts load by PostScript name (Big Caslon, Iowan Old Style, DIN Condensed, Rockwell, Avenir Next are all on the system). `.ultraThinMaterial` renders flat, so glass has to be judged in a real build.
10. **Procedural textures in `Canvas` are a real technique, not wallpaper, when they come from the subject.** Each direction got a different one: contour lines from marching squares over fBm noise (sounding chart), bedding laminations plus grain (rock core), and an ordered Bayer dither (manifest halftone). None is reused across directions.
11. **Looking at the first renders caught bugs that a description never would:** the chart centred on a different folder than the breadcrumb, a duplicated row, a manifest highlighting the wrong item, a treemap whose two levels hid every removable folder inside Keep and Hold boxes, and dead floor under the content. Render first, then critique.
12. **Copy fixes are small fixes inside the existing design,** so they shipped on their own commit (`0dc3b51`) without waiting for a direction pick. The build check caught a `UInt32` count that string interpolation had hidden.

13. **Calibration found the biggest gap, and it wasn't craft.** Rebuilding DaisyDisk's window in our stack matched its type, colour and layout. Its map looked rich and ours looked like a toy because real disks nest 6–9 levels deep with long tails, and the fixture had 3–4 levels. Deepening the fixtures (deterministic power-law subtrees) changed every direction more than any styling did. Next time: calibrate before drawing any direction, and use data shaped like the real thing.
14. **An independent reviewer caught a number bug I couldn't see.** The basket total was typed as "4.2 GB" on every screen while its rows add up to 15.8 GB, which is fatal in an app whose promise is accurate numbers. Totals in mockups are now computed from their rows (`Fixture.basketGB`).
15. **Texture has to encode something or it's wallpaper.** The noise contours were "lava-lamp blobs that encode nothing". Isobaths traced outward from the chart's own outline say "this is the shape of your disk" and fill the dead canvas with meaning.
16. **The worst-case render is worth its own screen.** A 140-character folder name printed straight across the map, and "1948 GB" lacked its thousands separator. A shared `fit()` and grouped `gb()` fixed both everywhere. Breakage only shows when you render it.
17. **Critique by direction, then fix the direction, not the pixels.** Ballast's one-at-a-time triage was the weakest screen ("childish", wrong for 40,000 items) and its treemap the strongest. So the treemap became the main screen and triage a secondary mode, rather than polishing the triage.
18. **Hue must mean one thing.** Strata used hue both for which top folder and for the verdict. Moving folders to stone lightness and keeping hue for the verdict made the core readable at a glance.
19. **Rounds live in Notion under each product,** but this product has no Projects-register row yet, and adding one is Andrew's call. The round page goes in as a private draft until he says where.

## Blockers

- **`direction-check` / `direction-gate` don't exist in web-foundry `scripts/design-loop.mjs`** (HEAD 92cafaa). That script only has compose / validate / gate / summary / render for design contracts, and `docs/DIRECTION-REVIEW.md` is missing. Working around it: I write `round.json` in the format barber-coach r1 uses, and I check the evidence (references, renders at both sizes, critique) by hand.
- **The design-and-ship skill isn't installed** at `~/.claude/skills/design-and-ship/`. It exists only as committed source in web-foundry (`git show 4770bf5:skill/design-and-ship/SKILL.md`), and the working tree folder is empty. Read from git.
- **App icon:** the identity guide wants an image-model comp drawn in a real medium, with no treg. This session has no image-generation route. Icons in this round are drawn in code from each direction's own world, which is the route that won praise for graftling, and are marked as concepts.
- **Never launch the live app** (design-and-ship §6). The before/after screenshots of the copy fixes in the real window have to come from a headless render or from the session that already has the dev app open.

## Where it stands (2026-11-09)

- Round r1 is published for review as a private Notion draft: https://app.notion.com/p/413dc1036763818a9573de14af07c05a. It has three directions (Fathom, Strata, Ballast) rendered from SwiftUI, a worst-case render, icon concepts and the DaisyDisk calibration.
- The reviewer's blocking defects are fixed. Minor ones are still open: Strata reads drab, narrow bands truncate names, and Fathom's map screen has some bare space bottom right. None of the directions has a dark mode drawn.
- Nothing is restyled in the app yet. Production UI waits for Andrew's pick (design-and-ship §1.4).
- `docs/design/storage-identity-r0-draft.html` is the first, rejected-by-our-own-rules draft. It's kept as evidence for learnings 1–2, not as a direction.
