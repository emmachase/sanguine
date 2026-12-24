"""A Wayland compositor without a screen that plays input to wayland/sample and checks what it answers. It has the newer
protocols that WSLg lacks, or with --old less than WSLg, and nothing shows up on the desktop. Run in Linux:
    python3 tools/linux/fake_compositor.py [--old] out/sample [picture.png]
With --counter it's examples/counter that has to draw with Vulkan, react, rest, resize and close:
    python3 tools/linux/fake_compositor.py --counter out/counter [picture.png]
and with --bar it's run/sample, for its own title bar, movement, a task and a menu. With --desk that has a fake desktop too,
see fake_desktop.py, for dialogs, the theme, the tray, notifications and a second instance."""
import ctypes, mmap, os, pathlib, select, socket, struct, subprocess, sys, tempfile, threading, time, zlib

# Requests of the core protocol: name signature [interface it makes]
CORE = {
    "wl_display": ["sync n wl_callback", "get_registry n wl_registry"],
    "wl_registry": ["bind usun ?"],
    "wl_compositor": ["create_surface n wl_surface", "create_region n wl_region"],
    "wl_region": ["destroy", "add iiii", "subtract iiii"],
    "wl_surface": ["destroy", "attach oii", "damage iiii", "frame n wl_callback", "set_opaque_region o",
                   "set_input_region o", "commit", "set_buffer_transform i", "set_buffer_scale i", "damage_buffer iiii"],
    "wl_shm": ["create_pool nhi wl_shm_pool"],
    "wl_shm_pool": ["create_buffer niiiiu wl_buffer", "destroy", "resize i"],
    "wl_buffer": ["destroy"],
    "wl_output": [],
    "wl_touch": [],
    "wl_seat": ["get_pointer n wl_pointer", "get_keyboard n wl_keyboard", "get_touch n wl_touch", "release"],
    "wl_pointer": ["set_cursor uoii", "release"],
    "wl_keyboard": ["release"],
    "wl_data_device_manager": ["create_data_source n wl_data_source", "get_data_device no wl_data_device"],
    "wl_data_device": ["start_drag ooou", "set_selection ou", "release"],
    "wl_data_source": ["offer s", "destroy", "set_actions u"],
    "wl_data_offer": ["accept us", "receive sh", "destroy", "finish", "set_actions uu"],
}
MAKES = {"get_xdg_surface": "xdg_surface", "get_toplevel": "xdg_toplevel", "get_viewport": "wp_viewport",
         "get_toplevel_decoration": "zxdg_toplevel_decoration_v1", "get_fractional_scale": "wp_fractional_scale_v1",
         "get_text_input": "zwp_text_input_v3", "get_pinch_gesture": "zwp_pointer_gesture_pinch_v1",
         "get_pointer": "wp_cursor_shape_device_v1", "export_toplevel": "zxdg_exported_v2"}
GLOBALS = [("wl_compositor", 6), ("wl_shm", 1), ("wl_output", 4), ("wl_seat", 9), ("wl_data_device_manager", 3),
           ("xdg_wm_base", 7), ("wp_viewporter", 1), ("wp_fractional_scale_manager_v1", 1),
           ("zxdg_decoration_manager_v1", 1), ("wp_cursor_shape_manager_v1", 2), ("zwp_text_input_manager_v3", 1),
           ("zwp_pointer_gestures_v1", 3), ("zxdg_exporter_v2", 1), ("xdg_activation_v1", 1)]
OLD = [("wl_compositor", 4), ("wl_shm", 1), ("wl_output", 2), ("wl_seat", 5), ("wl_data_device_manager", 2),
       ("xdg_wm_base", 1)]


def requests():
    out = {}
    for name, list_ in CORE.items():
        out[name] = [(m + "  ").split(" ")[:3] for m in list_]
    source = (pathlib.Path(__file__).parent / "../../wayland/src/protocols.blood").read_text()
    lines = source.split('r#"')[1].split('"#')[0].splitlines()
    for head, line in zip(lines[::3], lines[1::3]):
        list_ = [(m + " ").split(" ")[:2] for m in line[1:].split(",") if m]
        out[head.split()[0]] = [(n, s.replace("?", ""), MAKES.get(n, "")) for n, s in list_]
    return out


def keymap(layout):
    x = ctypes.CDLL("libxkbcommon.so.0")
    for f in ("xkb_context_new", "xkb_keymap_new_from_names"):
        getattr(x, f).restype = ctypes.c_void_p
    x.xkb_keymap_get_as_string.restype = ctypes.c_char_p
    names = (ctypes.c_char_p * 5)(b"evdev", b"pc105", layout.encode(), b"", b"")
    context = ctypes.c_void_p(x.xkb_context_new(0))
    made = ctypes.c_void_p(x.xkb_keymap_new_from_names(context, names, 0))
    return x.xkb_keymap_get_as_string(made, 1) + b"\0"


class Compositor:
    def __init__(self, sock, offers):
        self.offers, self.held = offers, None
        self.sock, self.data, self.fds = sock, b"", []
        self.objects, self.tables, self.log = {1: "wl_display"}, requests(), []
        self.pools, self.buffers, self.mimes, self.next, self.serial = {}, {}, {}, 0xfeffffff, 100
        self.attached, self.shown, self.frames, self.first = None, (0, 0, b""), 0, None
        # Like a compositor whose window is behind others: takes frames, but doesn't ask for more
        self.covered = False
        # Gives a window its size without being told to
        self.answers = False

    def id(self, interface, first=False):
        """The newest object with this interface, or the oldest."""
        list_ = [i for i, n in self.objects.items() if n == interface]
        return list_[0 if first else -1] if list_ else 0

    def send(self, to, op, signature="", *args, fd=None):
        if isinstance(to, str):
            to = self.id(to)
        body = b""
        for c, a in zip(signature, args):
            if c in "suona" and isinstance(a, (str, bytes)):
                raw = a.encode() + b"\0" if isinstance(a, str) else a
                body += struct.pack("<I", len(raw)) + raw + b"\0" * (-len(raw) % 4)
            elif c == "f":
                body += struct.pack("<i", round(a * 256))
            else:
                body += struct.pack("<I", a & 0xffffffff)
        message = struct.pack("<II", to, (len(body) + 8) << 16 | op) + body
        if self.held is not None:
            self.held += message
            return
        socket.send_fds(self.sock, [message], [fd] if fd is not None else [])

    def together(self, *events):
        self.held = b""
        for e in events:
            self.send(*e)
        self.sock.sendall(self.held)
        self.held = None

    def tick(self):
        self.serial += 1
        return self.serial

    def pump(self, secs):
        """Answers requests for so long."""
        end = time.monotonic() + secs
        while (left := end - time.monotonic()) > 0:
            if not select.select([self.sock], [], [], left)[0]:
                return
            data, fds, _, _ = socket.recv_fds(self.sock, 65536, 16)
            if not data:
                raise EOFError
            self.data += data
            self.fds += fds
            while len(self.data) >= 8:
                to, word = struct.unpack("<II", self.data[:8])
                if len(self.data) < word >> 16:
                    break
                body, self.data = self.data[8:word >> 16], self.data[word >> 16:]
                self.request(to, word & 0xffff, body)

    def pump_for(self, secs):
        """The same, but for all of the time, whatever comes."""
        end = time.monotonic() + secs
        while (left := end - time.monotonic()) > 0:
            self.pump(left)

    def request(self, to, op, body):
        interface = self.objects[to]
        name, signature, makes = self.tables[interface][op]
        args, at = [], 0
        for c in signature:
            if c == "h":
                args.append(self.fds.pop(0))
                continue
            v, = struct.unpack_from("<i" if c in "if" else "<I", body, at)
            at += 4
            if c == "s":
                args.append(body[at:at + v - 1].decode() if v else None)
                at += (v + 3) & ~3
            else:
                args.append(v / 256 if c == "f" else v)
        self.log.append((interface, name, args))
        if "n" in signature:
            self.objects[args[signature.index("n")]] = args[1] if makes == "?" else makes
        if name in ("destroy", "release"):
            del self.objects[to]
            if to < 0xff000000:
                self.send(1, 1, "u", to)
        elif name == "sync":
            self.send(args[0], 0, "u", 0)
            del self.objects[args[0]]
            self.send(1, 1, "u", args[0])
        elif name == "get_registry":
            for i, (n, v) in enumerate(self.offers):
                self.send(args[0], 0, "usu", i + 1, n, v)
        elif name == "bind" and args[1] == "wl_seat":
            self.send(args[3], 0, "u", 3)
        elif name == "bind" and args[1] == "wl_shm":
            for f in (0, 1):
                self.send(args[3], 0, "u", f)
        elif name == "bind" and args[1] == "wl_output":
            self.send(args[3], 3, "i", 2)
        elif name == "create_pool":
            self.pools[args[0]] = mmap.mmap(args[1], args[2])
            os.close(args[1])
        elif name == "create_buffer":
            self.buffers[args[0]] = (self.pools[to], *args[1:])
        elif name == "attach" and interface == "wl_surface" and to == self.id("wl_surface", first=True):
            self.attached = args[0]
        elif name == "commit" and self.attached:
            self.show()
        elif name == "commit" and self.answers and self.id("xdg_toplevel") and not self.calls("ack_configure"):
            self.configure(0, 0, [4])
        elif name == "export_toplevel":
            self.send(args[0], 0, "s", "abc")
        elif name == "offer":
            self.mimes.setdefault(to, []).append(args[0])

    def calls(self, name):
        return [a for _, n, a in self.log if n == name]

    def configure(self, w, h, states):
        self.send("xdg_toplevel", 0, "iia", w, h, struct.pack(f"<{len(states)}I", *states))
        serial = self.tick()
        self.send("xdg_surface", 0, "u", serial)
        return serial

    def show(self):
        """Takes the frame that was committed and asks for the next one."""
        pool, offset, w, h, stride, _ = self.buffers[self.attached]
        self.shown = w, h, pool[offset:offset + stride * h]
        self.frames += 1
        self.first = self.first or self.shown
        self.send(self.attached, 0)
        self.attached = None
        if not self.covered:
            self.ask()

    def ask(self):
        for i in [i for i, n in self.objects.items() if n == "wl_callback"]:
            self.send(i, 0, "u", 0)
            del self.objects[i]
            self.send(1, 1, "u", i)

    def offer(self, *mimes):
        self.next += 1
        self.objects[self.next] = "wl_data_offer"
        self.send("wl_data_device", 0, "n", self.next)
        for m in mimes:
            self.send(self.next, 0, "s", m)
        return self.next

    def key(self, code, down):
        self.send("wl_keyboard", 3, "uuuu", self.tick(), 0, code, down)

    def press(self, code):
        self.key(code, 1)
        self.key(code, 0)


def png(path, w, h, bgra):
    rows = b"".join(b"\0" + bytes(v for x in range(w) for v in bgra[(y * w + x) * 4:][:3][::-1]) for y in range(h))
    part = lambda n, d: struct.pack(">I", len(d)) + n + d + struct.pack(">I", zlib.crc32(n + d))
    pathlib.Path(path).write_bytes(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                                   + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b""))


def play(c, check, picture):
    c.pump(0.5)
    check("asked the system for its title bar", c.calls("set_mode") == [[2]])
    check("named itself", c.calls("set_title")[:1] == [["Sanguine"]] and c.calls("set_app_id") == [["sanguine-sample"]])
    c.send("zxdg_toplevel_decoration_v1", 0, "u", 2)
    c.send("wp_fractional_scale_v1", 0, "u", 150)
    c.send("xdg_wm_base", 0, "u", 77)
    first = c.configure(0, 0, [4])
    c.pump(0.4)
    check("answered the ping", c.calls("pong") == [[77]])
    check("answered configure before the frame", c.calls("ack_configure") == [[first]])
    check("said how big it is", c.calls("set_destination") == [[320, 200]] and c.calls("set_window_geometry") == [[0, 0, 320, 200]])
    w, h, pixels = c.shown
    check("drew 400 x 250 pixels at 125%", (w, h) == (400, 250))
    at = lambda x, y: tuple(pixels[(y * w + x) * 4:][:4])
    check("the picture arrived", at(0, 0) == (255,) * 4 and at(200, 125) == (64, 127, 127, 255))
    if picture:
        png(picture, w, h, pixels)

    surface, pointer = c.id("wl_surface"), "wl_pointer"
    enter = c.tick()
    c.send(pointer, 0, "uoff", enter, surface, 100.5, 50.25)
    c.send(pointer, 5)
    c.together(*(e for x in (110, 120, 130) for e in ((pointer, 2, "uff", 0, x, 60), (pointer, 5))))
    c.pump(0.1)
    check("set the cursor by name", c.calls("set_shape") == [[enter, 9]])
    for down in (1, 0, 1, 0):
        press = c.tick()
        c.send(pointer, 3, "uuuu", press, 0, 0x110, down)
        c.send(pointer, 5)
        c.pump(0.03)
    source = c.id("wl_data_source")
    check("offered text", "text/plain;charset=utf-8" in c.mimes.get(source, []))
    r, wr = os.pipe()
    c.send(source, 1, "s", "text/plain;charset=utf-8", fd=wr)
    os.close(wr)
    c.pump(0.1)
    check("handed over what it copied", os.read(r, 100) == b"copied by the sample")

    # A wheel: source, 120ths, the amount
    c.send(pointer, 6, "u", 0)
    c.send(pointer, 9, "ui", 0, 120)
    c.send(pointer, 4, "uuf", 0, 0, 15)
    c.send(pointer, 5)
    # Fingers, which stop while they move
    for _ in range(6):
        c.send(pointer, 6, "u", 1)
        c.send(pointer, 4, "uuf", 0, 0, 10)
        c.send(pointer, 5)
        c.pump(0.01)
    c.send(pointer, 6, "u", 1)
    c.send(pointer, 7, "uu", 0, 0)
    c.send(pointer, 5)
    c.pump(2.5)
    c.send("zwp_pointer_gesture_pinch_v1", 0, "uuou", c.tick(), 0, surface, 2)
    c.send("zwp_pointer_gesture_pinch_v1", 1, "uffff", 0, 0, 0, 1.5, 0)
    c.send("zwp_pointer_gesture_pinch_v1", 1, "uffff", 0, 0, 0, 3, 0)
    c.send("zwp_pointer_gesture_pinch_v1", 2, "uui", c.tick(), 0, 0)

    # A German keyboard: Z is where Y is on a US one, and the accent key waits for a letter
    text = keymap("de")
    fd = os.memfd_create("keymap")
    os.write(fd, text)
    c.send("wl_keyboard", 0, "uu", 1, len(text), fd=fd)
    c.send("wl_keyboard", 5, "ii", 25, 200)
    c.send("wl_keyboard", 1, "uoa", c.tick(), surface, b"")
    c.send("wl_keyboard", 4, "uuuuu", c.tick(), 0, 0, 0, 0)
    c.press(21)
    c.key(30, 1)
    c.pump(0.38)
    c.key(30, 0)
    c.press(13)
    c.press(18)
    offer = c.offer("text/plain;charset=utf-8", "text/html")
    c.send("wl_data_device", 5, "o", offer)
    c.send("wl_keyboard", 4, "uuuuu", c.tick(), 4, 0, 0, 0)
    c.press(47)
    c.send("wl_keyboard", 4, "uuuuu", c.tick(), 0, 0, 0, 0)
    c.pump(0.1)
    (mime, fd), = c.calls("receive")
    check("asked for text to paste", mime == "text/plain;charset=utf-8")
    os.write(fd, "zwei\r\nZeilen, gr\u00fc".encode()[:-1])
    c.pump(0.05)
    os.write(fd, "\u00fc".encode()[1:] + b"n")
    os.close(fd)

    c.send("zwp_text_input_v3", 0, "o", surface)
    c.pump(0.1)
    check("turned the input method on at the caret", c.calls("enable") == [[]] and c.calls("set_cursor_rectangle") == [[20, 30, 1, 16]])
    c.send("zwp_text_input_v3", 2, "sii", "\u306b\u307b", 6, 6)
    c.send("zwp_text_input_v3", 5, "u", 1)
    c.send("zwp_text_input_v3", 3, "s", "\u65e5\u672c")
    c.send("zwp_text_input_v3", 5, "u", 1)

    offer = c.offer("text/uri-list")
    c.send("wl_data_device", 1, "uoffo", c.tick(), surface, 10, 20, offer)
    c.send("wl_data_device", 3, "uff", 0, 30, 40)
    c.send("wl_data_device", 4)
    c.pump(0.1)
    check("takes files", c.calls("accept")[-1][1] == "text/uri-list" and [1, 1] in c.calls("set_actions"))
    fd = c.calls("receive")[-1][1]
    os.write(fd, b"file:///home/me/a%20b.txt\r\nfile://host/c.txt\r\nhttps://example.com/\r\n")
    os.close(fd)
    c.pump(0.1)
    check("finished the drop", c.calls("finish") == [[]])

    c.configure(500, 300, [1, 4])
    c.pump(0.4)
    check("drew the new size", c.shown[:2] == (625, 375))
    c.configure(500, 300, [1, 9])
    c.pump(0.05)
    c.configure(500, 300, [1, 4])
    c.send("wl_keyboard", 2, "uo", c.tick(), surface)
    c.pump(0.05)
    c.send("xdg_toplevel", 1)
    try:
        c.pump(1.0)
    except (EOFError, ConnectionError):
        pass


def play_old(c, check, picture):
    c.pump(0.5)
    c.configure(0, 0, [])
    c.pump(0.4)
    check("one pixel per point at first", c.shown[:2] == (320, 200))
    surface, output, pointer = c.id("wl_surface"), c.id("wl_output"), "wl_pointer"
    c.send(surface, 0, "o", output)
    c.pump(0.3)
    check("two on a screen with scale 2", c.shown[:2] == (640, 400) and c.calls("set_buffer_scale")[-1] == [2])
    enter = c.tick()
    c.together((pointer, 0, "uoff", enter, surface, 100, 100), (pointer, 5))
    c.pump(0.4)
    (serial, picture_of, x, y), = c.calls("set_cursor")
    check("a cursor from the theme", serial == enter and picture_of not in (0, surface) and max(x, y) < 24
          and len(c.calls("create_buffer")) > 2)
    # The left edge without the system's border
    press = c.tick()
    c.together((pointer, 2, "uff", 0, 2, 100), (pointer, 5), (pointer, 3, "uuuu", press, 0, 0x110, 1), (pointer, 5))
    c.pump(0.2)
    check("resizes at its own edge", c.calls("resize")[-1] == [c.id("wl_seat"), press, 4])
    c.together((pointer, 1, "uo", c.tick(), surface), (pointer, 5), (pointer, 0, "uoff", c.tick(), surface, 50, 50),
               (pointer, 5), (pointer, 6, "u", 0), (pointer, 8, "ui", 0, -2), (pointer, 4, "uuf", 0, 0, -30), (pointer, 5))
    c.pump(0.1)
    c.send(surface, 1, "o", output)
    c.pump(0.1)
    c.send(surface, 0, "o", output)
    c.send("xdg_toplevel", 1)
    try:
        c.pump(1.0)
    except (EOFError, ConnectionError):
        pass


def ticks(pid):
    """How much CPU time the program has used, in hundredths of a second."""
    return sum(map(int, pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[11:13]))


def play_counter(c, check, picture, pid):
    c.pump(0.5)
    check("asked the system for its title bar", c.calls("set_mode") == [[2]])
    check("named itself", c.calls("set_title")[:1] == [["Counter"]])
    c.send("zxdg_toplevel_decoration_v1", 0, "u", 2)
    first = c.configure(0, 0, [4])
    c.pump(1.5)
    check("answered configure", [first] in c.calls("ack_configure"))
    check("drew", c.shown[:2] == (420, 280))
    start = c.shown[2]
    check("text and buttons are there", len({start[i:i + 4] for i in range(0, len(start), 4)}) > 20)

    def rests(what):
        used, frames = ticks(pid), c.frames
        c.pump_for(3)
        used, frames = ticks(pid) - used, c.frames - frames
        check(f"{what}: {used} hundredths of a second and {frames} frames in 3 s", used <= 1 and frames == 0)
    rests("rests")

    surface, pointer = c.id("wl_surface", first=True), "wl_pointer"
    def click(x, y):
        c.together((pointer, 0, "uoff", c.tick(), surface, x, y), (pointer, 5))
        c.pump_for(0.3)
        for down in (1, 0):
            c.together((pointer, 3, "uuuu", c.tick(), 0, 0x110, down), (pointer, 5))
            c.pump_for(0.05)
        c.together((pointer, 1, "uo", c.tick(), surface), (pointer, 5))
        c.pump_for(1.0)
    def number():
        w, h, pixels = c.shown
        return b"".join(pixels[(y * w + 150) * 4:][:120 * 4] for y in range(90, 140))
    zero = number()
    click(243, 176)
    one = number()
    check("a click on More changes the number", zero != one)
    click(174, 176)
    check("a click on Less changes it back", number() == zero)
    rests("rests again")

    # Behind another window
    c.covered = True
    click(243, 176)
    c.pump_for(1.0)
    rests("rests while it's covered")
    c.send("xdg_wm_base", 0, "u", 77)
    c.pump_for(0.2)
    check("answers a ping there", c.calls("pong") == [[77]])
    c.covered = False
    c.ask()
    c.pump_for(1.0)
    check("shows what happened when it's seen again", number() == one)

    c.configure(600, 400, [1, 4])
    c.pump_for(1.0)
    check("drew the new size", c.shown[:2] == (600, 400) and c.calls("set_window_geometry")[-1] == [0, 0, 600, 400])
    for w in range(601, 641):
        c.configure(w, 400, [3, 4])
        c.pump_for(0.01)
    c.configure(640, 420, [4])
    c.pump_for(1.0)
    check("and the last of many", c.shown[:2] == (640, 420))
    c.send("wp_fractional_scale_v1", 0, "u", 180)
    c.pump_for(1.0)
    check("one and a half pixels per point", c.shown[:2] == (960, 630) and c.calls("set_destination")[-1] == [640, 420])
    rests("rests after that")
    if picture:
        png(picture, *c.shown)
    c.send("xdg_toplevel", 1)
    try:
        c.pump_for(2.0)
    except (EOFError, ConnectionError):
        pass


def play_bar(c, check, picture, pid):
    c.pump(0.5)
    check("wants its own title bar", c.calls("set_mode") == [[1]])
    c.send("zxdg_toplevel_decoration_v1", 0, "u", 1)
    # A screen that shows 50 frames a second
    c.covered = True
    c.configure(0, 0, [4])
    for _ in range(100):
        c.pump_for(0.02)
        c.ask()
    c.covered = False
    c.ask()
    c.pump_for(0.5)
    used = ticks(pid)
    c.pump_for(2)
    check("rests when it's done", ticks(pid) - used <= 1)

    surface, pointer = c.id("wl_surface", first=True), "wl_pointer"
    def press(x, y, button=0x110, times=1):
        c.together((pointer, 0, "uoff", c.tick(), surface, x, y), (pointer, 5))
        c.pump_for(0.2)
        for down in (1, 0) * times:
            c.together((pointer, 3, "uuuu", c.tick(), 0, button, down), (pointer, 5))
            c.pump_for(0.05)
        c.pump_for(0.3)
        c.together((pointer, 1, "uo", c.tick(), surface), (pointer, 5))
        c.pump_for(0.1)
    press(100, 15)
    check("the bar moves the window", len(c.calls("move")) == 1)
    press(100, 15, button=0x111)
    check("and has the system's menu", len(c.calls("show_window_menu")) == 1)
    press(100, 15, times=2)
    check("two clicks make it large", len(c.calls("set_maximized")) == 1)
    press(340, 15)
    check("so does its button", len(c.calls("set_maximized")) == 2 and len(c.calls("move")) == 2)
    press(20, 95)
    if picture:
        png(picture, *c.shown)
    try:
        press(380, 15)
        c.pump_for(1)
    except (EOFError, ConnectionError):
        pass


def play_desk(c, check, picture, pid, d, env):
    """Everything around the window, with the desktop `d`."""
    from gi.repository import GLib
    c.pump(0.5)
    c.configure(0, 0, [4])
    c.pump_for(2)
    background = lambda frame: frame[2][(150 * frame[0] + 200) * 4:][:3]
    check("is light from its first frame", sum(background(c.first)) > 600 and sum(background(c.shown)) > 600)
    d.setting("org.freedesktop.appearance", "color-scheme", GLib.Variant("u", 1))
    c.pump_for(0.5)
    check("and gets dark while it runs", sum(background(c.shown)) < 200)
    surface, pointer = c.id("wl_surface", first=True), "wl_pointer"
    def press(x, y):
        c.together((pointer, 0, "uoff", c.tick(), surface, x, y), (pointer, 5))
        c.pump_for(0.1)
        for down in (1, 0):
            c.together((pointer, 3, "uuuu", c.tick(), 0, 0x110, down), (pointer, 5))
            c.pump_for(0.05)
        c.pump_for(0.5)

    press(20, 95)
    call = d.next()
    check("asks for files in front of its window", call[:3] == ("OpenFile", "wayland:abc", "Open") and call[3]["modal"])
    d.respond(call, 0, uris=GLib.Variant("as", ["file:///tmp/a.txt"]))
    c.pump_for(0.3)

    press(100, 95)
    before = c.shown[2]
    if picture:
        png(picture, *c.shown)
    used = ticks(pid)
    c.pump_for(2)
    check("rests with its menu open", ticks(pid) - used <= 1)
    # The menu starts at the pointer: 5 of border and padding, then the first item
    press(130, 115)
    check("the menu closes when something is chosen", c.shown[2] != before)
    press(100, 95)
    press(380, 190)

    d.link("org.freedesktop.Notifications", "/org/freedesktop/Notifications", d.xml.NOTES)
    d.link("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher", d.xml.WATCHER)
    press(180, 95)
    call = d.next()
    check("has an icon", call[0] == "RegisterStatusNotifierItem")
    item, host = call, d.links["org.kde.StatusNotifierWatcher"]
    for member, args in (("ProvideXdgActivationToken", GLib.Variant("(s)", ("tok",))), ("Activate", GLib.Variant("(ii)", (0, 0)))):
        host.call(call[1], "/StatusNotifierItem", "org.kde.StatusNotifierItem", member, args, None, 0, 1000, None, None)
    c.pump_for(0.5)
    check("a click on it brings the window to the front", c.calls("activate") == [["tok", surface]])
    press(260, 95)
    call = d.next()
    check("notifies", call[0] == "Notify" and call[4:6] == ("Sample", "Press this"))
    where = ("org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications")
    d.signal(*where, "ActivationToken", "(us)", 41, "note")
    d.signal(*where, "ActionInvoked", "(us)", 41, "default")
    c.pump_for(0.5)
    check("a click on that does too", c.calls("activate")[1:] == [["note", surface]])

    second = subprocess.Popen([sys.argv[1], "--file", "b.txt"], env=dict(env, XDG_ACTIVATION_TOKEN="second"))
    end = time.monotonic() + 5
    while second.poll() is None and time.monotonic() < end:
        c.pump_for(0.05)
    check("a second one ends at once", second.poll() == 0)
    second.kill()
    c.pump_for(0.5)
    check("and brings the first to the front", c.calls("activate")[2:] == [["second", surface]])
    used = ticks(pid)
    c.pump_for(2)
    check("rests with all that", ticks(pid) - used <= 1)

    # Closing hides it, since there's the icon
    frames = c.frames
    c.send("xdg_toplevel", 1)
    c.pump_for(0.5)
    check("goes off the screen", c.id("xdg_toplevel") == 0 and c.id("xdg_surface") == 0 and c.calls("attach")[-1] == [0, 0, 0])
    used = ticks(pid)
    c.pump_for(2)
    check("rests there", ticks(pid) - used <= 1 and c.frames == frames)
    d.setting("org.freedesktop.appearance", "color-scheme", GLib.Variant("u", 2))
    c.pump_for(0.3)
    ask = lambda path, interface, member, signature, *args: host.call(call[1], path, interface, member,
        GLib.Variant(signature, args), None, 0, 1000, None, None)
    call = item
    ask("/StatusNotifierItem", "org.kde.StatusNotifierItem", "ProvideXdgActivationToken", "(s)", "back")
    ask("/MenuBar", "com.canonical.dbusmenu", "Event", "(isvu)", 1, "clicked", GLib.Variant("i", 0), 0)
    c.pump_for(0.5)
    check("asks to be a window again", c.id("xdg_toplevel") != 0 and c.calls("set_title")[-1] == ["Sample"] and c.frames == frames)
    c.configure(500, 300, [4])
    c.pump_for(0.5)
    check("and is shown with what changed", c.frames > frames and sum(background(c.shown)) > 600 and c.shown[:2] == (500, 300))
    check("in front", c.calls("activate")[3:] == [["back", surface]])
    used = ticks(pid)
    c.pump_for(2)
    check("rests again", ticks(pid) - used <= 1)
    ask("/MenuBar", "com.canonical.dbusmenu", "Event", "(isvu)", 3, "clicked", GLib.Variant("i", 0), 0)
    try:
        c.pump_for(1)
    except (EOFError, ConnectionError):
        pass


def serve_others(listener):
    """Mesa connects once more by itself to ask which card the compositor uses."""
    def serve(sock):
        try:
            c = Compositor(sock, GLOBALS)
            c.answers = True
            c.pump_for(60)
        except (EOFError, OSError):
            sock.close()
    while True:
        try:
            threading.Thread(target=serve, args=(listener.accept()[0],), daemon=True).start()
        except OSError:
            return


def main():
    old, counter = "--old" in sys.argv, "--counter" in sys.argv
    bar = "--bar" in sys.argv
    desk = "--desk" in sys.argv
    if desk:
        sys.argv.remove("--desk")
    if counter:
        sys.argv.remove("--counter")
    if bar:
        sys.argv.remove("--bar")
    if old:
        sys.argv.remove("--old")
    said = {}
    def check(what, ok):
        said[what] = ok
        print(("ok    " if ok else "WRONG ") + what)
    with tempfile.TemporaryDirectory() as folder:
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(folder + "/wayland-fake")
        listener.listen(1)
        env = dict(os.environ, XDG_RUNTIME_DIR=folder, WAYLAND_DISPLAY="wayland-fake", LC_ALL="en_US.UTF-8",
                   DBUS_SESSION_BUS_ADDRESS=f"unix:path={folder}/bus")
        if desk:
            import fake_desktop
            d = fake_desktop.Desktop(folder)
            d.xml = fake_desktop
            d.settings["org.freedesktop.appearance"]["color-scheme"] = fake_desktop.GLib.Variant("u", 2)
            d.portal()
        client = subprocess.Popen([sys.argv[1]] + ([] if counter or bar or desk else ["20"]), env=env, stderr=subprocess.PIPE, text=True)
        listener.settimeout(5)
        c = Compositor(listener.accept()[0], OLD if old else GLOBALS)
        listener.settimeout(None)
        threading.Thread(target=serve_others, args=(listener,), daemon=True).start()
        try:
            picture = sys.argv[2] if len(sys.argv) > 2 else None
            if counter:
                play_counter(c, check, picture, client.pid)
            elif desk:
                play_desk(c, check, picture, client.pid, d, env)
            elif bar:
                play_bar(c, check, picture, client.pid)
            else:
                (play_old if old else play)(c, check, picture)
        except (EOFError, ConnectionError):
            check("stayed until the end", False)
        finally:
            c.sock.close()
            if desk:
                d.daemon.kill()
            try:
                output = client.communicate(timeout=3)[1]
            except subprocess.TimeoutExpired:
                client.kill()
                output = client.communicate()[0] or client.stderr.read()
                check("ended by itself", False)
    print(output)
    if bar:
        frames = [int(l.split()[0]) for l in output.splitlines() if l.endswith(" frames")]
        check("about 50 frames in the second it moved", len(frames) == 1 and 40 <= frames[0] <= 60)
        check("a task woke it", "heard from a task" in output)
        check("there's nobody to ask, and it says so", "Nobody can answer" in output and "open cancelled" in output)
    if desk:
        said_so = [l for l in output.splitlines() if l.split()[0] in ("open", "menu", "tray", "sanguine-sample")]
        check("was told everything", said_so == ["open /tmp/a.txt", "menu item 0", "menu cancelled", "tray item 0",
                                                 f"sanguine-sample {os.getcwd()}|--file|b.txt", "tray item 0", "tray item 2"])
    if counter or bar or desk:
        check("ended by itself", client.returncode == 0)
        sys.exit(not all(said.values()))
    lines = output.splitlines()
    has = lambda *want: all(w in lines for w in want)
    # In this order, others may be in between
    rest = iter(lines)
    follows = lambda *want: all(any(w == l for l in rest) for w in want)
    ended = client.returncode == 0 and "close" in lines and lines[-1].startswith("closed")
    if old:
        check("the edge isn't the app's", follows("move 100.0 100.0", "leave", "move 50.0 50.0") and "down" not in output)
        check("two notches up", has("wheel 0.0 -96.0 precise false notch"))
        check("hidden on no screen", follows("visible false", "visible true"))
        check("its own title bar", "own title bar: true" in lines[0])
        check("ended by itself", ended)
        sys.exit(not all(said.values()))
    check("scale and size", has("resize 320.0 200.0 scale 1.25", "resize 500.0 300.0 scale 1.25"))
    check("moves in one batch are one", not has("move 110.0 60.0") and has("move 130.0 60.0"))
    check("a double click", has("down 130.0 60.0 left true clicks 1", "down 130.0 60.0 left true clicks 2"))
    check("a notch", has("wheel 0.0 48.0 precise false notch"))
    check("fingers", lines.count("wheel 0.0 10.0 precise true moving") == 6)
    coast = [float(l.split()[2]) for l in lines if l.endswith("coasting")]
    check("goes on and slows down", len(coast) > 20 and coast[0] > 2 and coast[-1] < 0.5 and lines.count("wheel 0.0 0.0 precise true ended") == 1)
    check("a pinch", has("pinch 1.5 moving", "pinch 2.0 moving", "pinch 1.0 ended"))
    check("keys by layout", has("key down Z ctrl false shift false repeat false", "text z"))
    repeats = lines.count("key down A ctrl false shift false repeat true")
    check("the key repeats", 3 <= repeats <= 6 and lines.count("text a") == repeats + 1)
    check("dead keys", has("text \u00e9"))
    check("Ctrl types nothing", not has("text v") and has("key down V ctrl true shift false repeat false"))
    check("pasted", "paste zwei\nZeilen, gr\u00fcn" in output)
    check("composed", follows("compose '\u306b\u307b' 6", "compose '' 0", "text \u65e5\u672c"))
    check("dropped", has("drop 30.0 40.0 /home/me/a b.txt|/c.txt"))
    check("hidden and back", follows("visible false", "visible true"))
    check("focus", has("focus true", "focus false"))
    check("ended by itself", ended)
    sys.exit(not all(said.values()))


main()
