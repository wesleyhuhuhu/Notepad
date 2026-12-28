# Wakes the PC. Runs on a Raspberry Pi Pico W or Pico 2 W (MicroPython) that stays in one of the PC's
# USB ports, and is put there by setup.ps1.
#
# A sleeping PC can't receive anything, so the website and the app leave a note on ntfy.sh, under a
# name only they know. This picks it up and wakes the PC two ways: over the USB cable, like a keyboard,
# and with a "magic packet" over the home network. It also leaves word whether the PC is asleep.
# The bridge (bridge/sleep.js) talks to it over the same cable, one line of JSON each way:
#   {"say": "hello", "asleep": false, "topic": "...", "door": "...", "macs": [...], "nets": [...]}
#   {"say": "wifi", "ssid": "...", "password": "..."}   from setup.ps1
#   {"say": "look"}                                     how it is doing
# It never sees chats, messages or access tokens. The certificate of ntfy.sh isn't checked: whoever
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
AGAIN = 5 * 3600     # ntfy.sh forgets after 12 hours, so "asleep" is said again
MOST = {"topic": 60, "door": 4}  # wake-ups an hour: from signed-in devices, from the sign-in page

keep = {"ssid": "", "password": "", "topic": "", "door": "", "macs": [], "nets": [], "server": "ntfy.sh", "port": 443, "tls": True}
wlan = network.WLAN(network.STA_IF)
led = machine.Pin("LED", machine.Pin.OUT)
key = False          # the PC sees a keyboard that may wake it
online = False       # listening on ntfy.sh
asleep = None        # None until the bridge said hello
heard = 0            # its last hello
told = None          # what was last left there about the PC (asleep: True or False), and when
said = 0
asked = 0            # when that was last tried
tried = 0            # when the keyboard part was last fetched
signalled = False    # a wake-up was asked for since the PC fell asleep
waking = None
notes = {"topic": [], "door": []}
changed = False      # connect again: other Wi-Fi or names
alive = 0


def now():
    return int(time.time())  # nobody sets this clock, but it never goes back


def since(t):
    return now() - t


def load():
    try:
        with open(FILE) as f:
            keep.update(json.load(f))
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


def note(which):
    global signalled, waking
    if waking:
        return
    notes[which] = [t for t in notes[which] if since(t) < 3600]
    if len(notes[which]) >= MOST[which]:
        return
    notes[which].append(now())
    if asleep is not False:
        signalled = True
    waking = asyncio.create_task(wake())


# ----------------------------------------------------------------- ntfy.sh --
async def shut(w):
    try:
        w.close()
        await asyncio.wait_for(w.wait_closed(), 5)  # MicroPython closes it here
    except Exception:
        pass
    gc.collect()


async def call(method, path, body=""):
    tls = None
    if keep["tls"]:
        import ssl

        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        if hasattr(tls, "check_hostname"):
            tls.check_hostname = False
        tls.verify_mode = ssl.CERT_NONE
    r, w = await asyncio.wait_for(asyncio.open_connection(keep["server"], keep["port"], ssl=tls), 15)
    try:
        w.write(("%s %s HTTP/1.0\r\nHost: %s\r\nUser-Agent: wake\r\nContent-Length: %d\r\n\r\n%s" % (method, path, keep["server"], len(body), body)).encode())
        await asyncio.wait_for(w.drain(), 15)
        line = await asyncio.wait_for(r.readline(), 15)
        if b" 200" not in line:
            raise OSError("refused")
        while (await asyncio.wait_for(r.readline(), 15)).strip():
            pass
        return r, w
    except (Exception, asyncio.CancelledError):
        await shut(w)
        raise


async def leave_word():
    # True once it is known there whether the PC sleeps.
    global said, told, asked
    word, asked = asleep, now()
    try:
        r, w = await call("POST", "/%s-s" % keep["topic"], "asleep" if word else "awake")
        await shut(w)
        said, told = now(), word
        return True
    except Exception:
        return False


async def listen():
    global online, changed
    last, last_id, failed = 0, "", 0
    while True:
        w = None
        failed += 1
        try:
            await wifi()
            if not key:
                fetch_keyboard()
            names = [n for n in (keep["topic"], keep["door"]) if n]
            if not names:
                await asyncio.sleep(1)
                continue
            changed = False
            r, w = await call("GET", "/%s/json%s" % (",".join(names), "?since=%d" % last if last else ""))
            opened = 0
            while not changed:
                line = await asyncio.wait_for(r.readline(), 100)  # it says something every 45 seconds
                if not line:
                    break
                try:
                    j = json.loads(line)
                except ValueError:
                    continue
                online, failed = True, 0
                last = max(last, j.get("time", 0))
                if j.get("event") == "open":
                    opened = last
                # Notes from while it was away count too, but not old ones.
                elif j.get("event") == "message" and j.get("id") != last_id:
                    last_id = j.get("id")
                    if j.get("message") == "wake" and j["time"] > opened - 120:
                        note("topic" if j.get("topic") == keep["topic"] else "door")
        except Exception:
            pass
        online = False
        if w:
            await shut(w)
        await asyncio.sleep(0.2 if changed else min(60, 5 + 5 * failed))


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
    global asleep, heard, signalled, changed
    out = {"wake": 1, "ok": True, "wifi": wlan.isconnected(), "key": key, "online": online}
    if j.get("say") == "wifi":
        keep["ssid"], keep["password"] = str(j.get("ssid", "")), str(j.get("password", ""))
        save()
        wlan.disconnect()
        changed = True
    elif j.get("say") == "hello":
        new = {k: j[k] for k in ("topic", "door", "macs", "nets") if k in j}
        if any(keep[k] != v for k, v in new.items()):
            changed = changed or any(keep[k] != new.get(k, keep[k]) for k in ("topic", "door"))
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
            out["online"] = known and online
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
        if online and asleep is not None and since(asked) > 20 and (told != asleep or (asleep and since(said) > AGAIN)):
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
    await asyncio.gather(cable(), tick(), listen())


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
