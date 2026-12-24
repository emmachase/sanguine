"""Compares wayland/src/protocols.blood with the tables inside an installed library that has them, such as GTK 4 or
KWin's. Run in Linux: python3 tools/linux/protocols.py [library ..]"""
import ctypes, pathlib, struct, sys

libs = sys.argv[1:] or ["libgtk-4.so.1"]
for lib in libs:
    ctypes.CDLL(lib)
parts = []
for line in open("/proc/self/maps"):
    f = line.split()
    if len(f) > 5 and "r" in f[1] and any(pathlib.Path(f[5]).name.startswith(l.split(".so")[0]) for l in libs):
        start, end = (int(x, 16) for x in f[0].split("-"))
        parts.append((start, end, ctypes.string_at(start, end - start)))


def read(at, n):
    for start, end, data in parts:
        if start <= at and at + n <= end:
            return data[at - start:at - start + n]


def text(at):
    for start, end, data in parts:
        if start <= at < end:
            return data[at - start:data.index(b"\0", at - start)].decode("latin1")


def messages(at, n):
    out = []
    for i in range(n):
        name, signature, _ = struct.unpack("<QQQ", read(at + 24 * i, 24))
        out.append((text(name), text(signature).lstrip("0123456789")))
    return out


def find(name):
    """Every wl_interface with this name. Texts can be the end of longer ones."""
    for start, _, data in parts:
        i = -1
        while (i := data.find(name.encode() + b"\0", i + 1)) >= 0:
            pointer = struct.pack("<Q", start + i)
            for _, _, d in parts:
                j = -1
                while (j := d.find(pointer, j + 1)) >= 0:
                    if j % 8 or j + 40 > len(d):
                        continue
                    _, version, requests, at, events, at2 = struct.unpack("<QiiQi4xQ", d[j:j + 40])
                    if 0 < version < 20 and 0 <= requests < 40 and 0 <= events < 20:
                        try:
                            return messages(at, requests), messages(at2, events)
                        except (TypeError, ValueError):
                            pass


def ours():
    source = (pathlib.Path(__file__).parent / "../../wayland/src/protocols.blood").read_text()
    lines = source.split('r#"')[1].split('"#')[0].splitlines()
    for name, requests, events in zip(lines[::3], lines[1::3], lines[2::3]):
        split = lambda line: [tuple((m + " ").split(" ")[:2]) for m in line[1:].split(",") if m]
        yield name.split()[0], split(requests), split(events)


bad = 0
for name, requests, events in ours():
    theirs = find(name)
    if not theirs:
        print(f"{name}: not in the library")
    elif theirs[0][:len(requests)] == requests and theirs[1][:len(events)] == events:
        print(f"{name}: the same")
    else:
        bad += 1
        print(f"{name}: DIFFERENT\n  ours   {requests} {events}\n  theirs {theirs[0]} {theirs[1]}")
sys.exit(bad > 0)
