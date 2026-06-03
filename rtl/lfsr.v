//=============================================================================
// File:        lfsr.v
// Module:      lfsr
// Description: 16-bit Linear Feedback Shift Register (LFSR) - the PRPG
//              (Pseudo-Random Pattern Generator) used by the BIST engine.
//
// Polynomial: x^16 + x^15 + x^13 + x^4 + 1
//             (1-indexed taps at bits 16, 15, 13, 4)
//             Maximal-length -> 2^16 - 1 = 65535 unique non-zero patterns.
//
// The width is parameterizable but defaults to 16 so the MISR's aliasing
// probability is 1/2^16 = ~0.0015% per fault (negligible).
//
// Output split for the 4-bit ALU:
//   lfsr[15:12]  ->  operand A  (4 bits, lower nibble of upper byte)
//   lfsr[11:8]   ->  operand B  (4 bits, upper nibble of lower byte)
//   The remaining 8 bits are unused but are generated for completeness.
//
// The opcode (2 bits) is driven by an external counter so the BIST
// exercises all 4 ALU operations as the LFSR rolls.
//=============================================================================
`timescale 1ns/1ps

module lfsr #(
    parameter WIDTH = 16,
    parameter [15:0] SEED = 16'hACE1
) (
    input  wire             clk,                // shift clock
    input  wire             rst,                // synchronous reset (loads SEED)
    input  wire             enable,             // advance one step when high
    output reg  [WIDTH-1:0] q,                  // current LFSR state
    output wire [3:0]       operand_A,          // bits [15:12]
    output wire [3:0]       operand_B           // bits [11:8]
);

    // Polynomial taps: x^16 + x^15 + x^13 + x^4 + 1
    // (1-indexed) -> 0-indexed bits 15, 14, 12, 3
    wire feedback = q[15] ^ q[14] ^ q[12] ^ q[3];

    always @(posedge clk) begin
        if (rst) begin
            q <= SEED;
        end else if (enable) begin
            q <= {q[14:0], feedback};           // shift left, feedback into LSB
        end
    end

    assign operand_A = q[15:12];
    assign operand_B = q[11:8];

endmodule
