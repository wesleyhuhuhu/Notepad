# Wakes the PC. Runs on a Raspberry Pi Pico W or Pico 2 W (MicroPython) that stays in one of the PC's
# USB ports, and is put there by setup.ps1.
#
# A sleeping PC can't receive anything, so the website and the app leave a note in a mailbox on the
# internet (mailbox.sql), under a name only they know. This looks there every few seconds while the PC
# sleeps, and wakes it two ways: over the USB cable, like a keyboard, and with a "magic packet" over the
# home network. It also leaves word there whether the PC is asleep.
# The bridge (bridge/sleep.js) talks to it over the same cable, one line of JSON each way:
#   {"say": "hello", "asleep": false, "box": {"url": "...", "key": "...", "name": "..."}, "macs": [...], "nets": [...]}
#   {"say": "wifi", "ssid": "...", "password": "..."}   from setup.ps1
#   {"say": "look"}                                     how it is doing
# It never sees chats, messages or access tokens. The mailbox's certificate isn't checked: whoever
# could pretend to be it could wake the PC, and nothing else.
import asyncio
import gc
import json
import select
import socket
import sys
import time

import machine
import network

FILE = "wake.json"
SILENT = 150         # seconds without the bridge's hello, after which the PC counts as asleep
TRY_FOR = 120        # seconds to keep trying to wake it
LOOK = 3, 20         # seconds between looks into the mailbox: while the PC sleeps, while it's awake
OLD = 120            # seconds after which a note doesn't count any more

keep = {"ssid": "", "password": "", "box": {}, "macs": [], "nets": []}
wlan = network.WLAN(network.STA_IF)
led = machine.Pin("LED", machine.Pin.OUT)
key = False          # the PC sees a keyboard that may wake it
online = False       # the mailbox can be reached
reached = 0          # when it last could
trouble = ""         # why not
asleep = None        # None until the bridge said hello
heard = 0            # its last hello
told = None          # what was last said there about the PC (asleep: True or False)
asked = 0            # when that was last tried
tried = 0            # when the keyboard part was last fetched
signalled = False    # a wake-up was asked for since the PC fell asleep
waking = None
link = None          # the open connection to the mailbox: its address, reader, writer
turn = asyncio.Lock()
alive = 0


def now():
    return int(time.time())  # nobody sets this clock, but it never goes back


def since(t):
    return now() - t


def load():
    try:
        with open(FILE) as f:
            keep.update({k: v for k, v in json.load(f).items() if k in keep})
    except (OSError, ValueError):
        pass


def save():
    with open(FILE, "w") as f:
        json.dump(keep, f)


# ------------------------------------------------------------- the keyboard --
def keyboard():
    global key
    try:
        import usb.device
        from usb.device.keyboard import KeyboardInterface
    except ImportError:
        return  # fetched once the Wi-Fi works
    # The usual kind of device with several functions: this one keeps its serial port too.
    try:
        usb.device.get().init(KeyboardInterface(), builtin_driver=True, remote_wakeup=True, product_str="PC wake-up key", device_class=0xEF, device_subclass=2, device_protocol=1)
        key = True
    except Exception:
        # Back to the serial port alone, or nobody could reach it over the cable any more.
        d = machine.USBDevice()
        d.active(False)
        d.builtin_driver = d.BUILTIN_DEFAULT
        d.active(True)


def fetch_keyboard():
    global tried
    if tried and since(tried) < 600:
        return
    tried = now()
    try:
        import mip

        mip.install("usb-device-keyboard")
    except Exception:
        return
    try:
        import usb.device.keyboard  # noqa: F401
    except ImportError:
        return
    machine.reset()


# ------------------------------------------------------------------ waking --
def magic():
    # Six times FF, then the network card's address 16 times.
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.setsockopt(socket.SOL_SOCKET, getattr(socket, "SO_BROADCAST", 0x20), 1)
        for mac in keep["macs"]:
            packet = b"\xff" * 6 + bytes(int(x, 16) for x in mac.split(":")) * 16
            for to in ["255.255.255.255"] + keep["nets"]:
                try:
                    s.sendto(packet, (to, 9))
                except OSError:
                    pass
    finally:
        s.close()


async def wake():
    global waking
    was = asleep
    try:
        for i in range(TRY_FOR):
            # Done, or it wasn't asleep as far as anyone knows: then a few tries are enough.
            if asleep is False and (was is not False or i > 3):
                break
            if key:
                machine.USBDevice().remote_wakeup()  # does nothing unless the PC is asleep
            try:
                magic()
            except Exception:
                pass
            await asyncio.sleep(1)
    finally:
        waking = None


def note():
    global signalled, waking
    if asleep is not False:
        signalled = True
    if not waking:
        waking = asyncio.create_task(wake())


# ------------------------------------------------------------- the mailbox --
async def hang_up():
    global link
    old, link = link, None
    if old:
        try:
            old[2].close()
            await asyncio.wait_for(old[2].wait_closed(), 5)  # MicroPython closes it here
        except Exception:
            pass
        gc.collect()


async def connect(url):
    global link
    tls, port = None, 80
    kind, host = url.split("://")
    if kind == "https":
        import ssl

        port = 443
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        if hasattr(tls, "check_hostname"):
            tls.check_hostname = False
        tls.verify_mode = ssl.CERT_NONE
    if ":" in host:
        host, port = host.split(":")
    r, w = await asyncio.wait_for(asyncio.open_connection(host, int(port), ssl=tls), 15)
    link = url, r, w


async def exchange(what, more):
    url, r, w = link
    box = keep["box"]
    body = json.dumps(dict(more, name=box["name"]))
    head = "POST /rest/v1/rpc/%s HTTP/1.1\r\nHost: %s\r\napikey: %s\r\nUser-Agent: wake\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n"
    w.write((head % (what, url.split("://")[1], box["key"], len(body)) + body).encode())
    await asyncio.wait_for(w.drain(), 10)
    status = int((await asyncio.wait_for(r.readline(), 10)).split()[1])
    size, parts = 0, False
    while True:
        h = (await asyncio.wait_for(r.readline(), 10)).decode().strip().lower()
        if not h:
            break
        if h.startswith("content-length:"):
            size = int(h.split(":")[1])
        elif h.startswith("transfer-encoding:"):
            parts = "chunked" in h
    data = b""
    if parts:
        while True:
            size = int((await asyncio.wait_for(r.readline(), 10)).decode().split(";")[0].strip(), 16)
            piece = await asyncio.wait_for(r.readexactly(size + 2), 10)
            if not size:
                break
            data += piece[:-2]
    elif size:
        data = await asyncio.wait_for(r.readexactly(size), 10)
    return status, data


async def ask(what, **more):
    # The connection stays open between questions: a new one takes about a second.
    global online, reached, trouble
    async with turn:
        while True:
            if link and link[0] != keep["box"]["url"]:
                await hang_up()
            fresh = not link
            try:
                if fresh:
                    await connect(keep["box"]["url"])
                status, data = await exchange(what, more)
                break
            except (Exception, asyncio.CancelledError) as e:
                await hang_up()
                if fresh or isinstance(e, asyncio.CancelledError):
                    trouble = "no answer"
                    raise
                # It was only closed meanwhile: once more, with a new one.
        if status != 200:
            await hang_up()
            online = False
            trouble = "unknown name" if status == 404 else "error %d" % status
            raise OSError(status)
        online, reached, trouble = True, now(), ""
        return json.loads(data)


async def leave_word():
    # True once it is known there whether the PC sleeps.
    global told, asked
    word, asked = asleep, now()
    try:
        await ask("pc_say", asleep=word)
        told = word
        return True
    except Exception:
        return False


async def watch():
    global online
    seen, failed = None, 0
    while True:
        try:
            await wifi()
            if not key:
                fetch_keyboard()
            if keep["box"]:
                j = await ask("pc_look")
                failed = 0
                # A note from while it was away counts too, but not an old one.
                if j["note"] != seen and j["age"] is not None and j["age"] < OLD:
                    note()
                seen = j["note"]
        except Exception:
            failed += 1
            if since(reached) > 45:
                online = False
        waited = 0
        while waited < (min(60, 5 * failed) if failed else LOOK[0] if asleep or not keep["box"] else LOOK[1]):
            await asyncio.sleep(1)
            waited += 1


async def wifi():
    if wlan.isconnected():
        return
    while not keep["ssid"]:
        await asyncio.sleep(1)
    wlan.active(False)
    await asyncio.sleep(1)
    wlan.active(True)
    try:
        wlan.config(pm=network.WLAN.PM_NONE)  # answers at once instead of napping between beacons
    except Exception:
        pass
    wlan.connect(keep["ssid"], keep["password"])
    for _ in range(40):
        if wlan.isconnected():
            return
        await asyncio.sleep(0.5)
    raise OSError("no Wi-Fi")


# --------------------------------------------------------------- the cable --
async def answer(j):
    global asleep, heard, signalled, told
    out = {"wake": 1, "ok": True, "wifi": wlan.isconnected(), "key": key}
    if j.get("say") == "wifi":
        keep["ssid"], keep["password"] = str(j.get("ssid", "")), str(j.get("password", ""))
        save()
        wlan.disconnect()
    elif j.get("say") == "hello":
        new = {k: j[k] for k in ("box", "macs", "nets") if k in j}
        if any(keep[k] != v for k, v in new.items()):
            if keep["box"] != new.get("box", keep["box"]):
                told = None
            keep.update(new)
            save()
        asleep, heard = bool(j.get("asleep")), now()
        out["woke"] = signalled and not asleep
        signalled = False
        if told != asleep:
            # The PC may only sleep once it's known there that it does.
            try:
                known = await asyncio.wait_for(leave_word(), 12)  # the bridge waits 16 seconds
            except asyncio.TimeoutError:
                known = False
            out["online"] = known
    out.setdefault("online", online)
    out["why"] = trouble
    return out


async def cable():
    poll = select.poll()
    poll.register(sys.stdin, select.POLLIN)
    line = ""
    while True:
        while poll.poll(0):
            c = sys.stdin.read(1)
            if c in ("\n", "\r"):
                if line:
                    try:
                        out = await answer(json.loads(line))
                    except Exception as e:
                        out = {"wake": 1, "error": str(e) or "error"}
                    print(json.dumps(out))
                line = ""
            elif c and len(line) < 2000:
                line += c
        await asyncio.sleep(0.05)


async def tick():
    global asleep, alive
    n = 0
    while True:
        alive = time.ticks_ms()
        n += 1
        led.value(1 if online else n % 2)  # steady: ready. Blinking: no connection
        # The PC went to sleep by itself or was shut down. A Pico that just started doesn't know either.
        if not asleep and since(heard) > SILENT:
            asleep = True
        if online and asleep is not None and told != asleep and since(asked) > 20:
            await leave_word()
        await asyncio.sleep(1)


def stuck(_):
    if time.ticks_diff(time.ticks_ms(), alive) > 180000:
        machine.reset()


async def main():
    global alive, heard
    load()
    keyboard()
    alive, heard = time.ticks_ms(), now()
    await asyncio.gather(cable(), tick(), watch())


def run():
    global alive
    alive = time.ticks_ms()
    timer = machine.Timer(period=10000, callback=stuck)
    try:
        asyncio.run(main())
    finally:
        timer.deinit()  # stopped over the cable, by setup.ps1


if __name__ == "__main__":
    run()
