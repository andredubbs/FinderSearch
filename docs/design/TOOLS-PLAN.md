# Storage app round 2: every design tool and platform

One place, in the order they're used. **Status:** ✅ checked today and available · ⚠️ exists, but one part still needs confirming · ⛔ not used, with the reason.

## 0 · Context before drawing anything

| Tool / platform | Use | Status |
|---|---|---|
| `recall` | Everything you've said about Storage Review, DaisyDisk, Levo and FinderSearch design | ✅ `~/.local/bin/recall` |
| Notion: Fast frontend plan, Design pack, Research Library + latest design digest | The estate process, the research order, the critique gate | ✅ pages found in search |
| `~/.claude/design/` TASTE, START-HERE, REFERENCES, APP-STUDY, products.json | Rules, approved work, the app-study strips (actually looked at, not just read) | ✅ |
| Approved seeds: graftling engraved world and icons, Plant Journal Reel, portfolio Engraved/Harvest, greenhouse-atlas live site | The quality bar and the level of finish to match | ✅ on disk / live |
| re-lab REA of DaisyDisk and Levo (`targets/storage-suite`: Assets.car, nibs, feature ledger, callable flows) | UX and flows from the real teardown, not a model's idea of them | ✅ in evidence |
| app-factory `docs/IDENTITY.md` + `nameLint` | Name, icon and words rules | ✅ |

## 1 · References

| Tool / platform | Use | Status |
|---|---|---|
| Are.na `design-feed.py` | Your reference library; you pick before directions are set | ✅ |
| WebSearch / WebFetch | Mac App Store screens of DaisyDisk, CleanMyMac, GrandPerspective, plus Flighty, Things and CARROT on Mac | ✅ |
| Paper Shaders (shaders.paper.design), Shaders library, Textures (texturesdev), iconly.design, Mebius charts | Techniques and textures from real libraries, one per direction, never reused | ✅ sites; the Shaders library is through the `shaders` skill |
| Open-licence subject imagery (Wikimedia, Smithsonian, Rijksmuseum) | Subject world for each direction | ✅ (39 already gathered in r1) |

## 2 · Direction and system

| Tool / platform | Use | Status |
|---|---|---|
| `impeccable`: the `context` launcher, then `shape`, `new-work`, `craft-floor` and the native references | Direction method and quality floor before any UI | ✅ launcher at `skills/impeccable/scripts/impeccable` |
| `design-taste-frontend` (the app-screens run) | Researched directions and anti-slop rules for working screens | ✅ |
| Claude **Design** artifact (canvas) | Lay out direction boards and screen variants on live artboards | ✅ in the type list |
| Claude **Design System** artifact | Each direction's tokens: colour, type scale, spacing, radius, components | ✅ in the type list |
| web-foundry `packages/tokens`, `packages/ui` | Existing token directions to start from | ✅ |
| Open Design | Canvas route your protocol names | ⚠️ protocol doc exists (`web-foundry/docs/OPEN_DESIGN_PROTOCOL.md`); a live, callable route isn't confirmed yet |
| Figma | Canvas | ⛔ this session has no Figma canvas tools |

## 3 · Real techniques and assets

| Tool / platform | Use | Status |
|---|---|---|
| `shaders` skill → ported to Metal (`.colorEffect` / `.layerEffect` in SwiftUI) | Each direction's texture, from a real shader rather than hand-written noise | ⚠️ the skill exists; whether swiftui-shot renders compiled Metal still needs proving (step 4 calibration) |
| Image model for icon and illustration comps | One object in a real medium, cleaned up, checked at 60 px | ⚠️ `claude-push` to Codex is installed, but the Codex CLI only takes images as input. **I need you to confirm the image route you used for the Plant Journal icon.** |
| SF Symbols, plus open-licence fonts (Google Fonts, OFL) bundled with the app | Type pair per direction, not system defaults | ✅ |

## 4 · Build and render in the real stack

| Tool / platform | Use | Status |
|---|---|---|
| SwiftUI in the app's own source | Directions built in the product's stack | ✅ |
| web-foundry `swiftui-shot` with `SHOT_RENDERER=appkit-offscreen` | Headless renders with real macOS controls, toolbar and sidebar; no window on your screen | ✅ (r1 used the plain renderer only) |
| Calibration: rebuild a DaisyDisk screen and a Flighty-style hero first | Prove the stack can match the bar before inventing | ✅ (redone with the real techniques) |
| `prototype` skill | Variants of each key screen behind one picker | ✅ needs you to call it; I'll ask |

## 5 · Motion and feel

| Tool / platform | Use | Status |
|---|---|---|
| `apple-design` | Native sheets, springs, materials, depth | ✅ |
| `emil-design-eng` | Polish and component feel | ✅ |
| `animate`, `find-animation-opportunities`, `review-animations`, `animation-vocabulary` | Scan progress, drilling into the map, the basket dropping: motion only where something happens | ✅ |

## 6 · Critique and QA (blocks the round)

| Tool / platform | Use | Status |
|---|---|---|
| `impeccable` critique and audit (native), then polish / distill / quieter | Private critique on the renders | ✅ |
| Independent reviewer comparing each render with **your approved work** and the reference app screens | "Would this sit next to it?" Any no blocks the round. | ✅ (r1 compared with rules only) |
| `break-ui`, full catalogue | Long names, 2 TB, zero, 40,000 items, no Levo, non-Latin text, dark mode | ✅ |
| hallmark `sloplint.mjs`, design-taste `lint.mjs`, taste lint (`design-check`) | Lints on the review page and source | ✅ |
| `swift test` for the storage suite | Behaviour still correct after any UI change | ✅ |

## 7 · Review and record

| Tool / platform | Use | Status |
|---|---|---|
| Notion round page **with a marks database** (as in Atlas round 1) | You mark keep / cut / mix per screen | ✅ |
| `design-loop/rounds/r2/round.json`, `LOG.md` | Evidence and the learnings log | ✅ |
| `taste.py`, products.json | Your words recorded, and the name decision | ✅ |

## Not used, and why

| Tool | Why not |
|---|---|
| `hallmark` (direction) | Only for new web pages, or when you name it. Its sloplint is still used. |
| `live-look` | Web pages only. This is a native Mac window. |
| `apploop`, `stinkers` | New apps and web shipping. This is an existing Mac app. |
| `mobile-native` | Phone web views |
| DesignSync | Syncs component libraries; it doesn't make designs |
| computer-use or launching the app | Your rule: no taking over your screen, and no launching the live app for testing |
