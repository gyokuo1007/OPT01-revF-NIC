#!/usr/bin/env python3
# nic_watch.py -- read the FPGA NIC's status words over UDP 7001 every 0.5 s (Ubuntu side).
# Usage:  python3 nic_watch.py [interface] | tee ~/nic_watch.log      (default interface: enp11s0)
# Stop with Ctrl+C.  Prints one line per sample.
import socket, struct, subprocess, sys, time

IFACE = sys.argv[1] if len(sys.argv) > 1 else "enp11s0"
STATION = ("192.168.2.250", 7001)

def local_ip(iface):
    out = subprocess.run(["ip", "-4", "-o", "addr", "show", iface], capture_output=True, text=True).stdout
    for tok in out.split():
        if "/" in tok and tok[0].isdigit():
            return tok.split("/")[0]
    raise SystemExit("no IPv4 address on " + iface)

def status(src):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind((src, 0))
    s.settimeout(1.0)
    try:
        s.sendto(b"?", STATION)
        r, _ = s.recvfrom(2048)
    except OSError:
        return None
    finally:
        s.close()
    if len(r) < 258 or r[0:2] != b"ST":
        return None
    return struct.unpack(">64I", r[2:258])

def bits(v, hi, lo):
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)

def ring(v):   # e1000_txring dbg: {state[31:28], err[27], in_pkt[26], tso_seen[25], 0, descs[23:16], tdh[15:0]}
    return "st%d%s%s tdh=%d n=%d" % (bits(v, 31, 28), " ERR" if bits(v, 27, 27) else "",
                                      " inpkt" if bits(v, 26, 26) else "", bits(v, 15, 0), bits(v, 23, 16))

src = local_ip(IFACE)
print("# source %s on %s; columns: time | tx0 | tx1 | irq(level, msi sent) | raw words 16,20,21,22,23,24" % (src, IFACE))
while True:
    w = status(src)
    t = time.strftime("%H:%M:%S")
    if w is None:
        print("%s no answer" % t, flush=True)
    else:
        irq = w[17]
        print("%s | tx0 %-24s | tx1 %-24s | irq lvl=%d msi=%d | %08x %08x %08x %08x %08x %08x" % (
            t, ring(w[18]), ring(w[19]), bits(irq, 29, 29), bits(irq, 15, 0),
            w[16], w[20], w[21], w[22], w[23], w[24]), flush=True)
    time.sleep(0.5)
