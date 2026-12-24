# Working on Sanguine in parallel

Read `docs/DESIGN.md` and `docs/blood-notes.md` first, then the files your task names. `docs/research` has the reasons,
formulas and API details.

- Work in your own Git worktree and branch, and commit there in small steps with short plain messages, without
  attribution lines. Don't push, merge, rebase or touch another branch. Nothing here goes to GitHub yet.
- Change only the files your task gives you. The rest is the contract: struct fields, function names and signatures in
  `core/src/{geom,color,style,event,fonts,scene,tree,ui,frame,theme}.blood`. If the contract stands in your way, make the
  smallest addition that works (a field with a default, a new function), and name it in your report. Don't rename or remove.
- New files in your area are fine. Top-level names, also `priv` ones, have to be unique in all of `namespace sg`, so give
  helpers of your part a telling name.
- Test what you make. Pure code gets tests that would fail if it were wrong, with numbers worked out by hand. `blood test`
  has to pass before each commit. Finish with `blood check` and `blood lint` and fix what's yours.
- Keep commands short: run only the tests you need while working, and start slow ones side by side.
- The user is working on this PC. A window that isn't `SW_SHOWNOACTIVATE` takes their keystrokes, and every window under
  WSLg does. So never open one through WSLg (`tools/linux/fake_compositor.py` is for that), and on Windows only without
  focus, small, short, and as few as possible: `quiet: true` in `sg.open`, never the examples as they are.
- Stop only processes you started, by their id. Don't install anything. Don't move the user's mouse, type into their
  windows or bring windows to the front.
- Never open Blood's own `ui` package or anything built on it. The user wants none of it here.

Your report is read by the one who merges: at most 40 lines. The branch, what works and how you know, what doesn't or wasn't
tested, changes to the contract, and what others need to know to use it. No praise and no plans.
