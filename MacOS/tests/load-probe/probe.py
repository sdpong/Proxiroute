#!/usr/bin/env python3
"""A load probe for the DNS path of the system extension.

It asks the machine a fixed number of times, at a fixed rate, and writes down
what every question got and how long it took.

Why not dig: the rate is the thing that is measured here. Two hundred
questions one after the other would measure how fast one question can be
answered, not what happens when the machine is asked all at once. This probe
sends the next question every --gap seconds whether the one before it has
come back or not, so the load is the same in both windows.

The question goes to the machine itself (the address of en0) and the
extension of the dns proxy is the one that answers it. The name of the
question is in the pool file with its kind: fake (nobody owns it) or real.

The output is a table with one line per question:

    index  kind  name  rcode  answers  ms  sent_at  back_at  bytes

    rcode  the code of the answer: NOERROR 0, SERVFAIL 2, NXDOMAIN 3,
            and the two that are not answers at all: 254 the answer did
            not come in time, 253 the question could not be sent.
"""
import argparse
import socket
import sys
import threading
import time

RCODE = {0: "NOERROR", 1: "FORMERR", 2: "SERVFAIL", 3: "NXDOMAIN",
         4: "NOTIMP", 5: "REFUSED", 253: "NOTSENT", 254: "NOTIME", 255: "SHORT"}


def qname(name):
    out = b""
    for part in name.split("."):
        raw = part.encode()
        out += bytes([len(raw)]) + raw
    return out + b"\x00"


def build(qid, name):
    head = qid.to_bytes(2, "big") + b"\x01\x00" + b"\x00\x01\x00\x00\x00\x00\x00\x00"
    return head + qname(name) + b"\x00\x01\x00\x01"


def ask(index, kind, name, ip, port, timeout, shared):
    t0 = time.time()
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(timeout)
    rc, an, size = 253, 0, 0
    try:
        sock.sendto(build((index * 7919 + 0x1234) & 0xFFFF, name), (ip, port))
        data, _ = sock.recvfrom(4096)
        size = len(data)
        if len(data) >= 8:
            rc = int.from_bytes(data[2:4], "big") & 0x0F
            an = int.from_bytes(data[6:8], "big")
        else:
            rc = 255
    except socket.timeout:
        rc = 254
    except OSError:
        rc = 253
    finally:
        sock.close()
    t1 = time.time()
    with shared["lock"]:
        shared["rows"][index] = {
            "index": index, "kind": kind, "name": name, "rcode": rc,
            "answers": an, "ms": (t1 - t0) * 1000.0,
            "sent": (t0 - shared["t0"]) * 1000.0,
            "back": (t1 - shared["t0"]) * 1000.0,
            "bytes": size,
        }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ip", required=True)
    ap.add_argument("--pool", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--gap", type=float, default=0.15)
    ap.add_argument("--timeout", type=float, default=20.0)
    ap.add_argument("--port", type=int, default=53)
    args = ap.parse_args()

    items = []
    with open(args.pool, errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            kind, _, name = line.partition("\t")
            items.append((kind, name))
    if not items:
        print("!!! the pool is empty")
        return 1

    shared = {"lock": threading.Lock(), "rows": [None] * len(items),
              "t0": time.time()}
    threads = []
    for index, (kind, name) in enumerate(items):
        target = shared["t0"] + index * args.gap
        now = time.time()
        if target > now:
            time.sleep(target - now)
        th = threading.Thread(target=ask, args=(index, kind, name, args.ip,
                                                args.port, args.timeout, shared))
        th.daemon = True
        th.start()
        threads.append(th)
    for th in threads:
        th.join()

    rows = shared["rows"]
    with open(args.out, "w") as handle:
        handle.write("index\tkind\tname\trcode\tstatus\tanswers\tms\tsent\tback\tbytes\n")
        for row in rows:
            handle.write("%d\t%s\t%s\t%d\t%s\t%d\t%.1f\t%.1f\t%.1f\t%d\n" % (
                row["index"], row["kind"], row["name"], row["rcode"],
                RCODE.get(row["rcode"], "?"), row["answers"], row["ms"],
                row["sent"], row["back"], row["bytes"]))

    times = sorted(r["ms"] for r in rows)
    answered = [r for r in rows if r["rcode"] in (0, 2, 3, 5)]
    good = [r for r in rows if r["rcode"] == 0]
    print("the probe is done: %d questions, the machine was asked at %s" % (len(rows), args.ip))
    print("  the rate: %.3f s between two questions" % args.gap)
    if times:
        print("  the time: middle %.0f ms, p90 %.0f ms, most %.0f ms, least %.0f ms" % (
            times[len(times) // 2], times[int(round((len(times) - 1) * 0.9))],
            times[-1], times[0]))
    print("  the answers: %d of %d came back in time, %d of them with no error" % (
        len(answered), len(rows), len(good)))
    counts = {}
    for row in rows:
        counts[RCODE.get(row["rcode"], "?")] = counts.get(RCODE.get(row["rcode"], "?"), 0) + 1
    print("  what came back: %s" % counts)
    return 0


if __name__ == "__main__":
    sys.exit(main())
