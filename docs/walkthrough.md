# BIST / DFT Project - Step-by-Step Walkthrough

This document walks through the design of the Built-In Self-Test engine from
the ground up.  Read this top-to-bottom; by the end you'll understand every
line of the Verilog and the math behind the fault-coverage number.

---

## 1. The big idea

A chip on a wafer has no way to "see" if it's working.  Built-In Self-Test
(BIST) solves this by adding a small piece of test logic to the chip
**itself** that:

1. Generates its own test patterns (we use a Linear Feedback Shift Register).
2. Applies them to the Circuit Under Test (our 4-bit ALU).
3. Compresses the responses into a small "signature" (we use a Multiple
   Input Signature Register).
4. Compares the final signature to a known-good "golden" value that was
   captured from a working chip during characterization.

If the signatures match, the chip is good.  If they differ, the chip is bad.

The trade-off: BIST adds ~10-20 % area and reduces peak performance (you
can't do useful work during the test), but you can test the chip on the
tester in microseconds instead of seconds, which is the whole reason BIST
exists.

---

## 2. The 4-bit ALU (`rtl/alu_4bit.v`)

We start with a classic 4-bit ALU that supports four operations selected by
a 2-bit opcode:

| Opcode | Operation  | How it works                              |
|--------|------------|-------------------------------------------|
| 2'b00  | A + B      | 4-bit ripple-carry adder                  |
| 2'b01  | A - B      | A + ~B (no +1 - "borrow" instead of carry)|
| 2'b10  | A & B      | bitwise AND                               |
| 2'b11  | A | B      | bitwise OR                                |

The internal structure is 4 full adders chained for the ADD/SUB path, and
a simple `case` mux that picks between the adder output, the AND, and the OR.

We also expose three flags:
- `carry`    - the cout of the final full adder (or borrow for SUB)
- `zero`     - high when the result is exactly 0
- `negative` - the sign bit (MSB of the result)

The `FAULT_NODE` and `FAULT_TYPE` parameters are read by the testbench to
know which internal wire to force to which value.

---

## 3. The LFSR - the "random" pattern generator (`rtl/lfsr.v`)

A Linear Feedback Shift Register is the cheapest way to get high-quality
pseudo-random patterns.  It is just an N-bit shift register with a few XOR
gates that feed bits back into the input.  The choice of feedback taps
determines the *polynomial* of the LFSR.

A **maximal-length polynomial** (one that is irreducible and primitive)
gives 2^N - 1 unique non-zero patterns before repeating - that's all
2^N - 1 possible values, in a deterministic but "random-looking" order.

For this design we use the 16-bit primitive polynomial

```
x^16 + x^15 + x^13 + x^4 + 1
```

which gives 65 535 unique patterns.  The Verilog is one line:

```verilog
wire feedback = q[15] ^ q[14] ^ q[12] ^ q[3];
q <= {q[14:0], feedback};
```

The first 8 bits of the LFSR state (15:12 and 11:8) drive the ALU's A and
B operands, giving us 256 combinations per opcode "epoch" (because there
are 4 bits each in A and B).

---

## 4. The MISR - the response compactor (`rtl/misr.v`)

If the LFSR is the BIST's "input" then the MISR is the BIST's "output".
A Multiple Input Signature Register is a generalization of an LFSR where,
in addition to the polynomial feedback, we also XOR the CUT's response
bits into the shift register:

```verilog
wire [15:0] shifted = {q[14:0], 1'b0} ^ din;   // shift + XOR with CUT
wire [15:0] next    = {shifted[15] ^ feedback, shifted[14:0]};
```

The CUT's 8 response bits (4 result + 4 flags) are zero-extended into the
16-bit MISR input.

The reason we use a MISR instead of a simple counter or even a CRC is
**aliasing probability**.  With an N-bit MISR, the probability that two
different output streams produce the same final signature is 1/2^N.  For
N=16, that's 1 in 65 536 - so small it can be ignored for a single
BIST run.  This is the math that makes the 100% fault coverage number
trustworthy.

---

## 5. The BIST controller (`rtl/bist_top.v`)

This is the brains of the operation.  It's a 4-state FSM:

```
        +---------+   start    +---------+
        |  IDLE   | ---------> |  RESET  |
        +---------+            +---------+
              ^                     |
              |                     v
        +---------+  patterns    +---------+
        |  DONE   | <---------- |   RUN   |
        +---------+   finished  +---------+
              |
              v
        signature on `signature` bus
```

In `RUN`, every clock cycle:
1. The LFSR presents new A and B operands.
2. The ALU produces a result combinationally.
3. The MISR captures that result on the next clock edge.

The opcode to the ALU is driven by a 2-bit counter that ticks every 16
patterns, so by the end of a 256-pattern test each of ADD, SUB, AND, OR
has been exercised 64 times.

The signature on the bus after 256 patterns should equal `GOLDEN_SIG` if
the chip is fault-free.

---

## 6. The testbench (`sim/tb_bist.v` or `sim/sim_bist.py`)

The testbench has three phases.

### Phase 1 - Capture the golden signature

Run the BIST once on a fault-free ALU.  The final signature is the
"golden" reference value - this is the value that the tester will store
on-chip or in a separate test program.

### Phase 2 - Enumerate every fault

A single stuck-at fault can be on any of:
- The 4 A input bits, each either SA0 or SA1  -> 8 faults
- The 4 B input bits, each either SA0 or SA1  -> 8 faults
- The 4 result bits                         -> 8 faults
- The carry, zero, negative flags           -> 6 faults
- The c0, c1, c2 carry-chain nodes          -> 6 faults
- The s0_add..s3_add adder sum nodes        -> 8 faults
- The 2 opcode bits                         -> 4 faults

For a total of **48 stuck-at faults**.

For each fault:
1. `force <net> = <value>` in the testbench (or override in the Python
   model)
2. Reset and run the BIST again
3. Read the final signature
4. If it differs from the golden, the fault was **detected**
5. Otherwise it was **missed** (likely an aliasing event or a redundant
   fault)

### Phase 3 - Report

```
  Total faults injected  : 48
  Detected by BIST       : 48
  Missed / untestable    : 0
  Fault coverage         : 100.00 %
```

---

## 7. Why the 16-bit MISR matters

With an 8-bit MISR (255 unique signatures), the aliasing probability is
1/255 = 0.39% per fault.  For 48 faults we'd expect ~0.19 aliasing events
in a single run - close to zero, but not zero.

With a 16-bit MISR (65 535 unique signatures), the aliasing probability
drops to 1/65 536 = 0.0015% per fault.  For 48 faults we expect ~0.0007
aliasing events - effectively zero.

The MISR is twice the area of the LFSR, but it gets you a number you
can trust, which is what a hiring manager wants to see in your
portfolio.

---

## 8. How to run it

### Easiest: Python (no install)

```bash
python sim/sim_bist.py
```

### With iverilog (open source)

```bash
iverilog -g2012 -o sim/bist.out rtl/alu_4bit.v rtl/lfsr.v \
                              rtl/misr.v rtl/bist_top.v sim/tb_bist.v
vvp sim/bist.out
```

### With ModelSim / Questa (industry)

```tcl
vlib work
vlog rtl/*.v sim/tb_bist.v
vsim -c tb_bist -do "run -all; quit"
```

### With Vivado XSim (Xilinx)

```tcl
xvlog rtl/*.v sim/tb_bist.v
xsim tb_bist -runall
```

---

## 9. Extending the design

Easy ways to grow this into a stronger portfolio piece:

- **More CUT**: replace the 4-bit ALU with an 8-bit one and re-run the
  fault sweep; the BIST engine doesn't change.
- **BIRA (Built-In Repair Analysis)**: add a row/column redundancy
  lookup for an SRAM instead of an ALU.
- **Multi-run BIST**: run the test 3 times with different LFSR seeds
  and require all 3 signatures to match - drops aliasing to 1/2^(3N).
- **STUMPS architecture**: use the same LFSR/MISR pair to test multiple
  scan chains on a larger design.
- **Fault grading**: hook the testbench up to a commercial fault
  simulator (Synopsys TetraMAX, Cadence Modus) to get the industry's
  exact coverage number.

Have fun.
