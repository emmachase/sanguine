# Sanguine architecture research

Date: 2026-12-23. Each section gives one recommendation, then the reasons.
Linked pages were read for this document, except the Ply and scroll-constant links, which I saw only as search extracts. **[K]** marks background knowledge that was not checked against a source.
Code is a sketch: none of it has been compiled. Numbers marked *tune* are starting values.

## 0. The design in one page
1. `Ui` owns a retained tree in flat arrays, addressed by `u32` index and looked up by a 64-bit key. App code holds keys and never a reference to a node.
2. A frame function re-declares the tree. Widgets are free functions that return a small `Signal` value (`clicked`, `changed`, ...). No callback is ever stored, which is exactly what Blood's closures allow.
3. Input is resolved to **one recipient key** against the last laid-out tree *before* the build. If a build consumed an event, the build runs again before anything is presented, so the user never sees a stale frame.
4. Layout computes **model** rectangles only. A separate step springs **presented** rectangles toward them, parent-relative. Layout never sees animated values unless asked to.
5. The same tree feeds paint, accessibility, the agent driver and the layout lint.

Frame pipeline:
```
wait(input | timer | vsync if anything moves)
for each input batch:                    // one discrete event per batch; pointer moves coalesced
    route(event) -> recipient key        // last tree, presented rects
    pass = 0
    do { build(frame_fn); layout(); pass += 1 }
    while (event consumed | invalidate() | a size that was read changed) && pass < 3
reconcile: new nodes, ghosts, retarget springs
advance springs(dt) -> presented rects -> refresh hover -> paint -> publish semantics diff
sleep if no spring, timer or pending work
```

## 1. Hybrid model, identity and events
### What others do
| Library | Identity | Interaction data | Lesson |
|---|---|---|---|
| [Dear ImGui](https://raw.githubusercontent.com/ocornut/imgui/master/docs/FAQ.md) | Hash of label plus ID stack; `##` hides a suffix, `###` replaces the ID; `PushID` in loops | Label clashes trigger the first widget; its docs call this the most common user mistake | Detect clashes loudly |
| [egui](https://docs.rs/egui/latest/egui/) | [`Id`](https://docs.rs/egui/latest/egui/struct.Id.html) salted by parent; simple widgets may use location | Previous frame's rects; [`request_discard`](https://docs.rs/egui/latest/egui/struct.Context.html) reruns the pass, 2 passes by default | A second pass is the proven lag fix |
| [Clay](https://raw.githubusercontent.com/nicbarker/clay/main/README.md) | Global, indexed, parent-local or automatic (hierarchy position) | Last frame's box; running layout twice gives frame-accurate results | Auto IDs break transitions when siblings are inserted |
| [Fleury part 2](http://www.dgtlgrove.com/p/ui-part-2-build-it-every-frame-immediate), [part 3](http://www.dgtlgrove.com/p/ui-part-3-the-widget-building-language), [RAD Debugger](https://raw.githubusercontent.com/EpicGamesExt/raddebugger/master/src/ui/ui_core.c) | String hash seeded by nearest keyed ancestor; box cache pruned when untouched | One-frame-old rects, argued to be fine | Box plus feature flags, not widget classes |
| [GPUI](https://docs.rs/gpui/0.2.1/src/gpui/window.rs.html) | `(GlobalElementId, TypeId)`; state not accessed in a frame is dropped | Hitboxes collected in prepaint, hit test rerun during draw | Rerun the hit test after layout so hover is right |
| [Compose](https://developer.android.com/develop/ui/compose/lifecycle) | Call site plus execution order; `key()` for lists | Retained tree | Call site survives a conditional sibling, order alone does not |
| [SwiftUI](https://developer.apple.com/videos/play/wwdc2021/10022/) | Type and position, or explicit `id` | Retained graph | Never use indices as identity; prefer changing a value to changing a branch |
| [Flutter](https://docs.flutter.dev/resources/inside-flutter) | Type plus key, O(N) child matching | Retained | Position never affects a child's size, so moving is cheap |
| [Masonry](https://raw.githubusercontent.com/linebender/xilem/main/masonry_core/src/doc/pass_system.md) | Retained widgets | Ordered passes: focus, layout, scroll, compose, pointer | Copy the pass order; `compose` (transforms) is separate from layout |

[Ply](https://docs.rs/ply-engine) is a Clay-inspired Rust engine with optional AccessKit support. I found no primary Makepad document on identity, so nothing here rests on Makepad.

### Recommendation: identity
**Do not depend on call sites yet.** Blood 0.0.19's compiler implements `@caller site: std.Site` (`compiler/check/call/args.blood`: one word, forwarded through wrappers). But `std` does not declare `std.Site`: a search of `std/` found no such type, and `pkg/verify/*.blood` says "awaits `std.Site` / `@caller` in `std`". When it lands, mix it into rule 3 below; nothing else changes.

```
key(node) = hash64(parent_key, tag, discriminator, dup)
  1 explicit key    discriminator = hash(key)          text fields, scroll areas, popovers, tabs: REQUIRED argument
  2 interactive     discriminator = hash(label)        button, checkbox, link
  3 passive         discriminator = ordinal among same-tag auto siblings     text, row, column, image
dup = 0, or the running count for a repeat of the same (parent, tag, discriminator), plus a lint error for 1 and 2
```

- Why labels for buttons and not ordinals: if a conditional sibling appears, an ordinal-keyed button inherits its neighbour's press and focus, so **the wrong action can fire**. If a label changes, a label-keyed button merely re-enters. The second fault is cosmetic and detectable.
- Dynamic labels (`"Inbox (3)"`) take an explicit key. Lint `label-key-churn`: a node vanished and a same-tag node appeared at the same ordinal in one frame.
- Loops use `each(mut ui, item.id) { ui => .. }`, which pushes a key scope and creates no box. Lint `unkeyed-loop`: auto siblings whose content hash shifted by one.
- Do not adopt `##`/`###` string syntax. It leaks into labels and accessible names, and a separate key argument is clearer to agents.
- Moving a node to another parent changes its key. `shared(mut ui, "hero")` opts into a global key, like Motion's [`layoutId`](https://motion.dev/docs/react-layout-animations).

### Recommendation: data structures
```blood
pub struct Ui {
    // hot, one entry per node, reused through a free list
    key: Vec<u64>, gen: Vec<u32>, touched: Vec<u32>,           // touched = build number
    parent: Vec<u32>, first: Vec<u32>, next: Vec<u32>, last: Vec<u32>,
    spec: Vec<LayoutSpec>, model: Vec<Rect>, shown: Vec<Rect>, // parent-relative
    flags: Vec<u32>, style: Vec<u32>,                          // style = index into the frame's style arena
    // sparse, only for nodes that need them
    sem: Vec<Semantics>, springs: Vec<Spring4>, moving: Vec<u32>, ghosts: Vec<u32>,
    index: Map<u64, u32>,
    text: FrameText,    // two generations: this build, last build
}
```

- Links are rewritten on every build; `key`, `shown` and springs persist. Prune at the end of the *final* pass of a frame, never after a discarded pass.
- Single ownership is not a problem: `Ui` is the one owner and every handle is a value. GPUI reached [the same shape](https://zed.dev/blog/gpui-ownership) in Rust, with `App` owning everything and handles that give no access alone.
- Containers take the body last: `column(mut ui, style) { ui => .. }`. Each is a thin wrapper over non-generic `open`/`close`.

### Recommendation: events without lag
Every kind of input uses one pattern: **a declaration registers interest; a resolver picks one recipient from the last tree; delivery is by key.** Pointer, wheel, shortcuts, drop targets and access actions all go through it, so two widgets can never both consume an event.
- Pass 1 delivers the event. Reading `clicked == true` marks it consumed. Pass 2 runs with no events, so UI declared *before* the button also shows the new state.
- This is safe because event-driven side effects run only in pass 1. The rule for app authors: change state only in response to a signal. A debug mode builds twice with no input and reports any difference in the tree (lint `impure-frame`).
- Process one press, release or key per batch. Otherwise a click that focuses a field, followed by a keystroke in the same 16 ms, loses the keystroke.
- Hover is style data (`hover: StylePatch`) resolved at paint, after a post-layout hit test. No rebuild is needed unless the app read `.hovered`.
- **Consequence of second-class closures:** a `canvas` closure cannot be kept until layout has finished. It runs during the build with the last known size. The node records `size_read`; if layout produces a different size, one more pass runs. This also gives container queries (`ui.width()`) for free.

## 2. Layout
### Recommendation: one flex-like algorithm, five linear walks
[Clay's order](https://raw.githubusercontent.com/nicbarker/clay/main/clay.h) is right: width, wrap, height. Width never depends on height, so nothing needs a fixpoint.

```
A  bottom-up, in close():  min_w, fit_w            text: longest word / unwrapped width
B  top-down:               resolve widths          grow, shrink, percent, grid columns, wrap line breaks
C  leaves and wrap:        height for width        wrap text at final width; aspect: h = w / ratio
D  bottom-up:              min_h, fit_h
E  top-down:               resolve heights, then place; anchored layers last, against placed anchors
```

Space distribution on the main axis, for both directions:
```
free = inner - sum(basis) - gaps
free > 0: share among grow children by weight; clamp to max; freeze the clamped ones; repeat
free < 0: share among shrinkable children by (basis - min); clamp to min; freeze; repeat
          still < 0: overflow, reported by lint unless the parent clips or scrolls
```

Each round freezes at least one child, and in practice one or two rounds are enough. Clay instead grows the smallest and shrinks the largest first, and RAD Debugger uses a per-child strictness. Weights are more familiar to agents. Fixed sizes do not shrink. Fit text shrinks to its longest word.

### Vocabulary
| Need | Form | Notes |
|---|---|---|
| Size | `fit`, `grow(w)`, `px(n)`, `pct(f)`, each with min and max | Default `fit` |
| Row, column | gap, padding, main align (start, center, end, between), cross align (start, center, end, stretch, baseline) | No margins; gap and padding cover them |
| Stack | children overlap, 9-point align | Badges, overlays on images |
| Wrap | row that breaks lines, row gap | Break greedily in walk B using final width |
| Grid | columns: `px`, `fit`, `grow(w)`, or `auto_fill(min)`; column span | Row height is the tallest cell. No row span or dense packing in v1 |
| Anchored | out of flow, attached to parent, window or key | Section 4 |
| Scroll | unbounded on its axis; offset is a transform | Never causes layout |
| Aspect | ratio, width to height only | Height-to-width would need a second solve |
| Virtual list | item count, estimated height, `{ ui, i => .. }` | Builds visible rows only; measured heights cached by key |

- Leave out: margins, `flex-basis`, order, percentage heights inside `fit` parents (treated as `fit`, with a lint), floats, named grid areas.
- [Taffy](https://docs.rs/taffy/latest/taffy/) gives CSS fidelity and correspondingly more concepts. [Morphorm](https://raw.githubusercontent.com/vizia/morphorm/main/README.md) shows that one stretch unit for sizes and gaps goes a long way in a single recursion.
- Layout runs in logical units as `f32`. Snap **edges**, not sizes, to physical pixels at paint, so neighbours never gap or overlap. Do not snap while a node is moving.
- Cache text measurement on (text hash, font, size, width). Measurement is the hot path in Clay as well.
- No incremental layout in v1. Relayout everything on a build; do nothing when idle. Add [relayout boundaries](https://docs.flutter.dev/resources/inside-flutter) (fixed-size nodes with an unchanged content hash) only if a profile asks for it.

## 3. Animation by default
### Recommendation: springs, closed form
Springs take over mid-flight with velocity intact. Curves do not, so keep curves for opacity-only fades and explicit timelines. [SwiftUI](https://developer.apple.com/videos/play/wwdc2023/10158/) made springs the default for the same reason: a retarget uses the current velocity as the initial velocity.

Parameters are `duration` and `bounce`, with ω = 2π/duration, and ζ = 1 − bounce for bounce ≥ 0, or 1/(1 + bounce) below 0. (The damping formula as extracted from the talk's page is not usable: at bounce 0 it gives 1, not the critical value 4π/duration. The mapping above is the consistent one, and Blood's `pkg/motion` uses it too.)

```
y = x - target;  t = dt
ζ = 1:  c = v + ω·y ;  y' = (y + c·t)·e^(-ωt) ;  v' = (v - ω·c·t)·e^(-ωt)
ζ < 1:  d = ω·sqrt(1-ζ²) ;  E = e^(-ζωt)
        y' = E·( y·cos(d·t) + (v + ζω·y)/d · sin(d·t) )
        v' = E·( v·cos(d·t) - (ζω·v + ω²·y)/d · sin(d·t) )
ζ > 1:  the same with cosh and sinh, d = ω·sqrt(ζ²-1)
```

- Exact for any `dt`, so frame rate cannot change the result and the agent clock can jump. A critically damped spring is 99% done at about 1.06 × duration.
- State is `(x, v, target)`. To retarget, change only `target`.
- `pkg/motion` (no caps, no dependencies) already has this maths: `rest`, `retarget`, `advance`. Evaluate it before writing our own.

Defaults (*tune*): layout 0.35 s; hover 0.15 s; press 0.10 s; enter 0.25 s; exit 0.18 s; all with bounce 0.

### Layout animation
**Spring the parent-relative presented rectangle; never the absolute one.**

```
on reconcile, for node n with new model rect m (relative to its parent's content origin):
    n is new             -> shown = m, v = 0                     (enter effect handled separately)
    same parent          -> if m != old model: target = m        (shown and v untouched)
    parent changed       -> shown = abs_shown(n) - abs_shown(new parent); v likewise; target = m
paint: abs_shown(n) = abs_shown(parent) + shown(n) - parent.scroll
```

- **Nested motion does not compound.** If a parent moves and the child's relative rect is unchanged, the child has no spring at all. If both change, the springs are linear with the same ω and ζ, so their sum is exactly the spring of the summed displacement. This holds only for equal springs, so **a custom spring applies to a whole subtree by default.** Clay needs [an explicit test](https://raw.githubusercontent.com/nicbarker/clay/main/clay.h) that both absolute and parent-relative positions changed; relative storage gets this for free.
- **No scale distortion.** Web FLIP animates [`transform: scale`](https://motion.dev/docs/react-layout-animations) and must counter-scale children, radii and shadows. We own the renderer, so boxes are drawn at their presented size with true radii and borders.
- **Text** wraps once, at the model width, and never per animation frame. The block moves with its origin; content past a shrinking parent's presented edge is clipped. When text content changes, crossfade old and new runs over 0.12 s.
- **Children of a resizing box** sit at their final layout and are clipped to the presented box. `reflow: true` instead feeds the presented width into layout every frame, for sidebars and split panes. It is opt-in because it costs a layout per frame.
- Colors interpolate in OKLab with premultiplied alpha. Corner radius, border width, shadow, opacity and transform each have a channel. Strings, icons and fonts crossfade.

### Enter and exit
- Enter runs only if the parent already existed. Clay has [the same default](https://raw.githubusercontent.com/nicbarker/clay/main/README.md), so opening a page does not animate 200 rows. Default effect: fade plus 0.98 scale.
- **Exit: ghosts.** A node untouched in the final pass, whose parent survives, becomes a ghost root with its whole subtree:
  - out of layout, at its last relative rect, painted beneath its siblings;
  - no hit testing, no focus, absent from semantics;
  - its text and draw list are **moved** out of the frame arena, because the app data is already gone and the builder cannot run again;
  - if its key returns, it revives from the current `shown` and `v`.
- Descendants of a ghost do not run their own exits. Cap at 64 ghost roots and 0.5 s (*tune*); past the cap, drop the oldest.

### What must not animate by default
| Case | Mechanism |
|---|---|
| First appearance with its parent, first frame of a window | `shown = model` |
| Window resize, DPI change, theme switch | Frame-wide snap flag. Clay and Motion also block layout animation on resize |
| Direct scrolling | The offset is outside the relative rect, so no spring sees it. Compose [excludes scroll motion](https://developer.android.com/reference/kotlin/androidx/compose/animation/animateBounds.modifier) to avoid content chasing the scroll |
| Rows entering a virtual list by scrolling | New because of scroll: snap, no enter effect |
| Dragged node, slider thumb, splitter | Captured node snaps to the pointer; its siblings still animate |
| Typed text, caret, selection, field growth from typing | Snap |
| Nodes outside the clip | Snap and free the spring |
| Reduced motion | Position, size and scale snap; opacity fades stay at 0.12 s. On Windows read [`SPI_GETCLIENTAREAANIMATION`](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-systemparametersinfow) |

### Taking control
```blood
column(mut ui, Style { motion: .Snap, ..card() }) { ui => .. }         // one subtree
column(mut ui, Style { motion: spring(0.5, 0.2), ..card() }) { ui => .. }
let t = animate(mut ui, "open", if open { 1.0 } else { 0.0 }, spring(0.3, 0.0))   // any number, by key
drive(mut ui, "sheet", y, vy)      // gesture owns the value now; on release() the spring starts with vy
```

One property (`motion`) with three values (snap, spring, curve), one function for free values and one for gestures. There is no global animation transaction: it would be hidden state that agents would misuse.

### Hit testing and sleeping
- Hit test **presented** rects: users click what they see. Skip ghosts. A press captures the key, so a node moving away mid-press still receives its release. Clay disables input on moving elements by default, but with everything animated that would drop real clicks.
- Accessibility and lint use **model** rects, so they do not depend on timing.
- A channel sleeps when |y| < 0.25 physical px and |v| < 0.25·ω px/s; then set `x = target` exactly. `moving` lists only live nodes. When it is empty and no timer is due, block in the OS wait, giving zero idle CPU.
- After a sleep, the first `dt` is one refresh interval, not the time spent asleep. Clamp `dt` to 50 ms.

## 4. Input
### Pointer, keyboard and focus
- **Hit test:** walk layers from the top, then reverse paint order, intersecting clips. Per-node behaviour is one of GPUI's three: [normal, block, or block except scroll](https://docs.rs/gpui/0.2.1/src/gpui/window.rs.html).
- **Capture:** press sets `active = key`; all moves and the release go there. `clicked` means the release happened inside, within 4 px or on a non-draggable node. Lost capture or a pruned key sends `cancelled`.
- **Gestures:** a small per-pointer arena. Tap wins on release; drag wins past 4 px (touch 8 px, *tune*); the nearest scrollable wins on its axis for touch. Double-click uses OS time and distance.
- **Focus** is one key plus `focus_visible`, set by keyboard and cleared by pointer. Tab order is tree order; there are no numeric tab indices. Follow the [ARIA APG keyboard rules](https://www.w3.org/WAI/ARIA/apg/practices/keyboard-interface/): Tab moves *between* composites and arrows move *within* one; re-entry returns to the last focused item. A `focus_group(axis)` flag provides all of this for lists, tabs, menus and toolbars.
- If the focused node disappears, focus goes to the next focusable sibling, then the previous one, then the parent group. It never silently becomes "none". On closing a layer, restore the key that opened it.
- **Shortcuts:** `shortcut(mut ui, "Ctrl+S") -> bool` registers under its enclosing scope. The resolver goes from the focused node upward, deepest first, then window scope. Text editing keys win inside a field.

### Layers and popovers
Layers are a stack in `Ui`: `{ key, anchor_key, placement, modal, dismiss, opener_focus }`. Bodies are declared where they are used but laid out last, against the window.

```
place(anchor, size, side, align, gap):
    try side; if it overflows and the opposite side has more room: flip
    shift along the cross axis to stay 8 px inside the window
    height = min(height, room on that side)      // the content scrolls
    anchor scrolled out of its clip: hide
```

This is Floating UI's [offset, flip, shift, size, hide](https://floating-ui.com/docs/middleware), in a fixed order and without the middleware concept. Keep the chosen side until it stops fitting, or it will flicker. The anchor is the *presented* rect, so a popover follows a moving button. Escape or an outside press closes the top layer only, and the press that closes a menu is swallowed. `modal` traps Tab and marks everything behind it inert. In-window layers first; separate OS popup windows can come later behind the same call.

### Text editing
- The app owns the string: `text_field(mut ui, "email", mut form.email)`. `Ui` keeps one live `Editor` for the focused field and recent undo stacks by key.
- `Editor { anchor, caret, affinity, goal_x, composition: Option<Range>, undo, redo, seen_hash }`, using UTF-8 byte offsets that always sit on grapheme boundaries. Convert to UTF-16 only at the OS boundary.
- If the string's hash differs from `seen_hash`, the app changed it: clamp the selection and close the undo group.
- Undo entries are `{ at, removed, inserted, selection_before }`. Merge adjacent typing until a pause of 1 s, whitespace after a word, a caret move or a paste.
- Movement uses UAX #29 graphemes and words; vertical movement uses `goal_x`. Wrapped line ends need `affinity`.
- **IME:** keep the platform interface narrow: `text_in_range`, `selection`, `replace(range, text)`, `set_composition(range)`, `rect_of(range)`. That is what a [TSF text store](https://learn.microsoft.com/en-us/windows/win32/tsf/text-stores) needs (character positions, document locks, a sink told of changes the manager did not make), and `NSTextInputClient` has much the same shape **[K]**. Ship IMM32 (`WM_IME_*`) first with inline composition and a correctly placed candidate window, then TSF **[K: IMM32 is far less work]**. Composition must be in the editor model from day one: it cannot be retrofitted cleanly.

### Scrolling and drag and drop
- Precise touchpad deltas apply 1:1, with no spring. Wheel notches retarget a 0.15 s critically damped spring on the offset; repeated notches add to the *target*.
- Touch fling: `x(t) = x0 + (v0/k)·(1 − e^(−kt))`. iOS's normal [deceleration rate is 0.998 per ms](https://medium.com/@esskeetit/scrolling-mechanics-of-uiscrollview-142adee1142c), so k ≈ 2.0/s and the resting point is about `x0 + v0/2`, known at release and usable for snapping.
- Rubber band: `f(x) = x·d·c / (d + c·x)`, [c = 0.55](https://www.holko.pl/2014/07/06/inertia-bouncing-rubber-banding-uikit-dynamics/) (reverse-engineered, not published by Apple). Touch only, not wheel.
- The wheel goes to the nearest scrollable that can still move that way, and stays with it for 150 ms (*tune*) so nested areas do not steal it.
- Scroll anchoring: remember the first visible keyed child and its offset; if content above it changes size, adjust the offset in the same frame.
- `scroll_to(key)` is programmatic and does animate.
- Drag and drop: the payload is `{ kind: str, id: u64 }`, not a typed object, so nothing is type-erased. The source becomes a floating layer; targets call `drop_target(mut ui, "card") -> DropSignal`. The OS adapter (OLE) is a separate module.

## 5. Accessibility
### Recommendation: AccessKit's model, our own tree, native adapters
[AccessKit](https://raw.githubusercontent.com/AccessKit/accesskit/main/README.md) pushes a full tree and then incremental updates, which suits immediate-style toolkits *that have stable IDs*. Our keys are those IDs. Copy its [update rules](https://docs.rs/accesskit/latest/accesskit/struct.TreeUpdate.html): send only new or changed nodes; resend a parent when its children change; always send focus.
- Do not link AccessKit itself: it is Rust, so it adds a second toolchain and runtime. Keep the schema close to it so a C-binding adapter remains possible.
- Write a [UI Automation provider](https://learn.microsoft.com/en-us/windows/win32/winauto/uiauto-serversideprovider) first: answer `WM_GETOBJECT` with a fragment root; one fragment per node with parent, sibling and child navigation; runtime ID from the key; patterns Invoke, Toggle, Value, RangeValue, ExpandCollapse, SelectionItem, ScrollItem, then Text. Raise events only when `UiaClientsAreListening`.
- Later: NSAccessibility, and AT-SPI over D-Bus.
- Create adapters lazily on the first OS query. **The semantic tree itself always exists**, because the driver, tests and lint use it. That keeps it correct.

### What nodes must hold from day one
- **Stable 64-bit key**: UIA runtime ID, selectors and focus all use it.
- **Role**: a required argument for custom widgets, as in `clickable(mut ui, .Button, "Close") { .. }`.
- **Name and its source** (label, `labelled_by`, contents). Icon buttons take a mandatory name.
- **Value**, numeric range and step, placeholder. **States** as bit flags: disabled, checked (with mixed), expanded, selected, read-only, required, invalid, busy.
- **Supported actions**: assistive tools and agents enter through the same resolver as clicks.
- **Relations as keys**: `labelled_by`, `described_by`, `controls`, active descendant, popup owner.
- **Position in set and set size**, because virtual lists do not hold every row.
- **Geometry**: model rect, clip, scroll offset and extent. **Live region** priority for toasts and errors.
- **Text runs**: grapheme byte lengths, x positions, word starts, line links, selection. [AccessKit](https://docs.rs/accesskit/latest/accesskit/struct.Node.html) and [UIA TextRange](https://learn.microsoft.com/en-us/windows/win32/winauto/uiauto-implementingtextandtextrange) both need them, and only the editor knows them.

Names and values are copied into the retained node only when their hash changes.

## 6. Agent tooling
### What works elsewhere
- [Playwright MCP](https://raw.githubusercontent.com/microsoft/playwright-mcp/main/README.md) uses accessibility snapshots with element refs, not pixels. It says CLI use is more token-efficient than MCP because no large schemas or trees enter the context. Its [CLI](https://playwright.dev/docs/getting-started-cli) returns small diffs between snapshot revisions.
- Chrome DevTools MCP's [principles](https://raw.githubusercontent.com/ChromeDevTools/chrome-devtools-mcp/main/docs/design-principles.md): concise results, small deterministic tools, errors that suggest the fix, file paths instead of raw image data.
- Flutter's [`pumpAndSettle`](https://api.flutter.dev/flutter/flutter_test/WidgetTester/pumpAndSettle.html) steps until no frame is scheduled, but times out on any endless spinner.
- [egui_kittest](https://docs.rs/egui_kittest/latest/egui_kittest/) queries by accessible name, runs until settled, compares images, and fails if an input has no name.

### Recommendation: one protocol, three ways in
```
agent -> `sanguine` CLI --+-- stdio, JSON lines ---> app started with --drive   (headless, virtual clock)
                          +-- named pipe ----------> running app                (live, real clock)
MCP server (later) = a thin adapter over the same messages
```

**Build the CLI first.** Any agent with a shell can use it, output pipes and greps, and nothing sits in context until it is called. A background session keeps the app alive between calls. The live pipe exists only when the app links the `drive` package *and* `SANGUINE_DRIVE=1` is set, with access limited to the current user, because it can operate the app.

JSON lines: `{"id":7,"do":"click","at":"#save"}` gives `{"id":7,"ok":true,"rev":12,"diff":"..."}`. The CLI prints plain text by default and JSON with `--json`.

| Group | Commands |
|---|---|
| See | `snap [sel] [--depth n] [--rects] [--all]`, `find <text>`, `get <sel>` (style, layout inputs, model and shown rects, springs), `why <sel>` (how each size was reached) |
| Act | `click`, `hover`, `type`, `key`, `scroll`, `drag a b`, `focus`, `set <sel> <value>`, `resize w h`, `theme`, `scale` |
| Time | `step <ms>`, `idle [--max ms]`, `wait <sel> [gone]` |
| Pixels | `shot out.png [--of sel] [--pad n] [--zoom n]`, `diff a.png b.png [--out d.png]`, `strip out.png --every 50` (animation frames on one sheet) |
| Check | `lint [--rule r]`, `perf`, `record f`, `replay f` |

**Snapshot.** One line per meaningful node; unnamed layout boxes are folded away; about 10 tokens per line.

```
rev 12  window "Settings" 900x600  focus=e14  idle
e2  navigation #nav
  e3  tab "General" [selected]
  e4  tab "Sync"
e9  group "Account" #account
  e14 textbox "Email" #email = "a@b.c" [invalid]
      text "Enter a full address"
  e15 slider "Volume" #volume = 40 [0..100]
  e17 button "Save" #save [disabled]
e20 list "Devices" #devices [rows 1-12 of 340, scroll 0%]
```

- **Refs come from keys**, so `e17` stays the same node as long as its key lives, across snapshots. A dead ref fails with the reason and the nearest matches: `e17 gone since rev 14 (parent #account removed). Similar: button "Save" e31`.
- Selectors: `#key`, `role "name"`, `role /regex/`, `text "..."`, descendants by space (`#account button "Save"`), `nth=2`. More than one match is an error that lists the candidates. Saved tests should use `#key` or role plus name, never `e17`.
- After any action: run to idle, then return only the diff.
- Before acting, check what Playwright calls [actionability](https://playwright.dev/docs/actionability): visible, stable, enabled, and actually the hit target. `click` goes through the real resolver at the real point, so a covering overlay fails with its name. Off-screen targets are scrolled into view first.

**Clock and idle.** Headless time moves only on `step`, `idle` or an action. *Idle* means no live spring, no due timer, no consumed-but-unrendered event, and no app work inside a `busy(mut ui)` marker. Endless animations are declared `ambient` and ignored by idle, which avoids Flutter's spinner problem. `idle` failing at its limit names the node that is still moving.

**Headless layers.** Build, layout, snapshot, lint and replay need no GPU or window. Only `shot` creates a device, off-screen, falling back to the software adapter (WARP) in CI **[K]**. Bundle a test font so results match across machines.

**Lint.** Uses model rects, so it is independent of timing.

| Rule | Condition |
|---|---|
| `overflow` | Child outside its parent by more than 0.5 px, and the parent neither clips nor scrolls |
| `text-clipped` | Text needs more room than it has, with no ellipsis or full-text tooltip |
| `overlap` | In-flow siblings, or two interactive nodes, intersect outside a stack |
| `contrast` | Text under 4.5:1, or 3:1 when large **[K: WCAG AA]**. Computed from composited fills; sampled from pixels over images |
| `target-size` | Under [24×24, unless spacing passes](https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum.html) |
| `no-name`, `no-role` | Interactive node without one |
| `duplicate-key`, `label-key-churn`, `unkeyed-loop`, `impure-frame` | Section 1 |
| `unreachable` | Focusable but zero-sized, fully clipped or behind a modal |
| `squeezed` | A child was shrunk to its minimum and its parent still overflows |

Each finding prints the selector, the numbers, the call that made it if known, and one suggested fix. `lint --matrix` repeats at 3 widths × 2 scales × 2 themes and merges the results. This is likely the most valuable single command for agents.

**Performance counters:** microseconds for build, layout, paint and submit; nodes; passes per frame; text runs shaped; quads; draw calls; pipelines created; heap allocations; frames presented; wake-ups per second while idle (should be 0).

**Record and replay.** Store the window size, scale, font hash, and input events with virtual timestamps as JSON lines, plus a snapshot hash after each event. Replay stops at the first differing hash and prints that diff. App effects (clock, network, files) must come through Blood's `needs`/`provide`, so a test can supply fakes.

**In-process tests** use the same functions with no transport: `let t = drive.start(400, 300)`, `t.click("#save")`, `assert t.snap() == ..`. Match snapshots partially, as Playwright's [aria snapshots](https://playwright.dev/docs/aria-snapshots) do, so tests survive unrelated changes.

## 7. Code size
### Recommendation: reachability is the feature system
Release builds on Windows pass `/OPT:REF` and `/OPT:SAFEICF` (`compiler/drive_core/link_policy.blood`), so an uncalled function is dropped *unless something reachable mentions it*. The design rules follow from that:

1. **Widgets are free functions** over `Ui` primitives. No widget trait, registry, `dyn` table or by-name construction.
2. **No central `match widget_kind`.** Such a match in paint, input or semantics links every widget. The core knows only the box: fill, border, shadow, text, image, clip, draw list, plus layout, flags and semantics. `Role` is data for adapters.
3. **Widgets handle their own events.** `text_field` reads its routed key events and calls the editor. The core never calls the editor, so apps without a field do not link it.
4. **Containers are thin.** Closures may be spliced into the caller, so every `column` body could be duplicated per use. Keep each wrapper to `open(mut ui, spec)`, `body(mut ui)`, `close(mut ui)`, with `open` and `close` non-generic and never inlined.
5. **Styles are plain data**: a `Style` struct plus functions that return one (`card()`, `primary()`). A theme is a struct of tokens. No cascade and no runtime selectors.
6. **Pipelines belong to their users.** One pipeline draws rounded rects, borders, shadows, glyphs and images from instance flags. Blur, paths and custom shaders are created by the function that needs them: `backdrop_blur()` itself passes its shader to `gpu.ensure(..)`. If the *renderer* created them on demand, the shader bytes would always link.
7. **Optional packages** for things with weight or dependencies: `sanguine` (core, layout, motion, input, semantics, basic widgets, Windows backend), `sanguine.text_edit` (editor, IME), `sanguine.data` (table, tree), `sanguine.chart`, `sanguine.markdown`, `sanguine.code`, and `sanguine.drive` (driver, lint, recording; dev builds only). The accessibility adapter stays in the core: it should not be possible to ship without it by accident.
8. **Test it.** CI builds a hello-window app and one app per widget and records the size difference. A widget that adds much more than its own code has probably pulled in a table. Set budgets after the first measurements; I have none to offer.

## 8. Build order and open checks
1. Tree, keys, two-pass build, layout, snapshot, lint. All headless and testable before any renderer exists.
2. Renderer, springs, ghosts, `shot` and `strip`.
3. Pointer, focus, layers, scrolling, then text editing with composition.
4. UI Automation, then replay, then the live pipe.

Check in Blood before committing to the API:
- That nested `{ ui => .. }` bodies can each take `mut ui` while also changing captured app state, at 10 or more levels, with acceptable compile time. Everything depends on this.
- Whether closure bodies are spliced or called, and what that costs in binary size (rule 7.4).
- Whether COM vtables for UI Automation and TSF can be written with `std/ffi/cfn.blood`, which holds C function pointers as data.
- When `std.Site` is due, for call-site identity and for lint locations.
- Cost of a full second pass at 5,000 nodes. If build plus layout exceeds about 1 ms, skip pass 2 for hover-only changes and add subtree caching.

Main risks: discarded passes confuse authors who put side effects in the frame function (hence `impure-frame`); hit testing moving targets may feel slippery at long durations (hence the short defaults); and label keys will sometimes churn (hence the lint).
