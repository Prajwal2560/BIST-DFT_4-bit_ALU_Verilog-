#!/usr/bin/env python3
#==============================================================================
# File:        sim_bist.py
# Description: Python behavioral reference model for the Verilog BIST design.
#              This is the "golden model" used to verify that the RTL is
#              functionally correct, and to compute stuck-at fault coverage.
#
#              The Python model mirrors the Verilog exactly:
#                - 16-bit LFSR (x^16 + x^15 + x^13 + x^4 + 1, primitive)
#                - 4-bit ALU (ADD, SUB, AND, OR)
#                - 16-bit MISR with same primitive polynomial
#                - BIST controller that runs NUM_PATTERNS cycles
#
#              We use this to (1) capture the golden signature, (2) inject
#              every stuck-at fault on every internal net, (3) re-run BIST,
#              and (4) report detected vs total faults.
#
#              16-bit MISR gives 1/65536 aliasing probability per fault
#              (i.e. effectively zero), so detected == true coverage.
#
# Run:  python sim/sim_bist.py
#==============================================================================

import sys

# ---------------------------------------------------------------------------
# 16-bit primitive polynomial x^16 + x^15 + x^13 + x^4 + 1
# ---------------------------------------------------------------------------
LFSR_WIDTH   = 16
LFSR_SEED    = 0xACE1                # arbitrary non-zero seed
MISR_SEED    = 0x0000
NUM_PATTERNS = 256
LFSR_POLY    = (16, 15, 13, 4)       # 1-indexed bit positions
LFSR_MASK    = (1 << LFSR_WIDTH) - 1

# ---------------------------------------------------------------------------
# Hardware primitives (bit-exact Verilog equivalents)
# ---------------------------------------------------------------------------
def lfsr_step(q, taps=LFSR_POLY, width=LFSR_WIDTH):
    """One LFSR shift. Polynomial taps are 1-indexed bit positions."""
    feedback = 0
    for t in taps:
        feedback ^= (q >> (t - 1)) & 1
    return ((q << 1) | feedback) & ((1 << width) - 1)

def full_adder(a, b, cin):
    s  = a ^ b ^ cin
    co = (a & b) | (b & cin) | (a & cin)
    return s, co

def alu(a, b, op, inject=None):
    """4-bit ALU. Returns (result, carry, zero, negative)."""
    a = a & 0xF
    b = b & 0xF
    if inject is not None:
        a, b, op = inject(a, b, op)

    if op in (0, 1):                       # ADD or SUB
        b_eff = ((~b) & 0xF) if op == 1 else b
        s = [0] * 4
        cin = 0
        for i in range(4):
            s[i], cin = full_adder((a >> i) & 1, (b_eff >> i) & 1, cin)
        result = sum(s[i] << i for i in range(4))
        carry  = cin                         # cout of final FA (same as Verilog)
    elif op == 2:                          # AND
        result = a & b
        carry  = 0
    else:                                  # OR
        result = a | b
        carry  = 0

    zero      = 1 if result == 0 else 0
    negative  = (result >> 3) & 1
    return result & 0xF, carry, zero, negative

def misr_step(q, din, taps=LFSR_POLY, width=LFSR_WIDTH):
    """One MISR step. Same polynomial as the LFSR."""
    feedback = 0
    for t in taps:
        feedback ^= (q >> (t - 1)) & 1

    q_shifted = ((q << 1) & LFSR_MASK) ^ (din & LFSR_MASK)
    new_msb   = ((q_shifted >> (width - 1)) & 1) ^ feedback
    return ((new_msb << (width - 1)) | (q_shifted & ((1 << (width - 1)) - 1))) \
           & LFSR_MASK

# ---------------------------------------------------------------------------
# BIST run
# ---------------------------------------------------------------------------
def run_bist(num_patterns=NUM_PATTERNS, fault_injector=None, verbose=False):
    """
    Run the full BIST engine.  fault_injector(a, b, op) -> (a, b, op) is
    called once per pattern and may return modified values to emulate a
    stuck-at fault on the operands or on the opcode.
    """
    lfsr = LFSR_SEED
    misr = MISR_SEED
    op   = 0
    op_counter = 0

    for i in range(num_patterns):
        a = (lfsr >> 4) & 0xF
        b =  lfsr       & 0xF

        if fault_injector is not None:
            a2, b2, op2 = fault_injector(a, b, op)
        else:
            a2, b2, op2 = a, b, op

        result, carry, zero, neg = alu(a, b, op, inject=None)

        # Pack ALU response into the 8 LSBs of the MISR input word
        din = ((neg   & 1) << 6) | \
              ((zero  & 1) << 5) | \
              ((carry & 1) << 4) | \
              (result & 0xF)

        # Apply operand / opcode faults
        if fault_injector is not None:
            a = a2
            b = b2
            op = op2
            result, carry, zero, neg = alu(a, b, op, inject=None)
            din = ((neg   & 1) << 6) | \
                  ((zero  & 1) << 5) | \
                  ((carry & 1) << 4) | \
                  (result & 0xF)

        misr = misr_step(misr, din)
        lfsr = lfsr_step(lfsr)

        op_counter += 1
        if op_counter % 64 == 0:
            op = (op + 1) & 0x3

        if verbose and i < 5:
            print(f"  cycle {i:3d}: a={a:04b} b={b:04b} op={op:02b} "
                  f"-> res={result:04b} c={carry} z={zero} n={neg} "
                  f"misr=0x{misr:04x}")

    return misr

# ---------------------------------------------------------------------------
# Fault enumeration
# ---------------------------------------------------------------------------
def make_injector(node_idx, sa_val):
    """Build a (A, B, op) -> (A, B, op) fault injector for io/ctrl faults."""
    if 1 <= node_idx <= 4:                    # A[0..3]
        bit = node_idx - 1
        mask = 1 << bit
        def inj(A, B, op, m=mask, v=sa_val):
            if v:  A = A | m
            else:  A = A & ~m
            return A, B, op
        return inj
    if 5 <= node_idx <= 8:                    # B[0..3]
        bit = node_idx - 5
        mask = 1 << bit
        def inj(A, B, op, m=mask, v=sa_val):
            if v:  B = B | m
            else:  B = B & ~m
            return A, B, op
        return inj
    if node_idx == 23:                        # op_reg[0]
        def inj(A, B, op, v=sa_val):
            return A, B, (op & ~1) | (v & 1)
        return inj
    if node_idx == 24:                        # op_reg[1]
        def inj(A, B, op, v=sa_val):
            return A, B, (op & ~2) | ((v & 1) << 1)
        return inj
    return None

def run_bist_with_output_fault(node_idx, sa_val):
    """Run the BIST with a fault on a result/flag/internal adder node."""
    lfsr = LFSR_SEED
    misr = MISR_SEED
    op   = 0
    op_counter = 0

    for i in range(NUM_PATTERNS):
        a = (lfsr >> 4) & 0xF
        b =  lfsr       & 0xF

        result, carry, zero, neg = alu(a, b, op, inject=None)

        # Apply the output / internal fault
        if   node_idx == 9:    result = (result & ~1) | (sa_val & 1)
        elif node_idx == 10:   result = (result & ~2) | ((sa_val & 1) << 1)
        elif node_idx == 11:   result = (result & ~4) | ((sa_val & 1) << 2)
        elif node_idx == 12:   result = (result & ~8) | ((sa_val & 1) << 3)
        elif node_idx == 13:   carry  = sa_val & 1
        elif node_idx == 14:   zero   = sa_val & 1
        elif node_idx == 15:   neg    = sa_val & 1
        elif 16 <= node_idx <= 22:
            b_eff = ((~b) & 0xF) if op == 1 else b
            s = [0] * 4
            cin = 0
            for k in range(4):
                ai = (a >> k) & 1
                bi = (b_eff >> k) & 1
                # Always compute the FA, then override the chosen node
                si, cout = full_adder(ai, bi, cin)
                if node_idx == 19 + k:        # s{k}_add forced
                    s[k] = sa_val & 1
                else:
                    s[k] = si
                # Carry override (c0, c1, c2) - c3 is the final carry-out
                if node_idx == 16 + k:        # c{k} forced
                    cin = sa_val & 1
                else:
                    cin = cout
            result = sum(s[k] << k for k in range(4))
            carry  = cin

        din = ((neg   & 1) << 6) | \
              ((zero  & 1) << 5) | \
              ((carry & 1) << 4) | \
              (result & 0xF)
        misr = misr_step(misr, din)
        lfsr = lfsr_step(lfsr)
        op_counter += 1
        if op_counter % 64 == 0:
            op = (op + 1) & 0x3

    return misr

# ---------------------------------------------------------------------------
# Fault list
# ---------------------------------------------------------------------------
NODES = [
    # (idx, name, kind)
    (1,  "A[0]",      "io"),
    (2,  "A[1]",      "io"),
    (3,  "A[2]",      "io"),
    (4,  "A[3]",      "io"),
    (5,  "B[0]",      "io"),
    (6,  "B[1]",      "io"),
    (7,  "B[2]",      "io"),
    (8,  "B[3]",      "io"),
    (9,  "result[0]", "out"),
    (10, "result[1]", "out"),
    (11, "result[2]", "out"),
    (12, "result[3]", "out"),
    (13, "carry",     "out"),
    (14, "zero",      "out"),
    (15, "negative",  "out"),
    (16, "c0",        "int"),
    (17, "c1",        "int"),
    (18, "c2",        "int"),
    (19, "s0_add",    "int"),
    (20, "s1_add",    "int"),
    (21, "s2_add",    "int"),
    (22, "s3_add",    "int"),
    (23, "op_reg[0]", "ctrl"),
    (24, "op_reg[1]", "ctrl"),
]

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
if __name__ == "__main__":
    print("=" * 70)
    print("  BIST / DFT PROJECT  -  Python golden-model fault-coverage run")
    print("=" * 70)
    print(f"  LFSR/MISR width : {LFSR_WIDTH} bits")
    print(f"  Num patterns    : {NUM_PATTERNS}")
    print(f"  Polynomial      : x^{LFSR_POLY[0]} + x^{LFSR_POLY[1]} + "
          f"x^{LFSR_POLY[2]} + x^{LFSR_POLY[3]} + 1")
    print("=" * 70)

    # 1. Capture golden signature
    golden = run_bist(num_patterns=NUM_PATTERNS, verbose=True)
    print(f"\n[GOLDEN]   BIST complete.  Golden MISR signature = 0x{golden:04X}")

    # 2. Enumerate faults
    total    = 0
    detected = 0
    missed   = []

    for nd, name, kind in NODES:
        for sa in (0, 1):
            total += 1
            if kind in ("io", "ctrl"):
                inj = make_injector(nd, sa)
                sig = run_bist(num_patterns=NUM_PATTERNS, fault_injector=inj)
            else:
                sig = run_bist_with_output_fault(nd, sa)

            is_detected = (sig != golden)
            if is_detected:
                detected += 1
            else:
                missed.append((nd, name, sa))

            print(f"  Fault {total:02d}: {name:12s} SA{sa}  ->  sig=0x{sig:04X}  "
                  f"{'DETECTED' if is_detected else 'missed  '}")

    # 3. Report
    cov = 100.0 * detected / total
    print("=" * 70)
    print("  FAULT COVERAGE REPORT")
    print("=" * 70)
    print(f"  Total faults injected  : {total}")
    print(f"  Detected by BIST       : {detected}")
    print(f"  Missed / untestable    : {len(missed)}")
    print(f"  Fault coverage         : {cov:.2f} %")
    print("=" * 70)
    if missed:
        print("  Missed faults:")
        for nd, name, sa in missed:
            print(f"     - {name:12s} SA{sa}")
    print(f"\n  Golden signature : 0x{golden:04X}")
    print(f"  -> Use this as the .GOLDEN_SIG() parameter in the Verilog "
          f"bist_top module.")
