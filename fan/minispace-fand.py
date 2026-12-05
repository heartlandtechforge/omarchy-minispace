#!/usr/bin/env python3
"""MiniSpace fan daemon: Minisforum V3 fan RPM and EC fan/thermal mode.

The V3's fan is not exposed through Linux hwmon or described in ACPI.
Minisforum Space (the Windows app) talks to it through WinRing0 using a
vendor EC channel on I/O ports 0x6C (command/status) and 0x68 (data):
write a command byte to 0x6C, an argument to 0x68, and (for reads) wait
for OBF and read the result from 0x68. Traced from minisforum.dll:

  getFanSpeed()     cmd 0xD5 arg 0x18 / 0x19 -> RPM low / high byte
  getThermalMode()  cmd 0xDE arg 0x04        -> 0xB0 / 0xB1 / 0xB2
  setThermalMode(n) cmd 0xDE arg n           (1 power saving, 2 balanced,
                                              3 performance)

The app's own V3 table rates the modes at 2800 / 3800 / 4200 RPM max fan,
but Performance measured ~6800 RPM at 90C under sustained load.
There is no fixed-duty "100%" command; Performance is the most aggressive
curve the firmware offers.

Port I/O needs root, so this runs as a systemd service and is the only
process that talks to the EC. It publishes, for the unprivileged widget:

  /run/minispace/fan_rpm        current RPM
  /run/minispace/ec_mode        current EC mode (1-3)
  /run/minispace/battery_temp   battery temperature, C

Battery temperature lives in the standard ACPI EC (ports 0x62/0x66, which
the kernel's EC driver owns), at the DSDT's TMPL/TMPH battery field
(offset 0x7A, little-endian, tenths of a kelvin). It is read through the
ec_sys debugfs file, which goes through the kernel driver and its lock,
so it never collides with the kernel's own EC traffic. ec_sys is loaded
read-only (write_support=0) by the setup script.

The daemon also accepts mode changes through /run/minispace/fan_request, a file owned
by the one user named in /etc/minispace/fand.conf. Its content must be
exactly "1", "2" or "3"; anything else is ignored. The daemon truncates it
after acting on it.
"""
import os
import sys
import time

CMD_PORT, DATA_PORT = 0x6C, 0x68
IBF, OBF = 0x02, 0x01
FAN_CMD, RPM_LO, RPM_HI = 0xD5, 0x18, 0x19
MODE_CMD, MODE_QUERY = 0xDE, 0x04
MODE_FROM_RAW = {0xB0: 1, 0xB1: 2, 0xB2: 3}
INTERVAL = 1.0

RUN_DIR = "/run/minispace"
RPM_FILE = os.path.join(RUN_DIR, "fan_rpm")
MODE_FILE = os.path.join(RUN_DIR, "ec_mode")
REQUEST_FILE = os.path.join(RUN_DIR, "fan_request")
BATTERY_FILE = os.path.join(RUN_DIR, "battery_temp")
CONF_FILE = "/etc/minispace/fand.conf"

EC_SYS_IO = "/sys/kernel/debug/ec/ec0/io"
BATTERY_TEMP_OFFSET = 0x7A  # DSDT ERAM field TMPL (TMPH at 0x7B)

# Only the board this protocol was traced on. Other Minisforum models may
# use a different EC layout, and sending unknown EC commands is not safe.
#
# Deliberately excludes the V3SE: it looks like a trim of the same tablet
# (same vendor string, same "V3" naming family) but is actually a different
# platform - older CPU generation (Ryzen 7 7735U "Rembrandt" vs. this
# board's 8840U "Hawk Point") and a different, lower-spec display panel
# (60Hz 1920x1200 vs. 165Hz 2560x1600). Both are strong signals its EC
# firmware differs too, and there is no V3SE to verify that on. If you own
# one and want to help, see Portability in the README.
SUPPORTED = {("Micro Computer (HK) Tech Limited", "V3")}


def log(msg):
    print(f"minispace-fand: {msg}", file=sys.stderr, flush=True)


def dmi(field):
    try:
        with open(f"/sys/class/dmi/id/{field}") as f:
            return f.read().strip()
    except OSError:
        return ""


def owner_uid():
    try:
        with open(CONF_FILE) as f:
            for line in f:
                key, _, value = line.strip().partition("=")
                if key == "uid" and value.isdigit():
                    return int(value)
    except OSError:
        pass
    return None


class EC:
    def __init__(self):
        self.fd = os.open("/dev/port", os.O_RDWR)

    def inb(self, port):
        os.lseek(self.fd, port, os.SEEK_SET)
        return os.read(self.fd, 1)[0]

    def outb(self, port, value):
        os.lseek(self.fd, port, os.SEEK_SET)
        os.write(self.fd, bytes([value]))

    def _wait(self, cond, tries=10):
        for _ in range(tries):
            if cond(self.inb(CMD_PORT)):
                return True
            time.sleep(0.015)
        return False

    def send(self, cmd, arg):
        if self.inb(CMD_PORT) & OBF:  # drain a stale byte
            self.inb(DATA_PORT)
        if not self._wait(lambda s: not s & IBF):
            raise TimeoutError("EC busy before command")
        self.outb(CMD_PORT, cmd)
        if not self._wait(lambda s: not s & IBF):
            raise TimeoutError("EC busy before argument")
        self.outb(DATA_PORT, arg)

    def query(self, cmd, arg):
        self.send(cmd, arg)
        if not self._wait(lambda s: s & OBF):
            raise TimeoutError("EC returned no data")
        return self.inb(DATA_PORT)

    def rpm(self):
        return self.query(FAN_CMD, RPM_LO) | self.query(FAN_CMD, RPM_HI) << 8

    def mode(self):
        return MODE_FROM_RAW.get(self.query(MODE_CMD, MODE_QUERY))

    def set_mode(self, mode):
        if mode not in (1, 2, 3):
            raise ValueError(mode)
        self.send(MODE_CMD, mode)


def publish(path, text):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        f.write(text + "\n")
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)


def battery_temp_c():
    """Battery temperature in C via ec_sys, or None if unavailable/implausible."""
    try:
        fd = os.open(EC_SYS_IO, os.O_RDONLY)
    except OSError:
        return None
    try:
        raw = os.pread(fd, 2, BATTERY_TEMP_OFFSET)
    except OSError:
        return None
    finally:
        os.close(fd)
    if len(raw) != 2:
        return None
    celsius = (raw[0] | raw[1] << 8) / 10.0 - 273.15
    return celsius if 0.0 <= celsius <= 80.0 else None


def prepare_request_file(uid):
    """Create the request file owned by the configured user, never following
    a symlink someone may have planted."""
    try:
        st = os.lstat(REQUEST_FILE)
        if not os.path.isfile(REQUEST_FILE) or os.path.islink(REQUEST_FILE) or st.st_uid != uid:
            os.unlink(REQUEST_FILE)
            raise FileNotFoundError
    except FileNotFoundError:
        fd = os.open(REQUEST_FILE, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            # chmod while root still owns it: after the chown, the sandboxed
            # service (no CAP_FOWNER) can no longer change its mode.
            os.fchmod(fd, 0o600)
            os.fchown(fd, uid, -1)
        finally:
            os.close(fd)


def take_request():
    """Return a requested mode (1-3) and clear the request, or None."""
    try:
        fd = os.open(REQUEST_FILE, os.O_RDWR | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        raw = os.read(fd, 8).strip()
        if not raw:
            return None
        os.ftruncate(fd, 0)
    finally:
        os.close(fd)
    if raw in (b"1", b"2", b"3"):
        return int(raw)
    log(f"ignored invalid request {raw[:8]!r}")
    return None


def main():
    board = (dmi("sys_vendor"), dmi("product_name"))
    if board not in SUPPORTED:
        vendor, product = board
        if vendor == "Micro Computer (HK) Tech Limited" and "V3" in product:
            log(f"board {board!r} looks like a V3 variant (V3SE?), but its EC "
                f"is unverified - different CPU/display from the V3 this "
                f"protocol was traced on, so refusing rather than guess at EC "
                f"commands (see README Portability). exiting")
        else:
            log(f"unsupported board {board!r}, exiting")
        return 0  # clean exit so systemd does not restart-loop

    os.makedirs(RUN_DIR, mode=0o755, exist_ok=True)
    uid = owner_uid()
    if uid is None:
        log(f"no uid in {CONF_FILE}; fan mode requests disabled")
    else:
        try:
            prepare_request_file(uid)
        except OSError as e:
            # Keep publishing RPM even if mode requests can't be set up.
            log(f"fan mode requests disabled: {e}")
            uid = None

    ec = EC()
    failures = 0
    battery_warned = False
    while True:
        # Battery temperature is independent of the vendor EC channel, so a
        # failure here never blanks the fan readings (and vice versa).
        bt = battery_temp_c()
        try:
            publish(BATTERY_FILE, f"{bt:.1f}" if bt is not None else "")
        except OSError:
            pass
        if bt is None and not battery_warned:
            log(f"battery temperature unavailable (is ec_sys loaded? {EC_SYS_IO})")
            battery_warned = True

        try:
            if uid is not None:
                want = take_request()
                if want is not None:
                    ec.set_mode(want)
                    log(f"EC fan mode set to {want}")
                    time.sleep(0.2)
            value = ec.rpm()
            mode = ec.mode()
            # 0xFFFF / absurd values mean a bad read, not a real speed.
            publish(RPM_FILE, str(value) if value < 20000 else "")
            publish(MODE_FILE, str(mode) if mode else "")
            failures = 0
        except (OSError, TimeoutError) as e:
            failures += 1
            publish(RPM_FILE, "")
            if failures in (1, 30):
                log(f"EC access failed: {e}")
        time.sleep(INTERVAL)


if __name__ == "__main__":
    sys.exit(main())
