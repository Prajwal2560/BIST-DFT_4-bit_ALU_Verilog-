//=============================================================================
// File:        bist_top.v
// Module:      bist_top
// Description: Top-level Built-In Self-Test (BIST) wrapper that connects the
//              PRPG (LFSR) -> CUT (ALU) -> response compactor (MISR).
//
//              The ripple-carry adder that the ALU needs for ADD/SUB lives
//              in this module, NOT inside alu_4bit.v, so the testbench can
//              inject stuck-at faults on every c0/c1/c2 and s0_add/s1_add
//              internal node and have those faults propagate to the MISR
//              signature.
//
//              Fault injection interface (set by the testbench, not via
//              procedural `force` so XSim stays fast):
//                fault_en     - 1 = inject, 0 = normal operation
//                fault_sel    - 5-bit node selector
//                               0 = none
//                               1..4   = A[0..3]
//                               5..8   = B[0..3]
//                               9..12  = result[0..3]
//                               13     = carry
//                               14     = zero
//                               15     = negative
//                               16..18 = c0, c1, c2
//                               19..22 = s0_add, s1_add, s2_add, s3_add
//                               23..24 = op_reg[0], op_reg[1]
//                fault_val    - the stuck value (0 or 1)
//=============================================================================
`timescale 1ns/1ps

module bist_top #(
    parameter integer NUM_PATTERNS = 256,
    parameter [15:0]  GOLDEN_SIG   = 16'h0000,
    parameter [15:0]  LFSR_SEED    = 16'hACE1,
    parameter [15:0]  MISR_SEED    = 16'h0000
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             start,
    input  wire             fault_en,
    input  wire [4:0]       fault_sel,
    input  wire             fault_val,

    output wire             bist_done,
    output wire             bist_pass,
    output wire             bist_fail,
    output wire [15:0]      signature,

    // -----------------------------------------------------------------
    // Test-access ports (for waveform observation in XSim)
    // -----------------------------------------------------------------
    output wire [3:0]       lfsr_A,
    output wire [3:0]       lfsr_B,
    output wire [3:0]       alu_result,
    output wire             alu_carry,
    output wire             alu_zero,
    output wire             alu_neg,
    output reg  [1:0]       op_reg
);

    // -----------------------------------------------------------------
    // FSM
    // -----------------------------------------------------------------
    localparam S_IDLE  = 3'd0,
               S_RESET = 3'd1,
               S_RUN   = 3'd2,
               S_DONE  = 3'd3;

    reg  [9:0]  count;
    reg  [2:0]  state;
    reg         lfsr_en, misr_en;

    // -----------------------------------------------------------------
    // All internal wires declared up-front to avoid the
    // "implicitly declared" warnings/errors
    // -----------------------------------------------------------------
    wire [15:0] lfsr_q;
    wire [3:0]  lfsr_A_raw;
    wire [3:0]  lfsr_B_raw;
    wire [3:0]  and_or_result;
    wire        B0_eff, B1_eff, B2_eff, B3_eff;
    wire        s0_add, s1_add, s2_add, s3_add;
    wire        c0, c1, c2;
    wire [3:0]  alu_result_raw;
    wire        carry_raw;
    wire        alu_zero_raw;
    wire        alu_neg_raw;
    wire [3:0]  adder_result;
    wire [3:0]  adder_or_and;

    // -----------------------------------------------------------------
    // Next-value computations
    // -----------------------------------------------------------------
    wire [1:0] op_reg_next = (state == S_RUN) && ((count & 10'h00F) == 10'h00F)
                             ? op_reg + 1
                             : op_reg;

    // -----------------------------------------------------------------
    // Count + opcode update
    //   - Count advances during S_RUN regardless of fault state
    //   - Opcode gets faulted when fault_sel points to it (23 or 24)
    // -----------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            count  <= 0;
            op_reg <= 2'b00;
        end else begin
            count <= (state == S_RUN) ? count + 1 : count;

            if (fault_en && fault_sel == 5'd23) begin
                op_reg <= {1'b0, fault_val};
            end else if (fault_en && fault_sel == 5'd24) begin
                op_reg <= {fault_val, 1'b0};
            end else begin
                op_reg <= op_reg_next;
            end
        end
    end

    // -----------------------------------------------------------------
    // PRPG (LFSR) - operand fault override applied per bit
    // -----------------------------------------------------------------
    lfsr #(.WIDTH(16), .SEED(LFSR_SEED)) prpg (
        .clk      (clk),
        .rst      (rst | (state == S_IDLE)),
        .enable   (lfsr_en),
        .q        (lfsr_q),
        .operand_A(),
        .operand_B()
    );

    assign lfsr_A_raw = lfsr_q[15:12];
    assign lfsr_B_raw = lfsr_q[11:8];

    // Per-bit fault MUX for A[3:0] and B[3:0]
    genvar gi;
    generate
        for (gi = 0; gi < 4; gi = gi + 1) begin : OPERAND_FAULT
            assign lfsr_A[gi] = (fault_en && fault_sel == 5'd1 + gi) ? fault_val
                                                                  : lfsr_A_raw[gi];
            assign lfsr_B[gi] = (fault_en && fault_sel == 5'd5 + gi) ? fault_val
                                                                  : lfsr_B_raw[gi];
        end
    endgenerate

    // -----------------------------------------------------------------
    // CUT (ALU) - thin wrapper that does operand routing and AND/OR path
    // -----------------------------------------------------------------
    alu_4bit dut (
        .A            (lfsr_A),
        .B            (lfsr_B),
        .op           (op_reg),
        .B0_eff       (B0_eff),
        .B1_eff       (B1_eff),
        .B2_eff       (B2_eff),
        .B3_eff       (B3_eff),
        .and_or_result(and_or_result),
        .result_in    (alu_result_raw),
        .zero         (alu_zero_raw),
        .negative     (alu_neg_raw)
    );

    // -----------------------------------------------------------------
    // Adder chain with per-net fault MUX
    //   The FA outputs drive s0_add..s3_add and c0..c2 (the "raw" nets)
    //   so those wires are always defined.  s0_actual..c2_actual are
    //   the MUX'd versions that downstream logic consumes.
    //   fault_sel 16..18  override c0, c1, c2
    //   fault_sel 19..22  override s0_add, s1_add, s2_add, s3_add
    // -----------------------------------------------------------------
    fi_fa fi_fa0 (.a(lfsr_A[0]), .b(B0_eff), .cin(1'b0),     .sum(s0_add), .cout(c0));
    fi_fa fi_fa1 (.a(lfsr_A[1]), .b(B1_eff), .cin(c0_actual), .sum(s1_add), .cout(c1));
    fi_fa fi_fa2 (.a(lfsr_A[2]), .b(B2_eff), .cin(c1_actual), .sum(s2_add), .cout(c2));
    fi_fa fi_fa3 (.a(lfsr_A[3]), .b(B3_eff), .cin(c2_actual), .sum(s3_add), .cout(carry_raw));

    assign s0_actual = (fault_en && fault_sel == 5'd19) ? fault_val : s0_add;
    assign s1_actual = (fault_en && fault_sel == 5'd20) ? fault_val : s1_add;
    assign s2_actual = (fault_en && fault_sel == 5'd21) ? fault_val : s2_add;
    assign s3_actual = (fault_en && fault_sel == 5'd22) ? fault_val : s3_add;
    assign c0_actual = (fault_en && fault_sel == 5'd16) ? fault_val : c0;
    assign c1_actual = (fault_en && fault_sel == 5'd17) ? fault_val : c1;
    assign c2_actual = (fault_en && fault_sel == 5'd18) ? fault_val : c2;

    // -----------------------------------------------------------------
    // Result mux: adder for ADD/SUB, AND/OR for those ops
    //   alu_result_raw has per-bit fault MUX
    // -----------------------------------------------------------------
    assign adder_result    = {s3_actual, s2_actual, s1_actual, s0_actual};
    assign adder_or_and    = (op_reg[1] == 1'b0) ? adder_result : and_or_result;
    assign alu_result_raw[0] = (fault_en && fault_sel == 5'd9)  ? fault_val : adder_or_and[0];
    assign alu_result_raw[1] = (fault_en && fault_sel == 5'd10) ? fault_val : adder_or_and[1];
    assign alu_result_raw[2] = (fault_en && fault_sel == 5'd11) ? fault_val : adder_or_and[2];
    assign alu_result_raw[3] = (fault_en && fault_sel == 5'd12) ? fault_val : adder_or_and[3];

    // -----------------------------------------------------------------
    // Output assignments (with fault MUX on carry/zero/negative)
    // -----------------------------------------------------------------
    assign alu_result = alu_result_raw;
    assign alu_carry  = (fault_en && fault_sel == 5'd13) ? fault_val : carry_raw;
    assign alu_zero   = (fault_en && fault_sel == 5'd14) ? fault_val : alu_zero_raw;
    assign alu_neg    = (fault_en && fault_sel == 5'd15) ? fault_val : alu_neg_raw;

    // -----------------------------------------------------------------
    // Response compactor (MISR) - 8-bit CUT response zero-extended
    // -----------------------------------------------------------------
    wire [15:0] misr_in = {8'h00, alu_neg, alu_zero, alu_carry, alu_result};

    misr #(.WIDTH(16), .SEED(MISR_SEED)) compactor (
        .clk   (clk),
        .rst   (rst | (state == S_IDLE)),
        .enable(misr_en),
        .din   (misr_in),
        .q     (signature)
    );

    // -----------------------------------------------------------------
    // Main FSM
    // -----------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            state   <= S_IDLE;
            lfsr_en <= 1'b0;
            misr_en <= 1'b0;
        end else begin
            case (state)
                S_IDLE: begin
                    lfsr_en <= 1'b0;
                    misr_en <= 1'b0;
                    if (start)
                        state <= S_RESET;
                end

                S_RESET: begin
                    lfsr_en <= 1'b0;
                    misr_en <= 1'b0;
                    state   <= S_RUN;
                end

                S_RUN: begin
                    lfsr_en <= 1'b1;
                    misr_en <= 1'b1;
                    if (count == (NUM_PATTERNS - 1))
                        state <= S_DONE;
                end

                S_DONE: begin
                    lfsr_en <= 1'b0;
                    misr_en <= 1'b0;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    assign bist_done = (state == S_DONE);
    assign bist_pass = bist_done && (signature == GOLDEN_SIG);
    assign bist_fail = bist_done && (signature != GOLDEN_SIG);

endmodule


//=============================================================================
// Full-adder submodule
//=============================================================================
module fi_fa (
    input  wire a,
    input  wire b,
    input  wire cin,
    output wire sum,
    output wire cout
);
    assign sum  = a ^ b ^ cin;
    assign cout = (a & b) | (b & cin) | (a & cin);
endmodule
