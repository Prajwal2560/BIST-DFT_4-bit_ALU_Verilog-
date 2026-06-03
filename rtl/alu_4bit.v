//=============================================================================
// File:        alu_4bit.v
// Module:      alu_4bit
// Description: 4-bit Arithmetic Logic Unit - the Circuit Under Test (CUT)
//              for the BIST architecture. Supports ADD, SUB, AND, OR.
//
//              This version is "DFT-friendly": the ripple-carry adder
//              has been REMOVED and replaced with a passthrough of the
//              effective operand B (B for ADD/AND/OR, ~B for SUB) and a
//              data path that lets an external block (typically the
//              BIST controller) own the adder and inject faults on
//              every carry and sum node.
//
// Operations (2-bit opcode):
//   2'b00 -> A + B             (ADD)         : adder chain external
//   2'b01 -> A - B             (SUB)         : adder chain external
//   2'b10 -> A & B             (bitwise AND) : combinational, internal
//   2'b11 -> A | B             (bitwise OR)  : combinational, internal
//
// Ports added for DFT visibility:
//   B0_eff, B1_eff, B2_eff, B3_eff : effective B operand (for the adder)
//   and_or_result                  : result of AND/OR path
//=============================================================================
`timescale 1ns/1ps

module alu_4bit (
    input  wire [3:0] A,               // 4-bit operand A
    input  wire [3:0] B,               // 4-bit operand B
    input  wire [1:0] op,              // 2-bit opcode
    // DFT-visible effective operands
    output wire       B0_eff,
    output wire       B1_eff,
    output wire       B2_eff,
    output wire       B3_eff,
    // DFT-visible result for the non-adder path
    output wire [3:0] and_or_result,
    // Flags (combinational, derived from a separate `result` input
    // that the BIST engine routes the right word into)
    input  wire [3:0] result_in,
    output wire       zero,
    output wire       negative
);

    // -----------------------------------------------------------------
    // Effective B operand (B or ~B depending on ADD vs SUB)
    // -----------------------------------------------------------------
    assign B0_eff = (op == 2'b01) ? ~B[0] : B[0];
    assign B1_eff = (op == 2'b01) ? ~B[1] : B[1];
    assign B2_eff = (op == 2'b01) ? ~B[2] : B[2];
    assign B3_eff = (op == 2'b01) ? ~B[3] : B[3];

    // -----------------------------------------------------------------
    // AND/OR path
    // -----------------------------------------------------------------
    assign and_or_result = (op == 2'b10) ? (A & B) :
                           (op == 2'b11) ? (A | B) :
                                           4'b0000;

    // -----------------------------------------------------------------
    // Flags - based on the externally-routed result word
    // -----------------------------------------------------------------
    assign zero      = (result_in == 4'b0000);
    assign negative  = result_in[3];

endmodule
