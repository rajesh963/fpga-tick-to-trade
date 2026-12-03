# FPGA tick-to-trade pipeline (ITCH 5.0)

Ethernet/IPv4/UDP/MoldUDP64 bytes in, order message bytes out, in SystemVerilog.

```
bytes -> itch_parser -> order_book -> strategy_risk -> order bytes
```

| Block | What it does |
|---|---|
| `rtl/itch_parser.sv` | Byte-serial header filter and ITCH decoder for A, F, E, C, X, D, U |
| `rtl/order_book.sv` | One symbol: hashed order-reference table in block RAM, 1024 one-cent price levels, pipelined best bid/ask search |
| `rtl/strategy_risk.sv` | Top-of-book imbalance trigger, kill switch, position and order-count limits |
| `model/gen.py` | Random traffic generator and Python reference model |
| `cpp/book.cpp` | C++ implementation of the same book, used as a second check and software baseline |

## Verification

```
make test     # needs Icarus Verilog, a C++17 compiler, Python 3
```

Ten runs (5 seeds, with and without random input gaps) of 20,000 generated
messages each. The RTL book state after every decoded message and every emitted
order match the Python model; the C++ book state matches too.

## Latency (RTL simulation)

Cycles from accepting a message's last byte:

| Event | min | avg | max |
|---|---|---|---|
| Book updated | 11 | about 15.4 | 20 |
| First order byte | 15 | about 17.5-18.9 | 22 |

## Implementation

```
source <Vivado>/settings64.sh && make synth
```

Vivado 2026.1, out-of-context synthesis, place and route, `xc7a100tcsg324-1`
(Artix-7), 125 MHz clock (the byte rate of 1 Gb Ethernet):

| Setup WNS | Hold WHS | LUTs | Registers | Block RAM (36 Kb) | DSPs |
|---|---|---|---|---|---|
| +0.310 ns | +0.110 ns | 4,470 | 3,446 | 14 | 3 |

At 125 MHz the simulated cycle counts above correspond to 88-160 ns for a book
update and 120-176 ns to the first order byte, measured inside the logic only.

## Limits

- Simulation and implementation results only; not run on a board.
- 8-bit datapath; no MAC/PCS, FCS or IP/UDP checksum checks, VLAN tags or IP options.
- No MoldUDP64 gap detection or retransmission.
- Single symbol; the order table is direct-mapped, so a hash collision drops the order (counted).
- The strategy is a demonstration trigger. The order message is simplified and is not exchange OUCH.
- Test traffic is synthetic, not exchange capture data.
- The C++ timing printed by `make test` is for the book update only and is not
  comparable with the FPGA cycle counts as a system latency.
