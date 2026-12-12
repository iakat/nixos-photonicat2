#!/usr/bin/env python3
"""Fibocom FM350-GL data connection over USB (RNDIS + AT commands).

Over USB the FM350-GL (0e8d:7126 / 0e8d:7127) exposes an RNDIS network
interface and a handful of serial ports, one of which takes AT commands.
ModemManager only knows the PCIe flavour (14c3:4d75, mtk_t7xx), so this
brings the USB flavour up the way OpenWrt's atc-fib-fm350_gl does: set the
APN, attach, activate PDP context 1 with AT+CGACT, read the address and DNS
servers with AT+CGPADDR / AT+CGCONTRDP and configure them on the RNDIS
interface (the modem runs no DHCP server for IPv4).

On the Photonicat 2 the slot's power is the "rfkill-usb-wwan" rfkill switch,
so a module that does not show up or stops answering is power-cycled.

Subcommands:
  run            the daemon (what the systemd service runs)
  status         print the state the daemon last wrote
  at CMD...      send AT commands (stop the service first)
  power-cycle    switch the slot off and on again
"""

import argparse
import ipaddress
import json
import os
import select
import shutil
import signal
import subprocess
import sys
import termios
import time
import tty
from collections import deque
from hashlib import sha256

USB_IDS = {("0e8d", "7126"), ("0e8d", "7127")}
# AT port per product, by USB interface number. 7127 (mode 41): interface 6
# (ttyUSB3), seen on a Photonicat 2. 7126 (mode 40): interface 5 (ttyUSB2),
# per the OpenWrt forum. Every other vendor-specific interface is tried
# after these.
AT_IFACE_PREFERENCE = {"7126": [5], "7127": [6]}
RFKILL_NAME = "rfkill-usb-wwan"
STATUS_DIR = "/run/photonicat2-fm350"
STATUS_FILE = STATUS_DIR + "/status.json"
# FCC unlock: SHA-256 prefixes of the OEM ids the modem accepts (from
# ModemManager's data/dispatcher-fcc-unlock/14c3).
FCC_VENDOR_HASHES = ["3df8c719", "4909b5a4"]
FINAL_OK = ("OK",)
FINAL_ERR = ("ERROR", "+CME ERROR", "+CMS ERROR", "NO CARRIER",
             "COMMAND NOT SUPPORT")
# Unsolicited lines that can land in the middle of a command's reply.
URC_PREFIXES = ("+CGEV:", "+CTZV:", "+CTZE:", "+CMTI:", "+EONSNWNAME:",
                "+CIEV:", "+ECSQ:", "+EIND:")

debug = False


def log(*args):
    print(*args, flush=True)


def dbg(*args):
    if debug:
        print("debug:", *args, flush=True)


class ModemGone(Exception):
    pass


class Fatal(Exception):
    """Configuration problem: retrying will not help (bad PIN, no SIM)."""


# --- sysfs ------------------------------------------------------------------

def read(path, default=None):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


def find_usb_device():
    base = "/sys/bus/usb/devices"
    for name in sorted(os.listdir(base)):
        d = os.path.join(base, name)
        ids = (read(d + "/idVendor"), read(d + "/idProduct"))
        if ids in USB_IDS:
            return d
    return None


def usb_interfaces(dev):
    """{interface number: sysfs path} of a USB device."""
    name = os.path.basename(dev)
    out = {}
    for entry in os.listdir(dev):
        if entry.startswith(name + ":"):
            num = read(os.path.join(dev, entry, "bInterfaceNumber"))
            if num is not None:
                out[int(num, 16)] = os.path.join(dev, entry)
    return out


def find_netdev(dev):
    for _, path in sorted(usb_interfaces(dev).items()):
        if os.path.isdir(path + "/net"):
            names = os.listdir(path + "/net")
            if names:
                return names[0]
    return None


def find_ttys(dev):
    """[(interface number, /dev/ttyUSBn)] in the order to probe for AT."""
    product = read(dev + "/idProduct")
    ttys = {}
    for num, path in usb_interfaces(dev).items():
        for entry in os.listdir(path):
            if entry.startswith("ttyUSB"):
                ttys[num] = "/dev/" + entry
    prefer = AT_IFACE_PREFERENCE.get(product, [])
    order = [n for n in prefer if n in ttys]
    order += [n for n in sorted(ttys) if n not in order]
    return [(n, ttys[n]) for n in order]


def find_rfkill():
    base = "/sys/class/rfkill"
    if not os.path.isdir(base):
        return None
    for name in os.listdir(base):
        if read(os.path.join(base, name, "name")) == RFKILL_NAME:
            return os.path.join(base, name)
    return None


def set_rfkill(path, blocked):
    with open(path + "/soft", "w") as f:
        f.write("1" if blocked else "0")


def power_cycle(off_secs=3):
    rf = find_rfkill()
    if rf is None:
        log("cannot power-cycle the modem: no rfkill switch named",
            RFKILL_NAME, "(needs this flake's DTS and rfkill_gpio)")
        return False
    log("power-cycling the 5G slot")
    set_rfkill(rf, True)
    time.sleep(off_secs)
    set_rfkill(rf, False)
    return True


def ensure_powered():
    rf = find_rfkill()
    if rf and read(rf + "/soft") == "1":
        log("5G slot was soft-blocked (rfkill); unblocking it")
        set_rfkill(rf, False)
    if rf and read(rf + "/hard") == "1":
        log("warning: 5G slot is hard-blocked")


def wait_for(fn, timeout, interval=1.0):
    deadline = time.monotonic() + timeout
    while True:
        v = fn()
        if v or time.monotonic() >= deadline:
            return v
        time.sleep(interval)


# --- AT port ----------------------------------------------------------------

class ATPort:
    def __init__(self, path):
        self.path = path
        self.fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        tty.setraw(self.fd)
        attrs = termios.tcgetattr(self.fd)
        attrs[4] = attrs[5] = termios.B115200
        attrs[2] &= ~termios.HUPCL
        termios.tcsetattr(self.fd, termios.TCSANOW, attrs)
        termios.tcflush(self.fd, termios.TCIOFLUSH)
        self.buf = b""
        self.lines = deque()
        self.urcs = []

    def close(self):
        try:
            os.close(self.fd)
        except OSError:
            pass

    def _fill(self, timeout):
        """Wait up to timeout seconds for data; queue the complete lines."""
        r, _, _ = select.select([self.fd], [], [], timeout)
        if not r:
            return False
        try:
            data = os.read(self.fd, 4096)
        except BlockingIOError:
            return False
        except OSError as e:
            raise ModemGone(f"{self.path}: {e}")
        if not data:
            raise ModemGone(f"{self.path}: EOF")
        self.buf += data
        *lines, self.buf = self.buf.replace(b"\r", b"\n").split(b"\n")
        for raw in lines:
            line = raw.decode("utf-8", "replace").strip()
            if line:
                dbg("<", line)
                self.lines.append(line)
        return True

    def wait(self, timeout):
        """Sleep until the modem says something (or timeout)."""
        self._fill(timeout)

    def drain(self):
        """Unsolicited result codes received so far."""
        while self._fill(0):
            pass
        urcs = self.urcs + list(self.lines)
        self.urcs, self.lines = [], deque()
        return urcs

    def cmd(self, command, timeout=10.0):
        """Run one AT command: (ok, response lines, final result line)."""
        self.urcs = self.drain()
        dbg(">", command)
        try:
            os.write(self.fd, command.encode() + b"\r")
        except OSError as e:
            raise ModemGone(f"{self.path}: {e}")
        lines = []
        deadline = time.monotonic() + timeout
        while True:
            while self.lines:
                line = self.lines.popleft()
                if line == command:  # echo
                    continue
                if line in FINAL_OK:
                    return True, lines, line
                if line.startswith(FINAL_ERR):
                    return False, lines, line
                if line.startswith(URC_PREFIXES):
                    self.urcs.append(line)
                    continue
                lines.append(line)
            left = deadline - time.monotonic()
            if left <= 0:
                return False, lines, "TIMEOUT"
            self._fill(left)

    def query(self, command, prefix, timeout=10.0):
        """Values of the lines starting with prefix ("+CGACT:")."""
        ok, lines, final = self.cmd(command, timeout)
        if not ok:
            return None, final
        vals = [ln[len(prefix):].strip() for ln in lines
                if ln.startswith(prefix)]
        return vals, final


def probe_at(dev, wanted=None, timeout=60):
    """Find the serial port answering AT. Returns an open ATPort."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if not os.path.isdir(dev):
            raise ModemGone("modem left the USB bus")
        candidates = ([(None, wanted)] if wanted else find_ttys(dev))
        for num, path in candidates:
            try:
                port = ATPort(path)
            except OSError as e:
                dbg(f"{path}: {e}")
                continue
            try:
                ok, _, _ = port.cmd("AT", timeout=1.5)
                if ok:
                    log(f"AT port: {path}"
                        + (f" (USB interface {num})" if num is not None
                           else ""))
                    return port
            except ModemGone:
                pass
            port.close()
        time.sleep(2)
    return None


# --- parsing ----------------------------------------------------------------

def fields(value):
    return [f.strip().strip('"') for f in value.split(",")]


def parse_ip(s):
    """IPv4/IPv6 from a modem string; IPv6 may be 16 dotted decimals."""
    if not s:
        return None
    parts = s.split(".")
    try:
        if len(parts) == 16:
            return ipaddress.IPv6Address(bytes(int(p) for p in parts))
        if len(parts) == 8:  # address.mask
            return ipaddress.IPv4Address(".".join(parts[:4]))
        if len(parts) == 32:
            return ipaddress.IPv6Address(bytes(int(p) for p in parts[:16]))
        addr = ipaddress.ip_address(s)
    except ValueError:
        return None
    if addr.is_unspecified:
        return None
    return addr


def v4_subnet(addr):
    """Smallest aligned subnet in which addr is a host, and a gateway in it.

    The RNDIS link has no real subnet; the modem answers ARP for anything.
    Same choice as OpenWrt's atc-fib-fm350_gl.
    """
    a = int(addr)
    for prefix in range(30, 7, -1):
        size = 1 << (32 - prefix)
        host = a % size
        if host not in (0, size - 1):
            gw = a - host + (2 if host == 1 else 1)
            return prefix, ipaddress.IPv4Address(gw)
    raise ValueError(f"no subnet for {addr}")


def reg_state(port):
    """(registered, technology) from CEREG / C5GREG / CGREG."""
    names = {"+C5GREG:": "5G", "+CEREG:": "LTE", "+CGREG:": "3G"}
    for command, prefix in (("AT+C5GREG?", "+C5GREG:"),
                            ("AT+CEREG?", "+CEREG:"),
                            ("AT+CGREG?", "+CGREG:")):
        vals, _ = port.query(command, prefix, timeout=5)
        for v in vals or []:
            f = fields(v)
            if len(f) >= 2 and f[1] in ("1", "5"):
                return True, names[prefix] + (" roaming" if f[1] == "5"
                                              else "")
    return False, None


# --- the connection ---------------------------------------------------------

class Connection:
    def __init__(self, args):
        self.args = args
        self.dev = None
        self.port = None
        self.ifname = None
        self.v4 = None
        self.dns = []
        self.configured = False
        self.status = {}

    # status file

    def save_status(self, **kv):
        self.status.update(kv, updated=time.strftime("%Y-%m-%dT%H:%M:%S%z"))
        try:
            os.makedirs(STATUS_DIR, exist_ok=True)
            tmp = STATUS_FILE + ".tmp"
            with open(tmp, "w") as f:
                json.dump(self.status, f, indent=2, default=str)
            os.replace(tmp, STATUS_FILE)
        except OSError as e:
            dbg("status:", e)

    # bring-up

    def attach_usb(self):
        ensure_powered()
        self.save_status(state="waiting for modem")
        dev = wait_for(find_usb_device, self.args.usb_timeout)
        if not dev:
            log(f"no FM350-GL on USB after {self.args.usb_timeout}s")
            if power_cycle():
                dev = wait_for(find_usb_device, self.args.usb_timeout)
        if not dev:
            raise ModemGone("no FM350-GL (0e8d:7126/7127) on USB; is the "
                            "module in USB mode? see `lsusb`, `lspci`")
        self.dev = dev
        log(f"modem: {os.path.basename(dev)} "
            f"{read(dev + '/idVendor')}:{read(dev + '/idProduct')} "
            f"({read(dev + '/product', '?')}, {read(dev + '/speed', '?')} "
            "Mbit/s)")
        self.ifname = wait_for(lambda: find_netdev(dev), 30)
        if not self.ifname:
            raise ModemGone("the modem has no RNDIS network interface; "
                            "is rndis_host loaded?")
        log(f"network interface: {self.ifname}")
        self.port = probe_at(dev, self.args.at_port, self.args.at_timeout)
        if not self.port:
            power_cycle()
            raise ModemGone("no serial port answers AT")

    def at(self, command, timeout=10.0, must=False):
        ok, lines, final = self.port.cmd(command, timeout)
        if not ok:
            msg = f"{command}: {final}"
            if must:
                raise ModemGone(msg)
            log(msg)
        return ok, lines

    def init_modem(self):
        p = self.port
        self.at("ATE0")
        self.at("AT+CMEE=2")
        _, lines = self.at("ATI")
        info = {}
        for ln in lines:
            if ":" in ln:
                k, v = ln.split(":", 1)
                info[k.strip()] = v.strip()
        model = info.get("Model", "?")
        log(f"{info.get('Manufacturer', '?')} {model}, "
            f"firmware {info.get('Revision', '?')}")
        if "FM350" not in model:
            log("warning: this is written for the FM350-GL")
        mode, _ = p.query("AT+GTUSBMODE?", "+GTUSBMODE:", timeout=3)
        self.save_status(model=model, firmware=info.get("Revision"),
                         usb_mode=(mode or [None])[0])

        self.unlock_sim()

        self.at("AT+CFUN=4", timeout=30)
        pdp = self.args.pdp_type
        apn = self.args.apn
        auth = {"none": 0, "pap": 1, "chap": 2}[self.args.auth]
        user = self.args.username or ""
        password = ""
        if self.args.password_file:
            with open(self.args.password_file) as f:
                password = f.read().strip()
        if apn:
            # Initial attach APN (EIAAPN) and PDP context 1. Without an APN
            # whatever the modem has stored (or the network's default) is
            # used.
            self.at(f'AT+EIAAPN="{apn}",0,"{pdp}","{pdp}",{auth},'
                    f'"{user}","{password}"')
            self.at(f'AT+CGDCONT=1,"{pdp}","{apn}"')
            if auth:
                self.at(f'AT+CGAUTH=1,{auth},"{user}","{password}"')
        for command in self.args.extra_at:
            ok, lines = self.at(command, timeout=30)
            log(f"{command}: {'OK' if ok else 'failed'} {' '.join(lines)}")
        self.radio_on()

    def unlock_sim(self):
        vals, final = self.port.query("AT+CPIN?", "+CPIN:", timeout=10)
        if vals is None:
            # "SIM busy" for a few seconds after power-up
            for _ in range(10):
                time.sleep(2)
                vals, final = self.port.query("AT+CPIN?", "+CPIN:")
                if vals is not None:
                    break
        if vals is None:
            self.save_status(state="SIM error", sim=final)
            raise Fatal(f"SIM: {final} (is a SIM card inserted?)")
        state = vals[0] if vals else "?"
        if state == "READY":
            log("SIM ready")
            return
        if state == "SIM PIN" and self.args.pin_file:
            with open(self.args.pin_file) as f:
                pin = f.read().strip()
            ok, _, final = self.port.cmd(f'AT+CPIN="{pin}"')
            if not ok:
                self.save_status(state="SIM PIN rejected")
                raise Fatal(f"SIM PIN rejected: {final}; not retrying, "
                            "so the SIM does not lock up (PUK)")
            log("SIM PIN accepted")
            time.sleep(3)
            return
        self.save_status(state=f"SIM: {state}")
        raise Fatal(f"SIM needs {state}" + (
            "; set hardware.photonicat2.fm350.pinFile"
            if state == "SIM PIN" else ""))

    def radio_on(self):
        ok, _ = self.at("AT+CFUN=1", timeout=30)
        vals, _ = self.port.query("AT+CFUN?", "+CFUN:")
        if ok and vals and fields(vals[0])[0] == "1":
            return
        log("the modem refused to switch its radio on; trying FCC unlock")
        if self.fcc_unlock():
            self.at("AT+CFUN=1", timeout=30, must=True)
        else:
            raise ModemGone("radio stays off (AT+CFUN=1 failed)")

    def fcc_unlock(self):
        for vendor_hash in FCC_VENDOR_HASHES:
            vals, final = self.port.query("AT+GTFCCLOCKGEN",
                                          "+GTFCCLOCKGEN:")
            if not vals:
                log(f"AT+GTFCCLOCKGEN: {final}")
                return False
            try:
                challenge = int(vals[0].split()[0].strip('"'), 0)
            except ValueError:
                log(f"unexpected FCC challenge {vals[0]!r}")
                return False
            digest = sha256(bytes.fromhex(f"{challenge:08x}{vendor_hash}"))
            response = int(digest.hexdigest()[:8], 16)
            vals, final = self.port.query(f"AT+GTFCCLOCKVER={response}",
                                          "+GTFCCLOCKVER:")
            if vals and vals[0].strip() == "1":
                log(f"FCC unlock succeeded (vendor hash {vendor_hash})")
                return True
        log("FCC unlock failed")
        return False

    def wait_registered(self):
        self.save_status(state="registering")
        deadline = time.monotonic() + self.args.register_timeout
        while time.monotonic() < deadline:
            registered, tech = reg_state(self.port)
            if registered:
                self.port.cmd("AT+COPS=3,0")
                vals, _ = self.port.query("AT+COPS?", "+COPS:")
                f = fields(vals[0]) if vals else []
                operator = f[2] if len(f) > 2 else "?"
                log(f"registered: {operator} ({tech})")
                self.save_status(operator=operator, technology=tech)
                return
            time.sleep(3)
        raise ModemGone(f"not registered after "
                        f"{self.args.register_timeout}s; check the antennas,"
                        " the SIM and the APN")

    def context_active(self):
        vals, _ = self.port.query("AT+CGACT?", "+CGACT:")
        for v in vals or []:
            f = fields(v)
            if f[:2] == ["1", "1"]:
                return True
        return False

    def activate(self):
        self.save_status(state="connecting")
        for attempt in range(1, 6):
            if self.context_active():
                break
            ok, _, final = self.port.cmd("AT+CGACT=1,1", timeout=60)
            if ok:
                break
            # +CME ERROR: 5847 right after a detach clears on a retry.
            log(f"AT+CGACT=1,1 (attempt {attempt}): {final}")
            time.sleep(3 * attempt)
        else:
            raise ModemGone("could not activate the data session; "
                            "check the APN")

    def read_addresses(self):
        vals, _ = self.port.query("AT+CGPADDR=1", "+CGPADDR:")
        v4 = v6 = None
        for v in vals or []:
            for s in fields(v)[1:]:
                ip = parse_ip(s)
                if isinstance(ip, ipaddress.IPv4Address):
                    v4 = ip
                elif isinstance(ip, ipaddress.IPv6Address):
                    v6 = ip
        dns = []
        vals, _ = self.port.query("AT+CGCONTRDP=1", "+CGCONTRDP:")
        for v in vals or []:
            f = fields(v)
            for s in f[5:7]:
                ip = parse_ip(s)
                if ip and ip not in dns:
                    dns.append(ip)
        if v4 is None and v6 is None:
            raise ModemGone("data session has no address")
        return v4, v6, dns

    # host side

    def ip(self, *argv, check=True):
        cmd = ["ip", *argv]
        dbg("$", " ".join(cmd))
        r = subprocess.run(cmd, capture_output=True, text=True)
        if check and r.returncode:
            log(f"{' '.join(cmd)}: {r.stderr.strip()}")
        return r.returncode == 0

    def rename_link(self):
        want = self.args.interface
        if not want or self.ifname == want:
            return
        self.ip("link", "set", "dev", self.ifname, "down")
        if self.ip("link", "set", "dev", self.ifname, "name", want):
            log(f"renamed {self.ifname} to {want}")
            self.ifname = want

    def configure(self, v4, v6, dns):
        ifn = self.ifname
        sysctl = f"/proc/sys/net/ipv6/conf/{ifn}"
        for key, value in (("accept_ra", "2"), ("autoconf", "1"),
                           ("disable_ipv6", "0")):
            try:
                with open(f"{sysctl}/{key}", "w") as f:
                    f.write(value)
            except OSError:
                pass
        if self.args.mtu:
            self.ip("link", "set", "dev", ifn, "mtu", str(self.args.mtu))
        self.ip("link", "set", "dev", ifn, "up")
        self.ip("-4", "addr", "flush", "dev", ifn, check=False)
        gw = None
        if v4:
            prefix, gw = v4_subnet(v4)
            self.ip("addr", "add", f"{v4}/{prefix}", "dev", ifn)
            if self.args.default_route:
                self.ip("route", "replace", "default", "via", str(gw),
                        "dev", ifn, "metric", str(self.args.metric))
        if dns and self.args.dns:
            self.set_dns(dns)
        self.v4, self.dns, self.configured = v4, dns, True
        log(f"connected: {ifn} {v4 or '-'} gw {gw or '-'} "
            f"ipv6 {v6 or '-'} dns {' '.join(map(str, dns)) or '-'}")
        self.save_status(state="connected", interface=ifn, ipv4=v4,
                         gateway=gw, ipv6=v6, dns=dns)

    def set_dns(self, dns):
        ifn = self.ifname
        servers = [str(d) for d in dns]
        if os.path.exists("/run/systemd/resolve/io.systemd.Resolve") \
                and shutil.which("resolvectl"):
            subprocess.run(["resolvectl", "dns", ifn, *servers])
            if self.args.default_route:
                subprocess.run(["resolvectl", "domain", ifn, "~."])
        elif shutil.which("resolvconf"):
            text = "".join(f"nameserver {s}\n" for s in servers)
            subprocess.run(["resolvconf", "-a", f"{ifn}.fm350"],
                           input=text, text=True)
        else:
            log("no resolvectl/resolvconf; DNS servers not installed:",
                *servers)

    def deconfigure(self):
        if not self.configured or not self.ifname:
            return
        self.configured = False
        ifn = self.ifname
        if os.path.exists(f"/sys/class/net/{ifn}"):
            self.ip("-4", "addr", "flush", "dev", ifn, check=False)
            self.ip("route", "flush", "dev", ifn, check=False)
        if self.args.dns:
            if shutil.which("resolvectl") and os.path.exists(
                    "/run/systemd/resolve/io.systemd.Resolve"):
                subprocess.run(["resolvectl", "revert", ifn],
                               capture_output=True)
            elif shutil.which("resolvconf"):
                subprocess.run(["resolvconf", "-d", f"{ifn}.fm350"],
                               capture_output=True)

    def update_signal(self):
        p = self.port
        vals, _ = p.query("AT+CSQ", "+CSQ:", timeout=5)
        if vals:
            rssi = fields(vals[0])[0]
            if rssi.isdigit() and int(rssi) != 99:
                self.status["rssi_dbm"] = -113 + 2 * int(rssi)
        registered, tech = reg_state(p)
        self.status["technology"] = tech
        self.save_status()
        return registered

    # main loop

    def run(self):
        self.attach_usb()
        self.init_modem()
        self.rename_link()
        while True:
            self.wait_registered()
            self.activate()
            self.configure(*self.read_addresses())
            self.monitor()
            self.deconfigure()
            log("reconnecting")

    def monitor(self):
        """Returns when the data session is gone; raises if the modem is."""
        last_check = last_signal = time.monotonic()
        while True:
            if not os.path.isdir(self.dev):
                raise ModemGone("modem left the USB bus")
            if not os.path.exists(f"/sys/class/net/{self.ifname}"):
                raise ModemGone(f"{self.ifname} disappeared")
            urcs = self.port.drain()
            for u in urcs:
                dbg("urc", u)
                if u.startswith("+CGEV:") and "DEACT" in u:
                    log(f"network event: {u}")
                    return
            self.port.wait(5)
            now = time.monotonic()
            if now - last_check >= 30:
                last_check = now
                if not self.context_active():
                    log("data session dropped")
                    return
                v4, _, _ = self.read_addresses()
                if v4 != self.v4:
                    log(f"address changed: {self.v4} -> {v4}")
                    return
            if now - last_signal >= 60:
                last_signal = now
                self.update_signal()

    def stop(self):
        self.deconfigure()
        if self.port:
            try:
                self.port.cmd("AT+CGACT=0,1", timeout=5)
            except ModemGone:
                pass
            self.port.close()
        self.save_status(state="stopped")


# --- entry points -----------------------------------------------------------

def cmd_run(args):
    conn = Connection(args)

    def on_term(signum, _frame):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, on_term)
    try:
        conn.run()
    except Fatal as e:
        log(f"error: {e}")
        conn.stop()
        # systemd: RestartPreventExitStatus=3
        sys.exit(3)
    except ModemGone as e:
        log(f"error: {e}")
        conn.save_status(state=f"error: {e}")
        conn.stop()
        sys.exit(1)
    except SystemExit:
        conn.stop()
        raise


def cmd_status(_args):
    try:
        with open(STATUS_FILE) as f:
            print(f.read())
    except OSError:
        print("no status; is photonicat2-fm350.service running?")
        return 1
    return 0


def cmd_at(args):
    dev = find_usb_device()
    if not dev:
        print("no FM350-GL on USB", file=sys.stderr)
        return 1
    port = probe_at(dev, args.at_port, timeout=10)
    if not port:
        print("no serial port answers AT", file=sys.stderr)
        return 1
    rc = 0
    for command in args.commands:
        ok, lines, final = port.cmd(command, timeout=args.timeout)
        print(f"> {command}")
        for ln in lines:
            print(ln)
        print(final)
        rc |= not ok
    port.close()
    return rc


def main():
    global debug
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--debug", action="store_true",
                    help="log every AT command and response")
    sub = ap.add_subparsers(dest="cmd", required=True)

    run = sub.add_parser("run", help="run the connection daemon")
    run.add_argument("--apn", default="")
    run.add_argument("--pdp-type", default="IPV4V6",
                     choices=["IP", "IPV6", "IPV4V6"])
    run.add_argument("--auth", default="none",
                     choices=["none", "pap", "chap"])
    run.add_argument("--username")
    run.add_argument("--password-file")
    run.add_argument("--pin-file")
    run.add_argument("--interface", help="rename the RNDIS interface")
    run.add_argument("--metric", type=int, default=700)
    run.add_argument("--mtu", type=int)
    run.add_argument("--no-default-route", dest="default_route",
                     action="store_false")
    run.add_argument("--no-dns", dest="dns", action="store_false")
    run.add_argument("--at-port", help="e.g. /dev/ttyUSB4; default: probe")
    run.add_argument("--extra-at", action="append", default=[],
                     help="AT command to run before the radio goes on")
    run.add_argument("--usb-timeout", type=int, default=60)
    run.add_argument("--at-timeout", type=int, default=90)
    run.add_argument("--register-timeout", type=int, default=300)
    run.set_defaults(func=cmd_run)

    st = sub.add_parser("status", help="show the daemon's state")
    st.set_defaults(func=cmd_status)

    at = sub.add_parser("at", help="send AT commands (stop the service "
                        "first: two readers on one port lose replies)")
    at.add_argument("--at-port")
    at.add_argument("--timeout", type=float, default=10)
    at.add_argument("commands", nargs="+", metavar="CMD")
    at.set_defaults(func=cmd_at)

    pc = sub.add_parser("power-cycle", help="switch the 5G slot off and on")
    pc.set_defaults(func=lambda _a: 0 if power_cycle() else 1)

    args = ap.parse_args()
    debug = args.debug
    sys.exit(args.func(args) or 0)


if __name__ == "__main__":
    main()
