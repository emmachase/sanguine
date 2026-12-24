# macOS

`metal/` draws a `Scene`, `coretext/` is the `Fonts` service, `cocoa/` has the windows, and `run/src/mac.blood` puts them
under the loop. All of it was written without a Mac. **Nothing here has run on macOS yet.**

## A quarter of an hour on a Mac

Apple silicon, macOS 15 or later, Xcode's command line tools 16.3 or later, Blood 0.0.19 for `macos-arm64`. Everything in
the main folder of this repository. Each step needs the ones before. Where one fails, its output is what's wanted, and the
right column says where to look.

**1. Building (3 minutes).** This finds misspelled functions and frameworks that aren't linked.

```
blood build counter.dev.main -o counter-dev
blood build counter.main -o counter
blood build gallery.dev.main -o gallery-dev
blood build gallery.main -o gallery
blood build sg.tool.main -o sg
```

**2. Without a window (3 minutes).** Text and drawing alone, into pictures.

```
printf 'snap\nclick More\nshot x\nquit\n' | ./counter-dev --drive | cut -c1-300
```

| What comes | It means |
|---|---|
| four lines with `"ok":true`, the second says `"1" (was "0")` | go on |
| `The graphics card can't be used: ..` or `the renderer doesn't work here` | Metal refused something, most likely a shader: doubt 1. `blood build sg.metal.pictures.main -o pictures`, then `METAL_DEVICE_WRAPPER_TYPE=1 ./pictures .` prints Metal's own message |
| buttons, but a crash or strange sizes | Core Text: `blood test coretext` |

```
./sg start ./counter-dev
./sg shot counter.png
./sg stop
./sg start ./gallery-dev
./sg shot 1.png
./sg click Drawing
./sg scroll 'group "Its own shader"'
./sg shot 2.png
./sg shot 3.png --of 'group "Its own shader"'
./sg stop
```

`3.png` is the app's own shader, compiled from HLSL text: slow warm currents in a box. An empty box is a shader that didn't
compile. The same commands on Windows give pictures to compare with, where only the letters differ. Letters should stand on their
lines and not be cut off. If `sg` itself fails, the line with `printf` is enough to go on.

**3. A window (3 minutes).** `./counter`. The window comes to the front, both buttons count, by mouse and with Tab and
Space. Pull all edges and corners: window and contents should stay together (doubt 4). Then leave it alone and look at Activity
Monitor: 0% CPU, also when it's covered. Close it with the red button, and once more with Command Q.

**4. The gallery (5 minutes).** `MTL_HUD_ENABLED=1 ./gallery` shows frames per second. Go through the pages and try:

- scrolling with two fingers, with and without a swing, and with a wheel
- typing, a held key, `Option E` then `e`, Command C and V, Japanese or Chinese input and where its list opens
- something that moves: as many frames as the display has, 120 on a MacBook Pro
- another display with another scale, full screen, dark mode in the system's settings while it runs, sleep and waking up

**5. What the gallery doesn't show (1 minute).** `blood build sg.cocoa.sample.main -o sample`, then `./sample` and
`./sample own` with its own title bar (doubt 3). It lists every event it gets and has buttons for dialogs and a menu.

With time left: `blood test`. Tests that need Windows or Linux are skipped or refused. `blood test cocoa` opens two small
windows without focus.

## What is known without a Mac

- `counter`, `gallery`, their `dev` programs and `sg` compile for arm64: Blood writes IR (`blood build counter.main --target
  aarch64-apple-darwin --emit ir -o folder`), and clang makes an object of every piece.
- LLVM's linker for macOS puts `counter`, `gallery` and `gallery.dev` together from them, against a list of the system's
  functions written by hand. So nothing is missing but what that list promises, and nothing of Windows is wanted. Apple's
  linker and the real frameworks weren't there.
- In the IR, structs and flags are passed and returned as Apple's rules for arm64 say, in calls and in callbacks.
- The renderer and its shaders run on Windows in tests, on a pretend Metal in C++ (`metal/pretend`): it compiles the `.metal`
  files as C++, draws with them, counts references and refuses what Metal's documentation forbids. The scenes of `pictures`
  differ from Direct3D (WARP) by at most 3 of 255. This shows that the shaders calculate the same and that the calls fit
  *my reading* of Metal, not that Apple's compiler and driver agree.
- Tested by themselves: everything in coretext between Core Text's answers and `Shaped`, choice of styles, boxes and pixels
  of glyphs; in cocoa the keys, scroll phases, pulled edges, records and answers.
- Not tested at all: every call to Core Text, Core Graphics and AppKit, and what `run/src/mac.blood` does with a window.

## What's different for an app

- The loop has to be on the program's first thread. `sg.open` says so otherwise.
- `Placement` is in points and its y goes up. An app must not mix it with one from Windows.
- With an own title bar macOS keeps its three buttons at the left, about 78 points wide, unless a node is a `BAR_CLOSE`.
- A shader is the text of the app's `.hlsl`. `shaders custom` puts it into `name_shader()` for macOS, and `sanguine.metal`
  compiles it between `custom_head.metal` and `custom_tail.metal` when it's first drawn. That works for `shade` functions
  that use what HLSL and MSL have in common, which the head completes (`lerp`, `frac`, `ddx`, `Color`). What doesn't compile
  is written to the standard error with Metal's message.
- Missing compared with Windows: tray icon, notifications, starting at login, a single instance (macOS does that for apps in
  a bundle), backdrops, accessibility. A menu stops the app's loop while it's open.
- An app needs a bundle (`Contents/Info.plist`, `Contents/MacOS/name`) for its icon and name.

## Doubts, the most likely first

1. **Shaders**: all functions are members of a `struct Shader` with pointers to buffers, so that the text stays that of the
   HLSL. MSL allows it on paper. Textures are read through a table of `MTLResourceID` in a buffer, which needs argument
   buffers tier 2. Every texture is announced with `useResources`.
2. **Fast math**: Metal's compiler assumes that there are no NaN. `curve_x` in `main.metal` has a guard for 0/0 that the HLSL
   hasn't: there `saturate(NaN)` is 0 by definition. SPIR-V doesn't promise that either.
3. **The title bar's height** with an own bar: whether the view gets clicks there, and `performWindowDragWithEvent:` on a
   window with `movable` off.
4. **Pulled edges**: AppKit's own resizing blocks the loop, so `pump.blood` takes presses up to 4 points from an edge and sets
   the frame itself, in a `CATransaction` that ends with the frame. Whether window and contents stay together, and whether
   AppKit's cursor and ours agree on where the edge is, has to be seen. A press AppKit gets still works, but the app draws
   only when it ends.
5. **Pens of right to left lines** (`give_runs`): it takes the pen at 0 at the left of a line and adds up advances. If Core
   Text puts a line with spaces at its end elsewhere, `dx` is off. The first test of coretext looks at that.
6. **Same font, same number**: `face_number` recognizes fonts with `CFEqual`. If copies aren't equal, the atlas fills with the
   same glyphs again. The test "other fonts help out and keep their numbers" looks at that.
7. **The system font's optical size** is chosen from its size. Glyphs are drawn from the font of the text's own size, enlarged,
   so they should fit the advances. For other weights a trait is asked for, as WebKit does, not the axis.
8. **Coverage** comes from a context with only alpha and smoothing off, so text is a little lighter than AppKit's with "font
   smoothing" on.
9. **The end of a scroll** is told 0.06 seconds after the fingers left, unless it coasts by then. Slow machines may need more.
10. `setAllowedFileTypes:` is marked as old since macOS 12. A menu stops the app's loop while it's open.
11. `read_back` of a window copies the drawable after it was presented. It's meant for tests, which draw into memory.
