<p align="center"><img src="docs/logo.svg" width="112" alt=""></p>
<h1 align="center">spectrin</h1>

A native GUI library for [Blood](https://blood-lang.org): code that reads like immediate mode, a retained tree that
remembers and animates, and drawing straight on Direct3D 12, Vulkan and Metal.

*Spectrin* is the protein under the skin of every red blood cell: pairs of strands twisted together, knotted into a
six-sided mesh. It gives the cell its shape, and lets it bend and spring back.

![The gallery's page about drawing: gradients, shadows, a round slider made of layers, a shape made of distances, lines and a picture](docs/pictures/drawing.png)

```blood
struct App { count: i64 = 0 }

fn view(mut app: App, mut ui: sp.Ui) {
    ui.col(w: .Fill, h: .Fill, align: .Center, justify: .Center, gap: 16.0, bg: ui.theme.bg) { ui =>
        ui.text("${app.count}", size: 48.0, weight: .Bold)
        if ui.button("More", tone: .Accent) { app.count += 1 }
    }
}

pub fn main() { provide { std.Unsafe } { provide { sp.Native } { run() } } }

fn run() needs { sp.Native, std.Unsafe } {
    let app = App {}
    let win = sp.open(title: "Counter", w: 420.0, h: 280.0)
    while win.frame() { view(mut app, mut win.ui) }
}
```

- **Everything moves by itself.** Sizes, places and looks glide to their new values, what's removed fades out. Switch it
  off or steer it wherever you like.
- **Only what's used is in the app.** The counter is one file of about 1 MB, without a runtime to install.
- **Nothing to do, nothing used.** An app at rest takes no CPU time.
- **Made to be worked on by agents.** `sp` clicks, types, reads and photographs a running app without a window, and says
  what's wrong with it: [docs/agents.md](docs/agents.md).

| | |
|---|---|
| ![Buttons, switches, sliders and progress](docs/pictures/controls.png) | ![A dialog above the page, in the light theme](docs/pictures/overlays.png) |
| ![Text in many scripts, weights and sizes](docs/pictures/text.png) | ![A table with a hundred thousand rows, a tree and tabs, in the light theme](docs/pictures/collections.png) |

An app can bring its own shaders, which can read numbers, pictures and what's painted under them:

![A bag that fills, a card of foil, a picture in print, a heat map, and a lens that enlarges the text under it](docs/pictures/shaders.png)

A card is added in the middle, and the others make room. The app only says which cards there are:

![Five moments of the cards gliding aside while a new one grows between them](docs/pictures/motion.png)

`sp` took all of these from the gallery without opening a window, the last one with
`sp strip motion.png --every 60 --count 5 --of '#cards' click 'button "Add"'`.

## Try it

```
blood build gallery.main -o gallery.exe      # everything there is, to look at
blood build sp.tool.main -o sp.exe           # the tool, `sp new my-app` makes an app to start from
```

`sp pack app.exe --icon app.ico` makes a finished Windows program that opens no console and has an icon.

## Where things are

| | |
|---|---|
| [docs/DESIGN.md](docs/DESIGN.md) | how it works and why |
| [docs/apps.md](docs/apps.md) | the loop, threads, dialogs, tray and window: what an app needs around its view |
| [docs/widgets.md](docs/widgets.md) | the widgets and how to write your own |
| [docs/agents.md](docs/agents.md) | driving an app from a shell |
| [examples](examples) | a counter and the gallery, with shaders of its own |
| [docs/third-party.md](docs/third-party.md) | what comes from others |

Windows works from end to end. On Linux (Vulkan, Wayland) windows, drawing, text, input, file dialogs, notifications and the
tray work, so far only tested against stand-ins for a desktop. For macOS (Metal) everything is written and
compiles, but it has never run on a Mac: [docs/macos.md](docs/macos.md) says how to try it.

## License

[MIT](LICENSE). [docs/third-party.md](docs/third-party.md) has the notice for what comes from others.
