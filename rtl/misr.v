//=============================================================================
// File:        misr.v
// Module:      misr
// Description: 16-bit Multiple-Input Signature Register (MISR) - the output
//              response compactor of the BIST engine.
//
// Polynomial: x^16 + x^15 + x^13 + x^4 + 1 (same primitive as the LFSR).
//
// On every test pattern, the 8-bit CUT response is XOR'd into the MISR
// state and the register shifts, producing a unique "signature" after N
// test cycles.  The 8 unused upper bits remain zero during the test.
//
// The 16-bit width gives 1/65536 aliasing probability - effectively zero.
//=============================================================================
`timescale 1ns/1ps

module misr #(
    parameter WIDTH = 16,
    parameter [15:0] SEED = 16'h0000
) (
    input  wire             clk,                // shift clock
    input  wire             rst,                // synchronous reset
    input  wire             enable,             // capture one response
    input  wire [WIDTH-1:0] din,                // CUT response (LSB = first bit)
    output reg  [WIDTH-1:0] q                   // running signature
);

    // Same primitive polynomial taps as the LFSR (0-indexed)
    wire feedback = q[15] ^ q[14] ^ q[12] ^ q[3];

    // MISR: shift + XOR external input + XOR feedback into MSB
    wire [WIDTH-1:0] shifted = {q[14:0], 1'b0} ^ din;
    wire [WIDTH-1:0] next    = {shifted[15] ^ feedback, shifted[14:0]};

    always @(posedge clk) begin
        if (rst) begin
            q <= SEED;
        end else if (enable) begin
            q <= next;
        end
    end

endmodule
