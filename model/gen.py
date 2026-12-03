#!/usr/bin/env python3
"""Generate random ITCH traffic and the expected results from a reference model.

Outputs (in the build directory):
  frames.hex    one byte per line as {last, byte}
  messages.bin  length-prefixed ITCH messages, input to the C++ book
  exp_book.txt    book state after every decoded message, then counters
  exp_orders.txt  orders the strategy should emit
"""
import argparse, random, struct
from pathlib import Path

LOCATE, BASE, AW, NLVL = 1, 1_000_000, 12, 1024
ORDER_QTY, MAX_POS, MAX_ORDERS = 100, 1000, 1000


def h(ref):
    return (ref ^ (ref >> AW)) & ((1 << AW) - 1)


class Model:
    def __init__(self):
        self.table = {}                       # slot -> [ref, side, level, qty]
        self.lvl = [[0] * NLVL, [0] * NLVL]   # [ask, bid]
        self.drops = 0
        self.prev = (False, False)
        self.pos = self.orders = self.rejects = 0

    def insert(self, ref, buy, shares, price):
        d = price - BASE
        if d < 0 or d >= NLVL * 100 or d % 100 or shares == 0 or h(ref) in self.table:
            self.drops += 1
            return
        self.table[h(ref)] = [ref, buy, d // 100, shares]
        self.lvl[buy][d // 100] += shares

    def reduce(self, ref, shares):
        e = self.table.get(h(ref))
        if e is None or e[0] != ref:
            self.drops += 1
            return None
        dec = e[3] if shares is None else min(shares, e[3])
        e[3] -= dec
        self.lvl[e[1]][e[2]] -= dec
        if e[3] == 0:
            del self.table[h(ref)]
        return e[1]

    def apply(self, m):
        kind = m[0]
        if kind == "A":
            self.insert(m[1], m[2], m[3], m[4])
        elif kind in "EX":
            self.reduce(m[1], m[2])
        elif kind == "D":
            self.reduce(m[1], None)
        elif kind == "U":
            side = self.reduce(m[1], None)
            if side is not None:
                self.insert(m[2], side, m[3], m[4])

    def top(self):
        bid = next((i for i in range(NLVL - 1, -1, -1) if self.lvl[1][i]), None)
        ask = next((i for i in range(NLVL) if self.lvl[0][i]), None)
        return ((bid, self.lvl[1][bid]) if bid is not None else (-1, 0),
                (ask, self.lvl[0][ask]) if ask is not None else (-1, 0))

    def strategy(self):
        (bi, bq), (ai, aq) = self.top()
        two = bi >= 0 and ai >= 0 and bi < ai
        now = (two and bq >= 4 * aq, two and aq >= 4 * bq)
        fire = (now[0] and not self.prev[0]) or (now[1] and not self.prev[1])
        self.prev = now
        if not fire:
            return None
        buy = now[0]
        newpos = self.pos + (ORDER_QTY if buy else -ORDER_QTY)
        if self.orders >= MAX_ORDERS or abs(newpos) > MAX_POS:
            self.rejects += 1
            return None
        self.pos, self.orders = newpos, self.orders + 1
        price = BASE + (ai if buy else bi) * 100
        return struct.pack(">cIcII", b"O", self.orders, b"B" if buy else b"S", ORDER_QTY, price)


def encode(m, locate):
    kind = m[0]
    head = struct.pack(">cHH", kind.encode(), locate, 0) + bytes(6)
    body = struct.pack(">Q", m[1])
    if kind == "A":
        body += struct.pack(">cI8sI", b"B" if m[2] else b"S", m[3], b"TEST    ", m[4])
    elif kind == "E":
        body += struct.pack(">IQ", m[2], 7)
    elif kind == "X":
        body += struct.pack(">I", m[2])
    elif kind == "U":
        body += struct.pack(">QII", m[2], m[3], m[4])
    return head + body


def frame(msgs, seq, port=26400):
    mold = b"SESSION001" + struct.pack(">QH", seq, len(msgs))
    mold += b"".join(struct.pack(">H", len(x)) + x for x in msgs)
    udp = struct.pack(">HHHH", 1000, port, 8 + len(mold), 0) + mold
    ip = struct.pack(">BBHHHBBH4s4s", 0x45, 0, 20 + len(udp), 0, 0, 64, 17, 0,
                     bytes([10, 0, 0, 1]), bytes([233, 54, 12, 111])) + udp
    eth = bytes.fromhex("01005e360c6f020000000001") + b"\x08\x00" + ip
    return eth + bytes(max(0, 60 - len(eth)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--count", type=int, default=20000)
    ap.add_argument("--out", default="build")
    a = ap.parse_args()
    rnd = random.Random(a.seed)
    model, shadow, live, next_ref = Model(), Model(), [], 1
    msgs, books, orders = [], [], []

    def price(buy):
        idx = rnd.randint(502, 509) if buy else rnd.randint(511, 518)
        if rnd.random() < 0.005:
            return BASE + rnd.choice([-100, 50, NLVL * 100])   # out of window / off tick
        return BASE + idx * 100

    for _ in range(a.count):
        r = rnd.random()
        if not live or (r < 0.40 and len(live) < 60) or len(live) < 8:
            buy = rnd.random() < 0.5
            m = ("A", next_ref, int(buy), rnd.choice([50, 100, 200, 500, 900]), price(buy))
            live.append((next_ref, buy)); next_ref += rnd.randint(1, 9)
        else:
            i = rnd.randrange(len(live))
            ref, buy = live[i]
            k = rnd.choice("EXDDUU")
            if k in "EX":
                m = (k, ref, rnd.choice([10, 50, 100, 1000]))
            elif k == "D":
                m = ("D", ref); live.pop(i)
            else:
                m = ("U", ref, next_ref, rnd.choice([50, 100, 500]), price(buy))
                live[i] = (next_ref, buy); next_ref += rnd.randint(1, 9)
        other = rnd.random() < 0.03            # another symbol: must be ignored
        msgs.append((encode(m, LOCATE + 1 if other else LOCATE), None if other else m))
        # mirror the book so traffic mostly refers to live orders; keep a few stale ones
        if not other:
            shadow.apply(m)
        newest = m[2] if m[0] == "U" else m[1]
        e = shadow.table.get(h(newest))
        if (e is None or e[0] != newest) and rnd.random() < 0.95:
            live[:] = [x for x in live if x[0] != newest]

    out = Path(a.out); out.mkdir(parents=True, exist_ok=True)
    hexlines, delivered, i, seq = [], [], 0, 1
    while i < len(msgs):
        chunk = msgs[i:i + rnd.randint(1, 8)]; i += len(chunk)
        bad_port = rnd.random() < 0.01
        if bad_port:                           # frame for another port: ignored
            f = frame([c[0] for c in chunk], seq, 9999)
        else:
            f = frame([c[0] for c in chunk], seq)
        hexlines += [f"{(0x100 if n == len(f) - 1 else 0) | v:03x}" for n, v in enumerate(f)]
        seq += len(chunk)
        if bad_port:
            continue
        delivered += [c[0] for c in chunk]
        for _, m in chunk:
            if m is None:
                continue
            model.apply(m)
            (bi, bq), (ai, aq) = model.top()
            books.append(f"B {bi} {bq} {ai} {aq}")
            order = model.strategy()
            if order:
                orders.append("O " + order.hex())
    books.append(f"S {model.drops} {model.orders} {model.rejects}")
    (out / "frames.hex").write_text("\n".join(hexlines) + "\n")
    (out / "exp_book.txt").write_text("\n".join(books) + "\n")
    (out / "exp_orders.txt").write_text("".join(o + "\n" for o in orders))
    (out / "messages.bin").write_bytes(
        b"".join(struct.pack(">H", len(x)) + x for x in delivered))
    print(f"messages={len(msgs)} bytes={len(hexlines)} drops={model.drops} "
          f"orders={model.orders} rejects={model.rejects}")


if __name__ == "__main__":
    main()
