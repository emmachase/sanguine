"""A desktop without a screen: a D-Bus of its own with a portal, a notification server and a tray, all fake, which check
what bus/sample asks of them. Nothing touches the user's session. Run in Linux, which needs dbus-daemon and PyGObject:
    python3 tools/linux/fake_desktop.py out/bus"""
import os, pathlib, queue, subprocess, sys, tempfile, threading, time
from gi.repository import Gio, GLib

CONFIG = """<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>session</type><listen>unix:path={0}/bus</listen><auth>EXTERNAL</auth>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy>
</busconfig>"""

PORTAL = """<node>
<interface name="org.freedesktop.portal.Settings">
  <method name="Read"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
  <signal name="SettingChanged"><arg type="s"/><arg type="s"/><arg type="v"/></signal>
</interface>
<interface name="org.freedesktop.portal.FileChooser">
  <method name="OpenFile"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
  <method name="SaveFile"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
</interface>
<interface name="org.freedesktop.portal.Notification">
  <method name="AddNotification"><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/></method>
</interface></node>"""

NOTES = """<node><interface name="org.freedesktop.Notifications">
  <method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/>
    <arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/>
    <arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
</interface></node>"""

WATCHER = """<node><interface name="org.kde.StatusNotifierWatcher">
  <method name="RegisterStatusNotifierItem"><arg type="s" direction="in"/></method>
</interface></node>"""

FILES = """<node><interface name="org.freedesktop.FileManager1">
  <method name="ShowItems"><arg type="as" direction="in"/><arg type="s" direction="in"/></method>
</interface></node>"""


class Desktop:
    """Everything the fake programs do, on a thread of its own. `calls` has what they were asked."""

    def __init__(self, folder):
        self.folder = folder
        config = pathlib.Path(folder, "bus.conf")
        config.write_text(CONFIG.format(folder))
        self.daemon = subprocess.Popen(["dbus-daemon", f"--config-file={config}", "--nofork", "--nopidfile"])
        while not os.path.exists(folder + "/bus"):
            time.sleep(0.01)
        self.address = f"unix:path={folder}/bus"
        self.calls, self.links = queue.Queue(), {}
        self.settings = {"org.freedesktop.appearance": {"color-scheme": GLib.Variant("u", 1)},
                         "org.gnome.desktop.interface": {"enable-animations": GLib.Variant("b", True)}}
        self.loop = GLib.MainLoop()
        threading.Thread(target=self.loop.run, daemon=True).start()

    def link(self, name, path="", xml=""):
        """A program on the bus with this name and an object."""
        link = Gio.DBusConnection.new_for_address_sync(self.address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
                                                       | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
        self.links[name] = link
        for interface in Gio.DBusNodeInfo.new_for_xml(xml).interfaces if xml else []:
            link.register_object(path, interface, self.call, None, None)
        link.call_sync("org.freedesktop.DBus", "/", "org.freedesktop.DBus", "RequestName", GLib.Variant("(su)", (name, 0)),
                       None, 0, 2000, None)
        return link

    def unlink(self, name):
        self.links.pop(name).close_sync()

    def portal(self):
        self.link("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", PORTAL)

    def call(self, link, sender, path, interface, member, args, invocation):
        values = args.unpack()
        reply = None
        if member == "Read":
            found = self.settings[values[0]].get(values[1])
            if not found:
                invocation.return_dbus_error("org.freedesktop.portal.Error.NotFound", "Requested setting not found")
                return
            # In one more than needed, like the real one
            invocation.return_value(GLib.Variant("(v)", (GLib.Variant("v", found),)))
            return
        elif member in ("OpenFile", "SaveFile"):
            token = values[2]["handle_token"]
            handle = f"/org/freedesktop/portal/desktop/request/{sender[1:].replace('.', '_')}/{token}"
            reply = GLib.Variant("(o)", (handle,))
            values = (*values, handle, sender)
        elif member == "Notify":
            reply = GLib.Variant("(u)", (41 + self.calls.qsize(),))
        # First the answer, because whoever waits for the call may end this program
        invocation.return_value(reply)
        self.calls.put((member, *values))

    def signal(self, name, path, interface, member, signature, *values, to=None):
        self.links[name].emit_signal(to, path, interface, member, GLib.Variant(signature, values))
        self.links[name].flush_sync()

    def setting(self, space, key, value):
        self.signal("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings",
                    "SettingChanged", "(ssv)", space, key, value)

    def respond(self, call, code, **results):
        """Ends the dialog that `call` opened."""
        self.signal("org.freedesktop.portal.Desktop", call[4], "org.freedesktop.portal.Request", "Response", "(ua{sv})",
                    code, results, to=call[5])

    def next(self, secs=2):
        """What the app asked for next."""
        try:
            return self.calls.get(timeout=secs)
        except queue.Empty:
            return ("nothing",)


class App:
    def __init__(self, program, desktop, *words, **env):
        env = dict(os.environ, DBUS_SESSION_BUS_ADDRESS=desktop.address if desktop else "unix:path=/nowhere", **env)
        self.process = subprocess.Popen([program, *words], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT, text=True)
        self.lines = queue.Queue()
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        for line in self.process.stdout:
            self.lines.put(line.rstrip("\n"))
        self.lines.put("the end")

    def do(self, line):
        self.process.stdin.write(line + "\n")
        self.process.stdin.flush()

    def says(self, secs=2):
        try:
            return self.lines.get(timeout=secs)
        except queue.Empty:
            return "nothing"

    def end(self):
        self.process.stdin.close()
        while (line := self.says()) not in ("the end", "nothing"):
            last = line
        return last == "closed" and self.process.wait(2) == 0


failed = []


def check(what, got, want=True):
    print(("ok    " if got == want else "WRONG ") + what)
    if got != want:
        print(f"      got  {got!r}\n      want {want!r}")
        failed.append(what)


def ticks(pid):
    return sum(map(int, pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[11:13]))


def try_settings(program, d):
    d.portal()
    app = App(program, d)
    check("connects", app.says(), "open True".replace("True", "true"))
    check("hears that it's dark", app.says(), "dark true")
    d.setting("org.freedesktop.appearance", "color-scheme", GLib.Variant("u", 0))
    check("and when that changes", app.says(), "dark false")
    d.setting("org.freedesktop.appearance", "contrast", GLib.Variant("u", 1))
    d.setting("org.gnome.desktop.interface", "font-name", GLib.Variant("s", "Sans"))
    d.setting("org.gnome.desktop.interface", "enable-animations", GLib.Variant("b", False))
    check("hears that less should move", app.says(), "reduced true")
    d.setting("org.freedesktop.appearance", "reduced-motion", GLib.Variant("u", 1))
    d.setting("org.gnome.desktop.interface", "enable-animations", GLib.Variant("b", True))
    d.setting("org.freedesktop.appearance", "reduced-motion", GLib.Variant("u", 0))
    check("until neither says so", app.says(), "reduced false")
    used = ticks(app.process.pid)
    time.sleep(2)
    check("rests", ticks(app.process.pid) - used, 0)
    check("ends", app.end())
    d.unlink("org.freedesktop.portal.Desktop")
    start = time.monotonic()
    app = App(program, d)
    check("does without a portal", app.says(), "open true")
    check("at once", time.monotonic() - start < 0.5)
    check("and ends", app.end())
    app = App(program, None)
    check("does without a bus", app.says(), "open false")
    check("and ends there too", app.end())


def start(program, d, *words, **env):
    """Starts the sample and passes over what it says first."""
    app = App(program, d, *words, **env)
    app.says()
    return app


def try_files(program, d):
    app = start(program, d)
    app.do("open none")
    check("without a portal it says so", "No dialog for \"none\": " in app.says())
    check("and that's cancelled", app.says(), "none cancelled")
    app.end()
    d.portal()
    app = App(program, d)
    app.says(), app.says()
    app.do("open a")
    call = d.next()
    options = {k: v for k, v in call[3].items() if k != "handle_token"}
    check("asks for files", call[:3] + (options,), ("OpenFile", "wayland:abc", "Open some", {
        "modal": True, "multiple": True, "current_folder": list(b"/tmp\0"),
        "filters": [("Pictures", [(0, "*.[pP][nN][gG]"), (0, "*.[jJ][pP][gG]")])]}))
    app.do("open b")
    check("one dialog at a time", app.says(), "b cancelled")
    d.respond(call, 0, uris=GLib.Variant("as", ["file:///tmp/a%20b.png", "file:///tmp/c.png"]))
    check("tells what was chosen", app.says(), "a paths /tmp/a b.png|/tmp/c.png")
    app.do("save c")
    call = d.next()
    check("asks where to save", (call[0], call[3]["current_name"], "multiple" in call[3]), ("SaveFile", "data.json", False))
    d.respond(call, 1)
    check("tells that it was cancelled", app.says(), "c cancelled")
    app.do("folder d")
    call = d.next()
    check("asks for a folder", (call[0], call[3]["directory"]), ("OpenFile", True))
    d.unlink("org.freedesktop.portal.Desktop")
    check("a portal that ends is told", "No dialog for \"d\": " in app.says())
    check("and cancels", app.says(), "d cancelled")
    d.portal()
    app.do("folder e")
    call = d.next()
    d.respond(call, 0, uris=GLib.Variant("as", ["file:///srv"]))
    check("the next one works again", app.says(), "e paths /srv")
    check("ends", app.end())
    d.unlink("org.freedesktop.portal.Desktop")


def try_notes(program, d):
    d.link("org.freedesktop.Notifications", "/org/freedesktop/Notifications", NOTES)
    app = start(program, d)
    app.do("notify n Undo Later")
    call = d.next()
    check("notifies", call, ("Notify", "bus", 0, "", "Done & dusted", "It took &lt;1 s",
                             ["default", "", "0", "Undo", "1", "Later"], {"desktop-entry": "bus"}, -1))
    app.do("notify m")
    d.next()
    where = ("org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications")
    d.signal(*where, "ActionInvoked", "(us)", 99, "0")
    d.signal(*where, "ActivationToken", "(us)", 41, "abc")
    d.signal(*where, "ActionInvoked", "(us)", 41, "1")
    check("a button comes with its token", app.says(), "token abc false")
    check("and says which it was", app.says(), "n item 1")
    d.signal(*where, "NotificationClosed", "(uu)", 41, 2)
    app.end()
    d.unlink("org.freedesktop.Notifications")
    d.portal()
    app = App(program, d)
    app.says(), app.says()
    app.do("notify n Undo")
    call = d.next()
    check("uses the portal when there's no service", (call[0], call[2]), ("AddNotification", {
        "title": "Done & dusted", "body": "It took <1 s", "default-action": "default",
        "buttons": [{"label": "Undo", "action": "0"}]}))
    d.signal("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Notification",
             "ActionInvoked", "(ssav)", call[1], "default", [GLib.Variant("a{sv}", {"activation-token": GLib.Variant("s", "xyz")})])
    check("a click wants the window", app.says(), "token xyz true")
    check("and is the first button", app.says(), "n item 0")
    app.end()
    d.unlink("org.freedesktop.portal.Desktop")


def try_tray(program, d):
    host = d.link("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher", WATCHER)
    app = start(program, d)
    app.do("tray Hello")
    call = d.next()
    check("registers an icon", call[0] == "RegisterStatusNotifierItem" and call[1].startswith("org.kde.StatusNotifierItem-"))
    item = call[1]

    def ask(path, interface, member, signature, *values):
        try:
            return host.call_sync(item, path, interface, member, GLib.Variant(signature, values), None, 0, 1000, None).unpack()
        except GLib.Error as e:
            return e.message
    icon, menu, props = "/StatusNotifierItem", "/MenuBar", "org.freedesktop.DBus.Properties"
    got, = ask(icon, props, "GetAll", "(s)", "org.kde.StatusNotifierItem")
    check("says what it is", got, {
        "Category": "ApplicationStatus", "Id": "bus", "Title": "Hello", "Status": "Active", "WindowId": 0, "IconName": "",
        "IconPixmap": [(1, 1, [128, 1, 2, 3])], "ToolTip": ("", [], "Hello", ""), "ItemIsMenu": False, "Menu": "/MenuBar"})
    check("and each by itself", ask(icon, props, "Get", "(ss)", "org.kde.StatusNotifierItem", "Title"), ("Hello",))
    got, = ask(menu, props, "GetAll", "(s)", "com.canonical.dbusmenu")
    check("so does its menu", got, {"Version": 3, "TextDirection": "ltr", "Status": "normal", "IconThemePath": []})
    m = "com.canonical.dbusmenu"
    root = (0, {"children-display": "submenu"}, [(1, {"label": "_Show"}, []), (2, {"type": "separator"}, []), (3, {"label": "Quit"}, [])])
    check("tells its layout", ask(menu, m, "GetLayout", "(iias)", 0, -1, []), (1, root))
    check("or a part of it", ask(menu, m, "GetLayout", "(iias)", 3, 0, []), (1, (3, {"label": "Quit"}, [])))
    check("tells about items", ask(menu, m, "GetGroupProperties", "(aias)", [1, 3], []), ([(1, {"label": "_Show"}), (3, {"label": "Quit"})],))
    check("has nothing to prepare", (ask(menu, m, "AboutToShow", "(i)", 0), ask(menu, m, "AboutToShowGroup", "(ai)", [0])), ((False,), ([], [])))
    check("refuses what it doesn't know", "There's no Dance here" in ask(menu, m, "Dance", "()"))
    check("on any path", "There's no Introspect here" in ask("/", "org.freedesktop.DBus.Introspectable", "Introspect", "()"))
    ask(menu, m, "Event", "(isvu)", 3, "hovered", GLib.Variant("i", 0), 0)
    # Not one of ours, and the smallest there is
    ask(menu, m, "Event", "(isvu)", -2147483648, "clicked", GLib.Variant("i", 0), 0)
    ask(menu, m, "Event", "(isvu)", 3, "clicked", GLib.Variant("i", 0), 0)
    check("an item was pressed", app.says(), "tray item 2")
    ask(menu, m, "EventGroup", "(a(isvu))", [(1, "opened", GLib.Variant("s", "x"), 5), (1, "clicked", GLib.Variant("i", 0), 6)])
    check("or one of several events", app.says(), "tray item 0")
    ask(icon, "org.kde.StatusNotifierItem", "ProvideXdgActivationToken", "(s)", "tok")
    ask(icon, "org.kde.StatusNotifierItem", "Activate", "(ii)", 5, 5)
    check("a click brings its token", app.says(), "token tok false")
    check("and is the first item", app.says(), "tray item 0")

    changes = queue.Queue()
    host.signal_subscribe(item, None, None, None, None, 0, lambda c, s, p, i, name, v: changes.put((name, *v.unpack())))
    app.do("tray Bye")
    check("says that it changed", sorted(changes.get(timeout=2) for _ in range(4)),
          [("LayoutUpdated", 2, 0), ("NewIcon",), ("NewTitle",), ("NewToolTip",)])
    check("to this", ask(icon, props, "Get", "(ss)", "org.kde.StatusNotifierItem", "Title"), ("Bye",))
    d.unlink("org.kde.StatusNotifierWatcher")
    host = d.link("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher", WATCHER)
    check("registers again with a new list", d.next(), ("RegisterStatusNotifierItem", item))
    app.do("no-tray")
    time.sleep(0.2)
    check("goes away", "no-tray" if isinstance(ask(icon, props, "Get", "(ss)", "", "Title"), str) else "is there", "no-tray")
    used = ticks(app.process.pid)
    time.sleep(1)
    check("rests", ticks(app.process.pid) - used, 0)
    check("ends", app.end())
    d.unlink("org.kde.StatusNotifierWatcher")


def try_single(program, d):
    first = start(program, d)
    first.do("single my-app")
    check("the first is alone", first.says(), "single true")
    second = start(program, d, "a file.txt", "--now", XDG_ACTIVATION_TOKEN="tok")
    began = time.monotonic()
    second.do("single my-app")
    check("the second isn't", second.says(), "single false")
    check("and knows it soon", time.monotonic() - began < 0.5)
    check("the first gets the token", first.says(), "token tok false")
    check("and what the second was started with", first.says(), f"my-app paths {os.getcwd()}|a file.txt|--now")
    second.do("single other")
    check("another name is another program", second.says(), "single true")
    check("both end", (first.end(), second.end()), (True, True))
    # One that hangs
    link = d.link("spectrin.Single._stuck")
    link.add_filter(lambda c, m, incoming: None if incoming and m.get_member() == "Open" else m)
    third = start(program, d)
    third.do("single stuck")
    check("two are better than none", third.says(5), "single true")
    third.end()
    d.unlink("spectrin.Single._stuck")
    alone = App(program, None)
    alone.says()
    alone.do("single my-app")
    check("without a bus everyone is the first", alone.says(), "single true")
    alone.end()


def try_rest(program, d):
    """Showing files, and starting at login."""
    d.link("org.freedesktop.FileManager1", "/org/freedesktop/FileManager1", FILES)
    bin_, log = pathlib.Path(d.folder, "bin"), pathlib.Path(d.folder, "opened")
    bin_.mkdir()
    (bin_ / "xdg-open").write_text(f"#!/bin/sh\necho \"$1\" >> {log}\n")
    (bin_ / "xdg-open").chmod(0o755)
    app = start(program, d, PATH=f"{bin_}:{os.environ['PATH']}", XDG_CONFIG_HOME=d.folder + "/config")
    app.do("reveal /tmp/a%b.txt")
    check("has the file manager show a file", d.next(), ("ShowItems", ["file:///tmp/a%25b.txt"], ""))
    d.unlink("org.freedesktop.FileManager1")
    app.do("reveal /tmp/x/a.txt")
    for _ in range(100):
        time.sleep(0.02)
        if log.exists():
            break
    check("or opens its folder", log.exists() and log.read_text(), "/tmp/x\n")
    entry = pathlib.Path(d.folder, "config/autostart/my-app.desktop")
    app.do("login my-app on")
    check("starts at login", app.says(), "login true true")
    check("by this", entry.read_text(), f'[Desktop Entry]\nType=Application\nName=my-app\nExec="{program}" --hidden\n')
    app.do("login my-app off")
    check("and no longer", (app.says(), entry.exists()), ("login true false", False))
    app.do("login my-app off")
    check("which is fine twice", app.says(), "login true false")
    app.end()


def try_loss(program, d):
    """The bus goes away. The last one, since nothing works after it."""
    d.portal()
    app = App(program, d)
    app.says(), app.says()
    app.do("open a")
    d.next()
    d.daemon.kill()
    check("a bus that ends is told", "No dialog for \"a\": " in app.says())
    check("and cancels", app.says(), "a cancelled")
    app.do("open b")
    check("then there's nobody", app.says(), "b: nobody to ask")
    used = ticks(app.process.pid)
    time.sleep(1)
    check("rests without it", ticks(app.process.pid) - used, 0)
    check("ends", app.end())


def main():
    program = os.path.abspath(sys.argv[1])
    with tempfile.TemporaryDirectory() as folder:
        d = Desktop(folder)
        try:
            for one in [try_settings, try_files, try_notes, try_tray, try_single, try_rest, try_loss]:
                one(program, d)
        finally:
            d.daemon.kill()
    print("all ok" if not failed else f"{len(failed)} wrong")
    sys.exit(bool(failed))


if __name__ == "__main__":
    main()
