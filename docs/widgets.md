# Widgets

Rules for everything in `core/src/kit_*.blood`, so that whoever knows one widget can guess the others.

## Names and arguments

1. What it is: a label or, when it has no visible label, a key. It's also the accessible name.
2. What it changes, as `mut`. The app owns the value, the widget keeps only what the app doesn't care about (caret, scroll,
   which part is hovered).
3. What it needs to work: a range, the items.
4. A `Style` at the end, so the usual labels work: `ui.button("Save", tone: .Accent, w: .Fill)`. A widget with options of
   its own ends with a struct of them instead, which has `style: Style`: `ui.text_field("Name", mut app.name, hint: "Ada")`.

```blood
if ui.button("Save", tone: .Accent) { .. }
if ui.checkbox("Remember me", mut app.remember) { .. }       // true when it changed
if ui.slider("Volume", mut app.volume, range(0.0, 100.0)) { .. }
if ui.combo("Language", mut app.language, ["Deutsch", "English"]) { .. }
if ui.text_field("Search", mut app.query, hint: "Search..") { .. }
if (ui.popover(app.open, place: .Below) { ui => .. }) is .Some(_) { app.open = false }   // Escape, a click outside, ui.close()
if (ui.pager("steps", app.page, 3) { ui, i => .. }) is .Some(to) { app.page = to }       // when the user turned it
ui.list("log", app.lines.len(), 20.0) { ui, i => .. }         // only declares rows that can be seen
```

- Returns `bool`: pressed, or changed by the user. Containers return nothing.
- With content of its own instead of a label it's `ui.button_with(style) { ui => .. }`. Blood wants parentheses around a
  call with a block in a condition: `if (ui.button_with() { ui => .. }) { app.save() }`.
- One of several, a switch or a checkbox with more than a text in it is a `ui.choice(style) { ui => .. }`. What's called
  first in it says what it is: `ui.choose(mut app.plan, p.id)`, `ui.flip(mut app.wifi)` or `ui.check(mut app.news)`.
  `ui.choice_mark()` draws the circle, switch or box where it's wanted. `ui.choices("Plan") { ui => .. }` around those with
  `choose` makes them a group with arrow keys, however they are laid out in it.
- Tabs with more than a text in them are `ui.tabs_of("rooms", app.room, count) { ui, i, on => .. }`, `.Some(i)` when the user
  chose another, with the style of each in `tab`. Keys, dragging, closing and the marker are those of `ui.tabs`.
- Tabs of both kinds are stacked by `style: .{ flow: .Column }`. `marker` is the style of what slides to the chosen one,
  `bare: true` leaves it out for tabs that show it themselves, and `names` says what tabs without a text are called.
- `ui.suggest(ui.field_id("City"), mut app.city, CITIES)` after a text field offers how its text could go on. That opens while
  typing, `opens: .Pressed` also shows all of them when the field is pressed. The text can still be anything, unlike in a
  combo box.
- `ui.pager("steps", app.page, count) { ui, i => .. }` are pages turned by the wheel or two fingers, one with each scroll,
  `.Some(to)` when they were, `across: true` beside each other. `ui.pages` only shows the one it's told.
  `ui.pager_at("steps")` is where it is, 0.5 halfway to the second page, for something behind it that moves along.
- What has a block with the app's own things in it can't take a value as `mut`, as the block may use and change all of the
  app. It takes the value as it is and returns `.Some` only when the user changed it, and what the block did to the app
  stays: `ui.pager`, `ui.tabs_of`, `ui.section` and `ui.branch` give the new value, what floats says how it was closed
  (`sp.Closed`). It never returns the value itself. `app.page = ui.pager(..)` would write the old page over the one a button
  in the block has just picked.
- Choices from a list of `str` are indices (`mut u64`). `ui.choose` takes any value, also an enum.
- Nothing is stored that the app has to clean up, and no closure is kept.

## Looks

- Colors, sizes and motion come from `ui.theme`, never from numbers in the widget. Read it once: `let t = ui.theme`.
- The style given by the app wins over the widget's defaults, field by field. `kit_base.blood` has the helpers.
- Everything that can have the focus shows `t.ring` when `ui.focus_shown`. Controls are `t.control` high.
- States move by themselves through `hover`, `press`, `focus`, `enter` and `exit`. A widget only animates by hand what
  those can't say.
- Text and background contrast at least 4.5 to 1, in both themes.
- Modal dialogs and sheets cover what's behind them with `ui.theme.shade`.
- `pad`, `gap`, `flow`, `align` and `fade_ends` in the style of `ui.scroll`, `ui.dialog` and `ui.sheet` are for what's inside, the rest is
  for the box. A dialog all of its own is `bare: true` with `pad_x: 0.0, pad_y: 0.0` and its own `bg`, `border_color` and `shadow`.
- With a see-through `panel` color in the theme, menus, popovers, dialogs and toasts blur what's behind them by `panel_blur`.
- `fade_ends: 18.0` lets the ends of anything that scrolls fade out, only where there's more to see: `ui.scroll(fade_ends: 18.0)`.
- In a row with `align: .Baseline` a field with a title stands on the line of what's typed, so a button is level with it.
  `baseline: true` says so of any other part of a column or grid.
- `blur_inside: true` blurs a canvas or anything else up to the edges of its box instead of past them. Pictures always do.
- What floats takes size and font from what it's declared in, but not weight, spacing, line height and slant. Spacing and
  line height of a whole app are `ui.theme.spacing` and `ui.theme.line_height`.
- `flow` puts what's in a widget in a column, row, stack or grid, also `flow: .Column` in one that's a row by itself.

## Behavior

- Mouse and keyboard can do the same. Arrow keys move within a group (`arrows`), Tab between groups, Escape closes the
  topmost thing. Like the system does it: a combo box opens with Alt+Down, a slider takes Home and End.
- Every widget has a `role`, a name and a state (`ui.describe`), so screen readers, agents and the lint can use it.
- Disabled things can't be pressed or focused and are drawn at 45% opacity.
- Reduced motion comes for free if nothing is animated by hand.
- A scroll with the wheel or a touchpad belongs to one node from its first turn to its end: the innermost that can scroll that
  way when it begins, or that reads `ui.wheel()`. At its end a list keeps the rest of the scroll to itself, the page around
  it only moves with the next one. A pager or carousel finds in `began` and `ended` of the wheel when to start and to settle,
  and `ui.wheel(.{ left: true, right: true })` leaves the other ways to what's around it.

## Room

What's in the block of a widget, its body, gets room in one of two ways:

- `ui.scroll`, `ui.dialog` and `ui.sheet` scroll. Their body is as high as it wants to be, so `h: .Fill` in it is only as
  high as its content. Put fields, text and buttons there.
- `ui.dialog(.., scroll: false)` and `ui.sheet(.., scroll: false)` give the body the room there is: the rest of the window
  for a sheet from the side, `h` from the style when it's set, otherwise as much as the content wants up to the height of the
  window. `h: .Fill` works in it, so a list or columns scroll by themselves and a toolbar over them stays. What doesn't
  fit and doesn't scroll is cut off.

```blood
if (ui.sheet("Log", app.log_open, scroll: false) { ui =>
    let _ = ui.text_field("Find", mut app.find)
    ui.list("log", app.lines.len(), 20.0, style: .{ h: .Fill }) { ui, i => ui.text(app.lines[i]) }
}) is .Some(_) { app.log_open = false }
```

A list, table or grid of tiles needs a height: `h: .Px(..)`, or `h: .Fill` in something that has one and doesn't scroll. Without, it's
as high as its rows but never higher than the window, and scrolls by itself inside of what scrolls around it. `sp lint`
finds that as `list-height`.

## Selecting text

- `selectable: true` on a text lets it be selected and copied by itself. On a container all text in it is one selection: a drag
  goes from one to the next and past the edge, where it scrolls on, two and three clicks take words and lines, Shift
  extends and Ctrl+A takes all. Buttons, fields and other things to press in it have no part in it.
- Copied texts have a line break between them, a space when they're beside each other and a tab between cells of a table.
- A list, table or grid of tiles is a selection of its own. Rows that aren't in view aren't declared, so the app gives their
  text when it's needed. The selection stays with its rows when they leave the view or others are added, and also when
  some are dropped from the start and `first` says how many.
- `ui.copy_selected()` does what Ctrl+C does, for a menu.

```blood
ui.list("log", app.lines.len(), 20.0, first: app.dropped, style: .{ h: .Fill, selectable: true }) { ui, i => ui.text(app.lines[i]) }
ui.copy_rows("log") { i => app.lines[i].clone() }
```

## Cost

- A widget is a function or a few. It doesn't register, and the core doesn't know it, so an app without it doesn't have it.
- Nothing allocated per frame that could be avoided, and lists only declare what can be seen.

## Tests

Each widget: its states by mouse and by keyboard, focus, what it returns and changes, its role and name, disabled, and
a very small and a very long label. They run without a window, with `Fonts.Mono`.
