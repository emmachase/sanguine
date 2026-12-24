# Blood, for people working on Sanguine

Blood 0.0.19 isn't on `PATH`. In Git Bash, in every command that runs it: `. /c/tools/blood-0.0.19/env.sh`.
Blood is newer than any model's training data, so look things up instead of guessing.

| What | Where |
|---|---|
| Language, errors, traps | `~/.claude/skills/blood/upstream/references/{language,errors,traps}.md` |
| Guides | `blood guide packages`, `ffi`, `effects`, `bytes`, `concurrency`, `testing`, `perf` |
| Signatures in `std` | `blood map --sig 'std.text.*'` in this project, or grep `C:/tools/blood-0.0.19-src/std` |
| D3D12 COM calls, threads and callbacks without C | below |

**Never open or copy from Blood's own `ui` package** (`pkg/ui`, `pkg/gpu`, `blood guide ui`, `G:/code/rqa-blood/src/gui`),
and skip lines about it elsewhere. Sanguine is designed from scratch.

## Inner loop

`blood test` while editing. Once at the end: `blood check`, `blood lint`, `blood build -o app.exe`.
`blood build` optimizes by default; `blood test` and `blood run` don't (`--release`).

Fewer lines when there are many errors: `blood check --all-errors 2>&1 | grep -vE '^ +(-->|\|)|^ *$' | cut -c1-420`.
There's no `blood fmt` in 0.0.19.

## What isn't obvious (0.0.19, found porting rqa)

Packages and programs
- One of Blood's own packages needs its caps spelled out: `blood pkg add log --caps Clock,Env,Fs,Stdio`.
  `CapEscalation` from `blood pkg lock` means they're missing.
- Only the package's `entry` main gets its `needs { std.sys.Fs, .. }` wired by the compiler. Building
  another `main` fails with a bare `unsupported generics`: give a second program its own package.
  A path dependency also needs a `workspace.blood` at a common ancestor that lists both.
- "cannot be verified against repository ... run blood pkg fetch" on a project that just worked: the
  package cache is in AppData, and packaged apps (Claude's desktop app, Python from the Microsoft
  Store) each see their own copy. Run `blood pkg fetch` from the same program first. A clone needs it too.
- A layer whose `let` or `defer` needs a foreign service is accepted or refused ("this call needs ..") by its name's
  hash: `provide` doesn't sort it behind foreign services. Open such things with the first call, see `run/src/fonts.blood`.
- No embedding of files: generate source with raw strings `r#"..."#`. 320 KB of it compiles fine.
- Loading a DLL at run time: an `extern service` for `LoadLibraryExA`/`GetProcAddress`, another with
  `@indirect` functions that take the address first, `ffi: Ffi { symbols: [.., "@indirect"] }`, and
  `provide { std.Unsafe } { provide { TheService } { .. } }`, nested in that order, in `main`. See
  `src/npcap.blood` in rqa-blood.

Language
- `priv` is private to the file, no keyword is the package, `pub` everyone.
- `match try f(move x) { .. }` doesn't parse. `let r = try f(..)`, then `match move r { .Ok(v) => .., .Err(e) => .. }`.
- No `Type as e` in `catch` arms: use a bare `e =>`, or `std.sys.IoError { .. } =>`.
- No range patterns: `x if x >= 6 && x <= 8 =>`. Array lengths have to be literals.
- A trailing closure in a condition needs parentheses: `if xs.any({ x => .. }) {`.
- A nested pattern under `match move` borrows (`view_escapes`): match the outer variant, compare inside.
- A last expression with a value in a `()` function is an error: `let _ = m.remove(k)`.
- A literal in a branch that never returns needs its type: `{ assert false; 0u64 }`. There's no `panic`.
- `Map` can't be a field's default. No `@derive(Clone)`, it's automatic.

Library
- `Vec`: `append_copy(other)`, `push_bytes(bytes)` (takes a `str` too), `drop_front(n)`, `try_pop`,
  `try_remove(i)`; `insert` and `remove` fail with `std.NotFound`. No `extend`, `split_off` or `append`.
- `Option`: `if x is .Some(v) { .. }` borrows what's in it.
- `std.BTreeMap` keeps order: `for_each { k, v => .. }`, `get_view`, `insert`, `remove`.
- JSON numbers as serde_json writes them: `std.json.put_f32`. Strings: `std.json.push_str`.

More of the language
- Closures are second-class: pass the literal in the call, never store it (`let f = { .. }` is refused; write a
  `priv fn`). An inline one can change outer locals, but two in one call can't both touch the same local.
  Without arguments it's `|| { .. }`; a type that takes by move is `|move T|`.
- A closure passed where the type has no `needs` can't call anything effectful. Calling a function that
  `needs { std.sys.Clock }` means declaring it too.
- No array patterns, no `mut` in patterns (`std.mem.take(mut field)` instead).
  `match` guards with `is .Some(y)` don't bind `y`. `(a, b) = f()` onto existing locals doesn't work.
- Float literals in tuples, lists and generic arguments often need a suffix: `(0.0f32, a)`.
- `for x in move list` to push its items elsewhere; `for x in list` and comprehensions only borrow.
- `.None`/`.Some` in an `if`/`else` may need the type: `Option<T>.None`. An `if` condition with a struct
  variant literal needs parentheses. `catch` goes on the same line as the call's `)`.
- `try f()` with two kinds of failure: `let x: Option<T> = try f()` drops them.
- A failed check ends the program (exit 101) and nothing in Blood can catch it.
- Top-level names, `priv` ones too, have to be unique across a namespace's folder.
- `worker_violation` shows up only in `blood build`: a `fork` or `par_*` body reached `std.sys.Env`,
- `Vec` has no `get_mut` or `to_vec`. `str`: `std.text.*`, `s[a..b].clone()`. `.len` on slices, `.len()` on `Vec`/`str`.

Speed
- `@overflow(wrap)` and `@inline(always)` on inner loops, `std.simd.f32x8`, `std.tasks.par_map`,
  `par_map_dynamic(items, chunk) { .. }`, `par_for_chunks_mut(mut vec, chunk) { i, mut part => .. }`.
- Two builds of one package at once clash. `blood test` next to a `blood build` is fine.


## Learned here

- Labeled arguments are sugar for a last struct argument: `fn f(a: u64, s: Style = .{})` is called `f(1, gap: 8.0)` or
  `f(1)`. `..base` doesn't work among labels, write `f(1, .{ gap: 8.0, ..base })`.
- Give such a function no other parameter with a default before the last. A struct with one silently takes the labels
  meant for the last (`g(1, w: 2.0)` with `g(a, v: S = .{}, s: S = .{})` fills `v`), a scalar with one makes labels an error.
- Attributes: write `needs { .. }` after the return type. `self` is a keyword, name the first parameter something else.
- `for x in app.items { .. }` with a body that changes `app` is refused, loop over `0..app.items.len()`.
- A `const` can call plain functions: `const RED: Color = rgb(0xff0000)`.
- An enum doesn't convert to a number. Derive `Hash` for ids, or give it `@repr(u32)` inside a `@repr(C)` struct for the GPU.
- `x.pack(mut v.items)` for a `Vec<u8>` with `@derive(bind.Pack)`.
- Literals for `f32` need the point: `gap: 8.0`.
- Extern services with `@indirect` or `@c_symbol` need `std.Unsafe` around them: in `main` or a test
  `provide { std.Unsafe } { provide { K32, Com } { .. } }`. The package needs `ffi: Ffi { symbols: [..] }`, and `"@indirect"` in it.
- COM: `fn slot(obj, n)` reads the method's address with `std.ffi.Ptr.from_raw<u64>(..)`, then an `@indirect fn name(f: u64, this: u64, ..)`
  calls it. `T` by reference is `const T *`, `mut out: u64` is `void **`, `move x: S` passes a struct by value.
- A callback is `@c_fn("sym") pub fn sym(arg: u64) -> u32 { provide { std.Unsafe } { .. } }`. Its address comes from
  `@c_symbol("sym") fn sym_addr() -> std.ffi.CFn<fn(u64) -> u32>` in an extern service, then `.raw()`. `CreateThread` on one works.
  There are no globals: pass state as an address to memory from `VirtualAlloc`.
- `.view_of_mut()` on a `Vec` for a `mut [T]` parameter, which passes pointer and length (`@ptr` passes only the pointer).

## House style

- Say what isn't obvious, in short plain sentences. `///` on what others use. No comments that repeat the code.
- Small functions, plain data, no cleverness. Line width about 120.
- Tests in `*_tests.blood` next to the code, named after what should happen.

## Found while building Sanguine

- Passing `ui.nodes[n]` next to `mut ui.kept[k]` copies the whole node (1400 bytes). Take the `Vec` out with
  `std.mem.take` first and put it back after.
- `blood check` and `blood test` of the same checkout at the same time stop each other. Run them one after the other.
