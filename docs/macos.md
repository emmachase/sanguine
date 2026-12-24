# macOS

Three packages: `metal/` draws a `Scene`, `coretext/` is the `Fonts` service, `cocoa/` has the windows. They were written
without a Mac. **Nothing here has run on macOS yet**, and nothing was linked for it.

## What is known

- All three are type-checked and compile to objects for arm64 (`blood build sg.cocoa.sample.main --target
  aarch64-apple-darwin --emit ir -o folder`, then `clang -c --target=arm64-apple-macos13` for each piece). In the result,
  structs and flags are passed and returned as Apple's rules for arm64 say, in calls and in callbacks.
- For x86-64 Blood writes the code too, but 49 of 71 pieces don't assemble one by one with clang ("unsupported relocation
  with subtraction expression"). Whether they do when Blood builds on a Mac is open.
- The renderer and its shaders run on Windows in tests, on a pretend Metal in C++ (`metal/pretend`): it compiles the `.metal`
  files as C++, draws with them, counts references and refuses what Metal's documentation forbids. 10 scenes compared with
  Direct3D (WARP) differ by at most 3 of 255. This shows that the shaders calculate the same and that the calls fit
  *my reading* of Metal, not that Apple's compiler and driver agree.
- Tested by themselves: everything in coretext between Core Text's answers and `Shaped`, choice of styles, boxes and pixels
  of glyphs; in cocoa the keys, scroll phases, pulled edges, records and answers.
- Not tested at all: every call to Core Text, Core Graphics and AppKit.

## First steps on a Mac

In this order, as each needs the ones before. macOS 13 or later, arm64 if there's a choice.

1. `blood check` and `blood build metal/pictures`. Linking shows misspelled functions. The renderer looks its functions up
   while running (`dlsym`), so there a wrong name shows as `Failed`.
2. `blood test coretext`. The tests in `mac_fonts_tests.blood` only run there.
3. `METAL_DEVICE_WRAPPER_TYPE=1 pictures some/folder` (Metal's API validation, also with `MTL_SHADER_VALIDATION=1`). It draws
   the scenes of `d3d12/pictures` into PNG files and prints messages. Compare them with those from Windows. All but the text
   should look the same.
4. `blood test cocoa`, which opens two small windows without focus. If tests run on another thread than the first, they do
   nothing.
5. `blood build cocoa/sample`, then `sample` and `sample own`. The window lists every event it gets. Try: typing, a held key,
   `Option E` then `e` (é), Japanese or Chinese input and where its list opens, Command C and V, Command Q, scrolling with
   two fingers with and without a swing (`moving`, `coasting`, one `ended`), a wheel, pinching, pulling all edges and corners,
   full screen, a second monitor with another scale, dark mode while it runs, dropping files, all buttons.
6. Activity Monitor with the sample untouched: 0% CPU, also when it's covered.

## What `run` has to do

Another part of the work splits `run` by platform. For macOS:

- `Native` is `{ sg.cocoa.Native, sg.coretext.Native, sg.metal.Native, .. }`, `Waking` is `sg.cocoa.Waking`, and the layer
  `sg.Dialogs` needs `sg.cocoa.Dialogs`. `sg.coretext.CoreText` provides `Fonts`. All of it on the first thread.
- `cocoa/sample/src/main.blood` is the whole loop in short. The names are those of `win`: `open`, `events`, `wait`, `seconds`,
  `show`, `hide`, `placement`, `title`, `cursor`, `ime`, `to_clipboard`, `ask_clipboard`, `open_url`, `reveal`, `areas`,
  `waker`, `resize`, `minimize`, `maximize`, `look`, `refresh_rate`, `started_with`, `complain`, `give_reason`, `ask_file`,
  `ask_menu`. Different are:
  - `wait(windows, secs)` takes seconds and no handles. `sg.cocoa.sleep(secs)` sleeps.
  - The renderer gets `win.layer()`.
  - Before `render`: `gpu.hidden = win.is_hidden()` and `gpu.with_window = win.is_resizing()`. After it `win.presented(w, h)`,
    also when the scene was the same, because a pulled edge shows only then.
  - Between frames `win.wait_for_refresh(0.1)`, and if that's false `gpu.wait_for_frame(100)`.
  - `gpu.set_text(1.0, 0.0)`: macOS has no setting for contrast.
- `Placement` is in points and its y goes up. An app must not mix it with one from Windows.
- With an own title bar macOS keeps its three buttons at the left, about 78 points wide, unless an area is a `Close`. The kit's
  own buttons should be left out there.
- `CantOpen` for `.Thread`: the loop has to be on the first thread.
- Missing compared with Windows: tray icon, notifications, starting at login, a single instance (macOS does that for apps in
  a bundle), backdrops, accessibility.
- Shaders of apps: `gpu.add_shader` takes the *text* of the `.hlsl` file, puts it between `custom_head.metal` and
  `custom_tail.metal` and compiles it when it's first drawn. That works for `shade` functions that use what HLSL and MSL
  have in common, which the head completes (`lerp`, `frac`, `ddx`, `Color`). `shaders custom` has to hand over the text for
  macOS, as it does DXIL and SPIR-V for the others. What doesn't compile is a `Failed` with Metal's message.
- An app needs a bundle (`Contents/Info.plist`, `Contents/MacOS/name`) for its icon and name, and a signature on arm64.

## Doubts, the most likely first

1. **Shaders**: all functions are members of a `struct Shader` with pointers to buffers, so that the text stays that of the
   HLSL. MSL allows it on paper. Textures are read through a table of `MTLResourceID` in a buffer, which needs argument
   buffers tier 2 and macOS 13. Every texture is announced with `useResources`.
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
