# spectrin's design

spectrin is a native GUI library written in Blood, with no C of its own. App code reads like immediate mode: a function
declares the whole window every frame. Behind it is a retained tree, so nodes keep state, move smoothly and can be
inspected. It draws with D3D12, Vulkan or Metal directly.

The research behind these decisions is in `docs/research`. Where it differs from this file, this file wins.

## What an app looks like

```blood
namespace counter

struct App { count: i64 = 0 }

fn view(mut app: App, mut ui: sp.Ui) {
    let t = ui.theme
    ui.col(w: .Fill, h: .Fill, align: .Center, justify: .Center, gap: 16.0) { ui =>
        ui.text("${app.count}", size: 48.0, weight: .Bold)
        ui.row(gap: 8.0) { ui =>
            if ui.button("Less") { app.count -= 1 }
            if ui.button("More") { app.count += 1 }
        }
    }
}

pub fn main() {
    provide { std.Unsafe } { provide { sp.Native } {
        let app = App {}
        let win = sp.open(title: "Counter", w: 420.0, h: 280.0)
        while win.frame() { view(mut app, mut win.ui) }
    } }
}
```

- Every element takes the same flat `Style` as labeled arguments. Labels are Blood's sugar for a last struct argument,
  so `ui.row(gap: 8.0)` is `ui.row(.{ gap: 8.0 })`, and shared styles are functions that return a `Style`.
- The app owns the loop. Files, network and anything else with effects go between frames, where every service is at
  hand. `Ui` itself has no effects, so views run in tests without a window.
- Containers return nothing. Inside one, `ui.clicked()`, `ui.hovered()`, `ui.drag()` and the like are about the open
  node. Widgets that are pressed or edited return `bool`.
- Sizes are known after layout: `ui.laid()` and `ui.rect_of(id)` give the last one, and when it changes the app declares
  again before anything is painted.
- `ui.wake_in(secs)` asks for a frame later. Without it, and with nothing moving, there are no frames.
- Closures can't be stored, so questions to the system have a key: `ui.ask("save", .SaveFile { .. })` now,
  `if ui.answer("save") is .Some(a)` some frames later. The headless driver sees and answers them too.
- `hover:`, `press:`, `focus:`, `enter:` and `exit:` each take a `Look`, and everything moves there by itself. What's new
  comes in as a whole: `enter` inside something that's new itself only plays with `enter_nested: true`. What leaves needs
  its parent to stay, and is painted above its siblings until it's gone.

## A frame

`Ui.begin(events, now)` → the app declares → `Ui.finish()`, see `core/src/frame.blood`:

1. `route`: every event goes to **one** node of the last tree and becomes its `Signals`. One press, release or key per
   pass, the rest waits for the next.
2. The app declares. Reading a signal that says something happened sets `ui.again`.
3. `retire`: nodes that weren't declared go, or play their `exit` as ghosts.
4. `layout`: the final rectangles, relative to the parent. It never sees animated values. `arrange` then sets the order
   for painting and the pointer: siblings by `z`, floating nodes last.
5. `move_on`: springs take what's shown toward the target.
6. `settle_input`: what's under the pointer now that things have moved.
7. `paint`: writes the `Scene`.

If input was used, the app declares again before anything is painted (3 passes at most), so nothing shown is a frame
old. When nothing moves and nothing arrives, the host sleeps in the system: 0% CPU and GPU.

## Threads

The window has a thread of its own that only pumps messages, so the app's loop keeps running while the user drags or
resizes. It puts `Event`s into a queue and wakes the app's thread, which owns everything else: tree, fonts, GPU.

Dragging a border on Windows goes to an overlay. A window's place and its pixels reach the screen on two ways that nothing
keeps in step, so when a border is pressed the app's window is cloaked, and a transparent window over the desktop shows it
instead, with the shadow, line, corners and title bar that Windows would draw. Each frame is one present that has both. When
the user lets go, the window gets the last frame and comes back. [drag.blood](../win/src/drag.blood) says when, and
[overlay.blood](../d3d12/src/overlay.blood) draws. What Windows draws is taken from a capture of the window.

The drag mustn't begin late, so a helper thread does what takes long before it: the shadow and the devices when the pointer
first comes into the window, the capture while it rests on a border. The first step waits 100 ms at most for the app to have
it all. Without it by then, which happens when the press also activates the window and the pointer moves at once, that drag
goes on without the overlay. So it does if the capture doesn't explain the picture, on Windows 10 and with Mica, and other
changes of the size never have one: there `WM_SIZE` waits a moment for the frame in the new size instead.

## Identity

`id = hash(parent, scope, key)`, or the label for things that are pressed, or how many unnamed siblings with the same
role came before in the same `ui.each`. Lists use `ui.each(item.id) { ui => .. }`, so an item keeps its state and glides to its new place. Widgets with state that matters (text fields, scroll areas,
popovers) have a required key. The same key twice gets a different id and is reported by the lint.

## Motion

- What's animated is relative to the parent, so nested moves don't add up. Springs in closed form keep their speed when
  the target changes and give the same result at any frame rate.
- Endless animations (`ui.cycle`, `ui.pulse`, `ui.elapsed`) get every frame the screen can show while the window is in
  use, 30 a second when it lost the keyboard or had no input for `ui.easy_after` seconds, and none while it's hidden.
- Snaps instead: the first frame of a node or window, resizing the window, scrolling by touch, dragging, typing, and
  position and size with reduced motion.
- Followed directly: a target that changes in two frames in a row, since something else is moving it already, and floating
  nodes with an `anchor` of their own.
- `ui.unsettled` says something is still on its way, without counting endless animations. Tools wait for that.
- Boxes are painted at their shown size with true corners and borders, never scaled. Text wraps once, at its final width.
- By hand: `motion: .None` or another motion on any node (and everything inside it), `ui.animate(key, to, motion)` for any
  number, and `ui.drive(..)` when a gesture owns the value.

## Painting

One instance type (`Quad`, 48 bytes, with rarer numbers in a side buffer), one buffer and one shader for boxes, shadows, gradients, images, glyphs, lines
and shapes in layers. Instances are drawn in declaration order, so there's nothing to sort and usually one draw call.
Opacity groups, blurs and custom shaders are separate steps between. Colors blend as sRGB, like in browsers and design
tools.

A node doesn't have to be a rounded box. `outline` gives it a shape from SDF operations that follow its size, and fill,
border, shadow, clip and pointer follow that. `fade` and `mask` let content run out softly. Cutting by any of them is a
factor in the shader (`Clip`), so it costs no layer.

Any shape can have any number of fills, gradients, borders and shadows, also shadows inside. A list of [[Paint]] says
which, the first at the bottom: `paints: ui.paints([..])` for a node, on what its style says and under its border, and
`p.paint([..]) { s => .. }` for shapes in a canvas.

```blood
let arc = ui.outline { s => s.from(.Center) { s => s.arc(.{}, 120.0, -0.25, part, 54.0) } }
let glow = ui.paints([
    .Gradient(sp.radial(sp.rgb(0xf91e50), sp.rgb(0xba0057))), .InnerShadow(.{ color: sp.WHITE.alpha(0.4), y: 5.0, blur: 25.0 }),
    .Shadow(.{ color: sp.rgb(0xea1c5a), blur: 90.0 }), .Shadow(.{ color: sp.BLACK.alpha(0.3), y: 3.0, blur: 10.0 }),
])
ui.block(w: .Px(300.0), h: .Px(300.0), outline: arc, paints: glow)
```

All of a shape's layers are one quad (`Shape.Layers`). The shader puts together what's inside as if the shape had no
edge, and what's around it, and then the edge divides each pixel between the two. So many layers have the same clean
edge as one, and a node that fades does so as one, without a layer for the GPU. Outlined boxes and SDF shapes are always painted this
way. Plain boxes without `paints` keep their own shorter path. The gallery's page Drawing has a slider made of this.

`blur` and `backdrop` are the same everywhere, or grow with the distance from a shape with `blur_by`: sharp up to its
edge, and at full strength `reach` points away. The shape follows its box, so it moves and grows along.

```blood
let near = ui.outline { s => s.beside("picture") { s => s.fill(16.0) } }
ui.block(image: photo, blur: 32.0, blur_by: .{ from: near, reach: 500.0 })
```

`s.beyond(.Bottom)` is everything below a box. With a negative reach the blur grows inside the shape, or inside the box
itself when there's no `from`.

An app's own shader fills a rectangle of a canvas: `p.shader(app.heat, area, map.numbers())`. It's an HLSL file with
`struct Params` and `float4 shade(Pixel p, Params u)`, and `shaders custom file.hlsl` makes the Blood file with its bytes
and a struct for the numbers, of which there can be any number. Besides those a shader can read

- a list of any length: `p.shader(id, area, numbers, app.values)`, then `value(i)` and `value_count()`, 0 past the end,
- pictures: `image(id, uv, lod)`, with the `n` of an [[ImageId]] as one of the numbers,
- what's painted under it: `p.shader(id, area, numbers, [], behind: true)`, then `behind(p, at)`, where `at` counts like
  `p.at`, also when the canvas is turned. It gets the color at the edge when it reads further out than the area plus `reach`.
  This part is copied first, so ask only where it's used. In a layer, as a blurred node has one, only the layer counts.

The gallery's page Shaders has a gauge, a foil, a print, a heat map from a list and a lens that bends what's under it.

Pictures: `ui.images.add(w, h, move rgba)` once, `image: id` with `fit` in a style. The core keeps the pixels in case the
graphics device is lost. The host calls `ui.sent()` after each render and `ui.resend()` after a loss.

Files are decoded by the app, so that nobody carries decoders they don't use. Blood's own `image` package has PNG, JPEG,
WebP, GIF and BMP (`blood pkg add image`) and gives the same straight RGBA:

```blood
let image.Image { w, h, pixels } = image.decode(bytes, image.Caps.default())?
app.picture = ui.images.add(w, h, move pixels)
```

## Text

The platform only shapes and rasterizes (`service Fonts`). Breaking lines, aligning, carets, selection and caching are
in the core, so text behaves the same everywhere. `ui.rich` makes one paragraph of parts with their own style.

Fonts of the app's own come from files, whose bytes the app reads. A family can be one file for each weight:

```blood
for file in ["Inter-Regular.ttf", "Inter-SemiBold.ttf"] { let names = sp.Fonts.add(std.sys.Fs.read(file)?) }
win.ui.font = "Inter"
```

`add` returns the names that work as `font:`, first the family (`Inter`), then the name old Windows programs use for it
(`Inter SemiBold`), and none when it can't read the file. `ui.font` counts for everything without a `font` of its own, also
toasts, menus and canvases. A name nobody has falls back to the system's font, and the lint reports it (`no-font`).

## Packages

| Package | Folder | What it has | FFI |
|---|---|---|---|
| `spectrin` | `core` | Tree, layout, motion, input, painting, widgets, semantics | no |
| `spectrin.com` | `com` | Calling COM objects | yes |
| `spectrin.win` | `win` | Win32 window, input, clipboard, IME | yes |
| `spectrin.d3d12` | `d3d12` | The renderer for Windows, also without a window | yes |
| `spectrin.dwrite` | `dwrite` | `Fonts` with DirectWrite | yes |
| `spectrin.wayland` | `wayland` | Wayland window, input, clipboard | yes |
| `spectrin.bus` | `bus` | What a Linux desktop offers: theme, dialogs, tray, notifications, one instance | yes |
| `spectrin.freetype` | `freetype` | `Fonts` with fontconfig, HarfBuzz and FreeType | yes |
| `spectrin.vulkan` | `vulkan` | The renderer for Linux, on Windows only without a window | yes |
| `spectrin.pictures` | `pictures` | Scenes that every renderer has to draw alike, compared by `vulkan/pictures` | no |
| `spectrin.mac` | `mac` | AppKit, Metal, Core Text | yes |
| `spectrin.drive` | `drive` | Agent protocol, snapshots, lint, record and replay | no |
| `spectrin.run` | `run` | `sp.open`, the loop, choosing the platform | no |
| `sp` | `tools/sp` | The command line tool | no |

All of them use `namespace sp` or one below it (`sp.win`, `sp.d3d12`, ..).

## Platforms

An app has the same source everywhere. `run/src/{host,host_app,wayland,mac,fonts,screen}.blood` know the systems, nothing else in `run`
does. Blood has no files or bundles for one system only, so `sp.Native` names the services of all of them, and a function
that calls one branches on `std.os.target()` directly. Blood cuts the other branches out of each function, but still
compiles every function that any system's code calls. So:

- What calls a foreign function that other systems lack (`@target` on it) asks `std.os.target()` in that same function,
  as in `wayland/src/sys.blood`. lld on Windows wants every name, even in code nobody reaches.
- The services of `win`, `dwrite` and `d3d12` have no `@target`, since linkers for ELF drop such code first. This saves a
  branch in a hundred functions. On macOS only release builds drop it, so `run/mac/absent.c` has stand-ins for all of
  them. `run/mac/absent.sh` writes it anew after those packages call something new.
- What C or C++ a package has is compiled into every app that uses it. What's for tests is a package of its own, like
  `metal/pretend`.

What a platform has to provide:

- A window for `Host`: open, close, events as `sp.Event`, sleeping on several windows until something happens or a time,
  a waker for other threads, and when the next frame may be painted (`host_ready`, `host_pace`), or a renderer that waits
  (`screen_wait`). It says when nobody sees the window (`host_covered` or `screen_covered`).
- `Fonts` for `SystemFonts`: opening, shaping, rasterizing and adding a font.
- A renderer for `Screen`: open for a window or in memory, `render(scene)` with lost and hidden, reading back, shaders.
- For `--drive`, without a window: arguments, standard input and output, sleeping, the time.
- Tray, notifications, dialogs, one instance and start at login may be missing. They return false or do nothing.

Linux needs Wayland and Vulkan 1.2 with descriptor indexing and timeline semaphores (Mesa's lavapipe will do). Where the
compositor draws no title bars (GNOME) a window has none unless the app has its own (`own_bar`).

The rest of the desktop is `bus`, which speaks D-Bus itself. A window has one connection, whose socket is in the same
`poll` as the compositor's. Only two things wait for an answer: the first frame for the theme, 0.1 seconds at most, and
`single`, 3 seconds at most. Each thing an app can use is a part whose function hears every message. Only the call that
starts it takes its address, so other apps don't have its code. What a window has to know anyway is the theme, which
costs every app 36 KB. An app without a session bus does without.

- Dialogs come from the desktop's portal (`xdg-desktop-portal`). Without one they are cancelled, and why is written to the
  standard error output.
- Wayland has no menus for apps to open. `sp.Dialogs` draws `Question.Menu` with the core's menu, inside of the window.
- Dark mode and less motion follow the desktop's settings while the app runs. Light is what no wish means there.
- The tray icon needs a desktop that shows them (KDE, or GNOME with an extension), and nobody tells whether there's one.
- A window comes to the front only with a token from what the user pressed. The tray, a notification and a second instance
  hand one over, and `Window.show` uses it.
- A path from a save dialog is as the user typed it. Windows adds the ending of the first kind when there's none.
- Not there: the accent color (the core has no place for it), and the buttons of notifications that `bus` can do
  (`Window.notify` has none).

`tools/linux/fake_compositor.py` tests windows, `tools/linux/fake_desktop.py` the bus, with a private `dbus-daemon`, and
`fake_compositor.py --desk` both together.

## An app and its system

What an app can ask for while it declares is in `ui`: `copy_text`, `paste`, `open_url`, `set_title`, and `ask` for dialogs
and menus, whose answer comes later. The rest belongs to the window or the program:

- `win.set_dark(.Some(true))` for a setting with "System", "Dark" and "Light": title bar and theme. `.None` is the system's.
- `win.set_icon([..])`, or the same icon for the program and all its windows with `sp pack app.exe --icon app.ico`.
- `win.tray`, `win.notify`, `win.reveal`, `win.single`, `win.placement`, `sp.start_at_login`: see `run/src/desktop.blood`.
- `sp.relaunch(["--updated"])` starts the program again, for example after it put a new version in its place, and
  `sp.relaunch(["--fix"], elevated: true)` with an administrator's rights, for which Windows asks. After `.Started` the app
  closes. With `win.single` the new one waits for that instead of handing over.

macOS needs version 15 on Apple silicon, as Blood does. There's no tray, notifications, single instance, start at login or
backdrops yet. Nothing has run on a Mac so far: [macos.md](macos.md).

## Small programs

The linker drops what isn't reached, so that's the feature system:

- No registry, no table of widgets, no `match` over kinds of widgets. The core knows boxes, text and marks.
- Widgets are functions that handle their own events. The core never calls the text editor or any widget.
- A shader's bytes are only named by the function that needs it.
- `docs/size.md` tracks how big a window is and what each widget adds.

## Using it from another project

Blood lets only packages on your own disk use raw memory (`ffi: Ffi {}` in their `package.blood`), never ones fetched by
URL, and COM needs raw memory. So spectrin is added as a Git submodule or a folder in the app's workspace.
