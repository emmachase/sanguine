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
  <method name="ReadAll"><arg type="as" direction="in"/><arg type="a{sa{sv}}" direction="out"/></method>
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
        self.settings = {"org.freedesktop.appearance": {"color-scheme": GLib.Variant("u", 1), "contrast": GLib.Variant("u", 0),
                                                        "accent-color": GLib.Variant("(ddd)", (0.1, 0.2, 0.3))},
                         "org.gnome.desktop.interface": {"enable-animations": GLib.Variant("b", True),
                                                         "font-name": GLib.Variant("s", "Cantarell 11"),
                                                         "deep": GLib.Variant("a{s(uv)}", {"a": (1, GLib.Variant("as", ["x"]))})}}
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
        if member == "ReadAll":
            reply = GLib.Variant("(a{sa{sv}})", ({k: v for k, v in self.settings.items() if k in values[0]},))
        elif member in ("OpenFile", "SaveFile"):
            token = values[2]["handle_token"]
            handle = f"/org/freedesktop/portal/desktop/request/{sender[1:].replace('.', '_')}/{token}"
            reply = GLib.Variant("(o)", (handle,))
            values = (*values, handle, sender)
        elif member == "Notify":
            reply = GLib.Variant("(u)", (41 + self.calls.qsize(),))
        self.calls.put((member, *values))
        invocation.return_value(reply)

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
    d.next()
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


def main():
    program = os.path.abspath(sys.argv[1])
    with tempfile.TemporaryDirectory() as folder:
        d = Desktop(folder)
        try:
            for one in [try_settings]:
                one(program, d)
        finally:
            d.daemon.kill()
    print("all ok" if not failed else f"{len(failed)} wrong")
    sys.exit(bool(failed))


main()
