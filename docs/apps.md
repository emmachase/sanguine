# Apps

What an app needs around its `view`. Widgets are in [widgets.md](widgets.md), driving an app from a shell in
[agents.md](agents.md). `sp new my-app` makes one to start from.

## A whole one

It works on another thread, asks for a file, stays in the tray when it's closed, runs once and opens where it was.

```blood
namespace notes

struct App { found: Vec<str> = [] }

pub fn main() {
    provide { std.Unsafe } { provide { sp.Native } { provide { sp.Dialogs } { provide { std.tasks.PoolTasks } { run() } } } }
}

pub fn run() needs { sp.Native, sp.Asking, std.Unsafe, std.tasks.Tasks } {
    let app = App {}
    let win = sp.open(title: "Notes", w: 700.0, h: 500.0, min_w: 400.0)
    if !win.single("notes") { return }
    win.tray("tray", "Notes", ["Open", "", "Quit"])

    let inbox: sp.Inbox<str> = sp.Inbox.new()
    let to = inbox.sink()
    let waker = win.waker()
    scope {
        let search = fork { waker.send(to, "from another thread") }
        while win.frame() {
            for found in move (inbox.take()) { app.found.push(move found) }
            if win.closing {
                win.keep_open()
                win.hide()
            }
            match win.ui.answer("tray") {
                .Some(.Item(0)) => win.show()
                .Some(.Item(2)) => win.close()
                _ => {}
            }
            if win.ui.answer("notes") is .Some(_) { win.show() }
            view(mut app, mut win.ui)
        }
        let _ = search.join_ok()
    }
    inbox.close()
    to.release()
}

fn view(mut app: App, mut ui: sp.Ui) {
    ui.col(w: .Fill, h: .Fill, pad: 20.0, gap: 10.0, bg: ui.theme.bg) { ui =>
        if ui.button("Open") { ui.ask("file", .OpenFile { kinds: [sp.FileKind { name: "Texts", endings: ["txt"] }] }) }
        if ui.answer("file") is .Some(.Paths(paths)) { for p in paths { app.found.push(p.clone()) } }
        for f in app.found { ui.text(f) }
    }
}
```

## What `main` provides

| | for |
|---|---|
| `std.Unsafe`, `sp.Native` | every app |
| `sp.Dev` instead of `sp.Native` | the build that `sp` can drive, in a package of its own next to the app |
| `sp.Dialogs`, inside of it | `ui.ask`: file dialogs and the system's menus. Without it every question is `.Cancelled`. |
| `std.tasks.PoolTasks` | `fork`. A function that uses it says `needs { std.tasks.Tasks }`. |

What isn't provided isn't in the program. The package of the program itself says `ffi: Ffi {}` and `allow_ffi: true` for
`spectrin.run`, see `examples/counter`.

## Other threads

`ui` and the app belong to the thread with the loop. A task gets a `waker` and a `sink`, and everything it sends comes
out of `inbox.take()` in the next frame, which it wakes. A task can't borrow the inbox itself, so it gets those two. When
the window goes before the task does, `waker.send` returns false.

The loop sleeps while nothing happens. `ui.wake_in(60.0)` asks for a frame in a minute, `ui.awake = true` for the next one.

## Questions to the system

`ui.ask(key, question)`, and later `ui.answer(key)` once with the same key: `.OpenFile`, `.SaveFile`, `.PickFolder` and
`.Menu`. Files dropped on a node are in `ui.dropped_files()`. `ui.open_url("https://..")` opens the browser.

## The window

- `win.placement()` is where it is. Keep it, and give it to `sp.open(placement: ..)` next time.
- `win.closing` is true in the frame after the user closed it. `win.keep_open()` says no.
- `win.single("name")` is false when the app already runs. That one then gets the folder and arguments of this one as
  `ui.answer("name")`.
- `win.tray(key, tip, items)` puts an icon next to the clock. Its items are answered like a menu's, a click is the first.
  GNOME shows such icons only with an extension, and the app isn't told: hide the window there only if the app can be
  opened again, with `win.single` for example.
- `win.notify(title, text)` shows a message of the system's, `ui.toast(text)` one inside of the window.
  `ui.toast_place = .Top` says where those are and `ui.toast_pad = sp.edges(24.0)` how far from the edges.
- `sp.start_at_login("Notes", true, "--hidden")`, and `sp.open(hidden: true)` for a window that waits in the tray.
- An own title bar: `sp.open(own_bar: true)`, and in the view a row with `key: sp.BAR` that has buttons with the keys
  `sp.BAR_MINIMIZE`, `sp.BAR_MAXIMIZE` and `sp.BAR_CLOSE`. They only need a look, the system does the rest.
  `ui.window_buttons()` at the end of the row are ready ones, `ui.maximized` says which picture an own one needs. On macOS
  it adds nothing, there the system's stay at the left: `if !sp.own_window_buttons()` leaves 78 points for them.
- `win.set_dark(.Some(true))` switches title bar and theme, `.None` follows the system.
- `sp pack app.exe --icon app.ico` makes the program to give away, with an icon and without a console.
- `sp.relaunch(["--updated"])` starts the program again, with `elevated: true` as an administrator on Windows. When it says
  `.Started`, close this one: with `win.single` the new one waits for that.
- `sp.frames(mut windows)` is `win.frame()` for several.

## Icons

An icon is the text of an SVG path in a view of 24 x 24: `ui.icon("M4 12h16")`, `ui.icon_button("Save", SAVE)`. With `|`
between them it has several parts, and what a part starts with says how it's drawn: `~2 ` for a line 2 wide, `! ` for holes
where it overlaps itself, `#d11f3a ` for a color of its own. `sp svg heart.svg` prints that text for a file from any icon
set, and `sp.svg(text)` makes it while the app runs.

## Texts

`sp.Fonts.add(bytes)` takes a font file and returns the names it can be used by, for `font:` on a text or `win.ui.font` for
everything. A family may come in one file for each weight.

`line_height` is a multiple of the size: 1.5. `ui.text_area` breaks a word that's longer than a line. For code turn that off
with `wrap: false`, and lines go on sideways.
