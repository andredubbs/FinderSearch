# Critique 1: round r1 (private review)

All 12 renders viewed at full size against TASTE.md, APP-STUDY, Operate mode and DaisyDisk (c03).

**Shared bug:** the basket total is hardcoded "4.2 GB" (A_Fathom.swift:165/417/438, B_Strata.swift:150, C_Ballast.swift:66/277/299), but its rows add up to 15.8 GB. Ballast's "Dropped 12.4 GB" doesn't match its basket either. Fatal for an accuracy app.

## A · Fathom

**A1 map: fix-first.** Calmest, most product-like screen; half empty.
- Bans hit: dead space; a panel (the lighter detail band); four type families.
- 1. The sunburst floats small. The bottom-left and right column below y≈720 are bare contour. Fix: scale the chart to the pane's height and run Changed/Cautions to the bottom edge.
- 2. Segments carry only numbers, so you can't read the chart without the list. The outer green slivers at 7–8 o'clock look broken. Fix: name the big segments, add a hover label, draw children as continuous rings.
- 3. Fix the band by putting it on the canvas under a hairline. Cut "Your call" and the "Not shared…" sentence; show that sentence only for hard links.

**A2 removable: fix-first.**
- Bans hit: dead space (bottom 35%, and the left column under the button); over-explaining ("the reason says how", "Only folders a rule recognises…").
- 1. The header says 128 folders but only 9 rows show, with no "N more" and no scroll cue. Fix: the list runs to the bottom of the window.
- 2. The Levo column reads "agrees" on 7 of 9 rows. Fix: show Levo only when it disagrees.
- 3. "Add all to Basket" sends 61.4 GB in one click. That is CleanMyMac's Clean button. Fix: add by group, as a secondary action.

**A3 basket: cut as a page.** The bottom 60% is empty. "4.2 GB on disk" is oversized and wrong, under two paragraphs of reassurance. Fix: a sheet over the map (the Flighty pattern), with one line of copy.

**A1 at 1024:** Changed/Cautions vanish, leaving the list and a void.

**Direction:** The idea is clear ("a depth sounding of your disk"), with one hero, and colour carries meaning (navy keep, amber hold, green clear, magenta Levo). Risk: pale blue, serif and italic numerals add up to the tasteful-AI default, and Andrew may say "sterile AI" as he did of Atlas r2. The contour is wallpaper: blobby closed loops like lava-lamp noise that encode nothing. The metaphor is light, not a costume. The "Uncharted" label is the pun getting in the way of meaning.

## B · Strata

**B1 core: fix-first.** Most distinctive chart, loudest type.
- Bans hit: boxes (the icicle is hard rectangles); uppercase condensed display everywhere (the hydro-fert-calc and Study Arcade "giant condensed type" cuts); a stat row (8.6 / 9.1 / 214,330); colour bars on every list row; costume (wood grain).
- 1. The right 25% of the chart below depth 1 is empty, and so is the list column. Fix: rescale the depth to fill the pane and run the list to the bottom.
- 2. Caps labels truncate mid-word ("CONTAINER", "FINDERSEA", "MOBILESYN"). Fix: sentence-case labels, hidden below a minimum width.
- 3. Hue means both the top folder and the verdict. Hold (yellow dots on brown) is nearly invisible. Fix: hue for verdicts only, top folders neutral.

**B2 Levo: fix-first.**
- Bans hit: an oversized caps headline; the lower 40% is dead; the "WHERE THEY SIT" minimap has no labels.
- 1. There are no actions on the rows, so you can't act on a disagreement.
- 2. Rows are about 62 pt tall, against the 28–36 pt desktop rule.
- 3. The Downloads path shows as "~".

**B3 scanning: cut.** About 65% of the window is void, and "DRILLING ~/" is pure costume. At 62% scanned the tabs already show final counts (Can go 61.4 GB, Levo 4). Fix: grow the core across the full width with counts climbing, and cut the explainer.

**B1 at 1024:** "APPLICATION SUPP", "CORESIMUL", "LLAMA-3.3-/"; the selected block loses its label.

**Direction:** The idea is clear ("a drill core of your disk") and the hero is clear. Colour means things, but muddled. The hatching does work by marking verdicts, but the grain reads as wood planks, not rock. Andrew will say "loud" and "boxy". This is the closest of the three to a costume.

## C · Ballast

**C1 sort: cut as drawn.**
- Bans hit: oversized display on a working screen ("node_modules" and "8.6 GB" at 80–100 pt); chunky Duolingo-style Keep/Hold/Drop tiles (childish for a developer tool); an iOS floating pill tab bar; tiny grey "Up next" and "What's inside" headings; dead bands around the gauge.
- 1. One-at-a-time triage of 128 items (or 40,000) is a broken flow for a developer who filters and multi-selects. Fix: triage becomes a mode launched from a list, not the home screen.
- 2. The Bayer dither is busy behind grey text. Fix: halve its contrast.
- 3. "Open in FinderSearch" breaks "its own product". Fix: Reveal in Finder.

**C2 map: ship-to-Andrew after fixes.** The best screen in the round: full width, dense, and Drop/Hold/Keep read at a glance.
- Bans hit: rounded tiles (literally boxes, though a treemap gets licence).
- 1. Labels are duplicated ("Movies 28 GB" as a header and again on the tile; the same for Pictures, Downloads, Documents, Desktop).
- 2. "com.appl/e.Safari" breaks mid-word, and name and size collide. Fix: truncate in the middle and drop the size on short tiles.
- 3. Levo disagreements and changes don't show. Fix: add a corner mark.

**C3 basket: cut as a page.** It has the same 60% void and wrong total, a pun ("weighed again") and an outlined "Not yet" button. Make it a sheet.

**C1 at 1024: broken.** The title is clipped under the title bar, "dropp/ed" wraps, "dro…" truncates, and Skip collides with the tab bar.

**Direction:** The idea is clear ("throw weight overboard"). C1 and C2 have two heroes that fight each other. Colour carries meaning, best of the three. Andrew will say "childish" and "font way too big" (Study Arcade). The dither is wallpaper. The ship lives mostly in the words.

## Break-ui

| Case | A Fathom | B Strata | C Ballast |
|---|---|---|---|
| 140-char name | Truncates with no tooltip; the detail title pushes the GB | Caps labels overflow; the title wraps 3 lines | The 80 pt title wraps 3+ lines and pushes the buttons off-screen |
| 2 TB volume | "2,048 GB" overflows the centre hole | OK | Gauge needs log scale |
| 0 removable | "0 GB" with a dead button: no empty state | "Can go 0" tab leads to a void | Sort has nothing to show |
| 40,000 removable | No "N more"; "Add all" is dangerous | Sub-pixel slivers | A 40,000-step queue |
| No Levo | Empty Cautions, yet the status bar still claims "disagrees on 4"; dead column | Dead tab | Dead tab; "Levo agrees" copy |
| USB, one folder | A lone donut, 90% empty | One bar, empty pane | One giant tile |
| CJK / Arabic | Caslon fallback; RTL untested | Condensed caps don't apply; widths jump | Rockwell fallback |
| Dark mode | Hardcoded light; contour will glare | Dark only | Forced dark (`MacWindow(dark: true)`) |
| Hard link frees 0 | Copy only; no "frees nothing" state in chart or basket | Not shown | Gauge credits phantom space |

## Ranking

1. **A Fathom.** Put this in front of Andrew first. It is a real Mac window with rows on canvas and meaningful colour, and it is the closest to sitting beside DaisyDisk.
2. **C Ballast.** The map is the best screen in the round, but sort is childish and the 1024 render is broken.
3. **B Strata.** The strongest concept, but loud caps, boxes and a void scan screen.

**Before A ships:**
- (1) Fix the basket math.
- (2) Make the sunburst fill its pane, with named segments and no orphan slivers.
- (3) Remove the dead space: lists run full height, and the basket becomes a sheet.
- (4) Swap the blobs for real bathymetric linework from the 1857 Coast Survey reference (s-a04b), low contrast, denser where the disk is fuller.
- (5) Cut every explainer to one line or nothing.
- (6) Use two type families.
- (7) Design the empty and no-Levo states.

## Pass 2

All 14 re-renders viewed. The basket total (15.8 GB) is now right everywhere. The deeper fixtures were the biggest win: every map now reads as a real disk.

### A · Fathom
- **A1 map: ship-to-Andrew.** The chart fills its pane, the panel is gone, the column is full, and the isobaths come from the chart's outline, so the texture now carries meaning. Minor: the bottom-right 15% is bare, and only two segments are named.
- **A2 removable: fix-first.** Checkboxes, the "112 more" footer and "Add 3" are fixed. New bug: rows 10–16 are out of order (1.3, 1.5, 1.6, 1.4, 1.0) under a footer that says "sorted by size". Those rows have no path and no route back. "no view" should be "—". The left column is still empty.
- **A3 sheet: ship.**
- **A4 worst case: ship.** The 140-char name is cut in the middle, the Japanese renders, "1,948 GB" fits, and the no-Levo and empty states read well.
- **A1 at 1024: fix-first.** "Add to Basket" wraps inside its button, "model|s" is clipped, and Changed/Cautions/Basket vanish.

### B · Strata
- **B1 core: fix-first.** Hue now means only the verdict, and the type is sentence case. Blocking: the yellow Hold dots run through the labels ("Developer 46.0 GB", "models 40.1 GB"). Truncation remains ("Conta…", "finde…"). Mostly grey stone reads drab.
- **B2 Levo: blocked, broken render.** The content is taller than the window (B_Strata.swift:282), so the title bar and tabs are clipped off the top and the last row is cut. Row actions are fixed. Downloads still shows "~".
- **B3 scanning: fix-first.** The costume is gone and the core grows with a live edge, with "–" in the tabs. New bug: "Largest so far" is unsorted (46, 31, 18, 40.1). The bottom 30% is empty.
- **B1 at 1024: fix-first.** Heavier truncation, and the selected block has no label.

### C · Ballast
- **C1 map: fix-first.** Now the best main screen in the round. Blocking label collisions:
  - "Projects 112 GB" sits on the Library tiles.
  - "Documents 6.0 GB — 4.0 GB" overlaps Downloads, and the Desktop name is lost.
  - Pictures overlaps Movies.
  - Sizes are cut off mid-number ("pip 2.…", "e… 3.…"); a disk tool must never cut off the number.

  The rail is empty below the basket.
- **C2 sort: fix-first.** Its numbers disagree with C1's rail: 5.6 vs 6.5 GB, 410 vs 412 MB (C_Ballast.swift:161 vs :281). A single plain coral block takes 60% of the hero area.
- **C3 sheet: ship.**
- **C1 at 1024: blocked.** Nearly every value is cut off ("Deri… 12.…", "whi… 9.2…"). Rule: below a minimum width a tile shows only its size.

### Convergence risk
A1 and C1 now share one skeleton: a chart on the left, and a rail with the reading, Keep/Hold/X keys and the basket. B is the same skeleton turned 90°. Andrew may see one app reskinned three times. One direction should lead differently: for example, B opens on Levo/Changed, or C opens on Sort.

### Ranking
1. **A Fathom.** The most finished, and honest in the worst case.
2. **C Ballast.** The best map, but its labels and numbers are broken.
3. **B Strata.** B2 doesn't render, and the Hold pattern hides labels.

### Fit to show?
Not yet. These are three real directions: each has its own chart, palette, type and world. But five defects would each read as carelessness:
1. the B2 clipped render;
2. C's numbers cut off at 1024;
3. C1/C2 numbers that disagree;
4. A2's unsorted list;
5. B3's unsorted list.

Fix them, re-render, and the round is fit to show. Lead with A, and name the shared skeleton as a deliberate constant.
