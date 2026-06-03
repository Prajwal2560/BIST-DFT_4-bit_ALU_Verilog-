//=============================================================================
// File:        tb_bist.v
// Module:      tb_bist
// Description: Self-checking testbench for the BIST engine. Uses the
//              design's built-in fault-injection port (fault_en, fault_sel,
//              fault_val) instead of procedural `force`/`release`, so
//              XSim runs at full speed (~1 ms total instead of 4 minutes).
//
//  Step 1  -  Run the BIST against a fault-free (golden) ALU and capture
//             the reference signature.
//  Step 2  -  For every stuck-at-0 and stuck-at-1 fault on every input,
//             output, and key internal node, set the fault-inject
//             interface, re-run the BIST, and compare.
//  Step 3  -  Tally detected / undetectable / total faults and print
//             the fault coverage as a percentage.
//=============================================================================
`timescale 1ns/1ps

module tb_bist;

    // -----------------------------------------------------------------
    // Clock and reset
    // -----------------------------------------------------------------
    reg clk = 0;
    always #5 clk = ~clk;            // 100 MHz

    reg rst;
    reg start;
    reg       fault_en;
    reg [4:0] fault_sel;
    reg       fault_val;

    wire        bist_done, bist_pass, bist_fail;
    wire [15:0] signature;

    // Wires for the test-access / debug ports (XSim requires the port
    // to be LISTED in the instantiation for the hierarchical path to
    // resolve - even if we don't connect it to anything in the TB).
    wire [3:0]  lfsr_A, lfsr_B;
    wire [3:0]  alu_result;
    wire        alu_carry, alu_zero, alu_neg;
    wire [1:0]  op_reg;

    // -----------------------------------------------------------------
    // DUT
    // -----------------------------------------------------------------
    bist_top #(
        .NUM_PATTERNS(64),                       // shorter = faster sim
        .GOLDEN_SIG  (16'h0000),                 // captured at runtime
        .LFSR_SEED   (16'hACE1),
        .MISR_SEED   (16'h0000)
    ) u_dut (
        .clk        (clk),
        .rst        (rst),
        .start      (start),
        .fault_en   (fault_en),
        .fault_sel  (fault_sel),
        .fault_val  (fault_val),
        .bist_done  (bist_done),
        .bist_pass  (bist_pass),
        .bist_fail  (bist_fail),
        .signature  (signature),
        .lfsr_A     (lfsr_A),
        .lfsr_B     (lfsr_B),
        .alu_result (alu_result),
        .alu_carry  (alu_carry),
        .alu_zero   (alu_zero),
        .alu_neg    (alu_neg),
        .op_reg     (op_reg)
    );

    // -----------------------------------------------------------------
    // Golden signature storage
    // -----------------------------------------------------------------
    reg [15:0] golden_signature;
    reg [15:0] last_signature;

    // -----------------------------------------------------------------
    // Task: run one full BIST pass.
    //   fault_en / fault_sel / fault_val are NOT modified here - the
    //   caller sets them before invoking run_bist.  This way the
    //   golden run and the 48 fault runs all use the same code path.
    // -----------------------------------------------------------------
    task run_bist;
        begin
            // Reset
            rst   = 1'b1;
            start = 1'b0;
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;
            @(posedge clk);

            // Kick off
            start = 1'b1;
            @(posedge clk);
            start = 1'b0;

            // Wait for completion
            wait (bist_done == 1'b1);
            @(posedge clk);
            #1;
            last_signature = signature;
        end
    endtask

    // -----------------------------------------------------------------
    // Fault list: each entry is (node_idx, name)
    // -----------------------------------------------------------------
    reg [127:0] node_names [0:23];
    integer     total_faults;
    integer     detected_faults;
    integer     node;
    integer     sa;
    reg         detected;
    reg         error_in_inject;

    initial begin
        node_names[0]  = "A[0]";
        node_names[1]  = "A[1]";
        node_names[2]  = "A[2]";
        node_names[3]  = "A[3]";
        node_names[4]  = "B[0]";
        node_names[5]  = "B[1]";
        node_names[6]  = "B[2]";
        node_names[7]  = "B[3]";
        node_names[8]  = "result[0]";
        node_names[9]  = "result[1]";
        node_names[10] = "result[2]";
        node_names[11] = "result[3]";
        node_names[12] = "carry";
        node_names[13] = "zero";
        node_names[14] = "negative";
        node_names[15] = "c0";
        node_names[16] = "c1";
        node_names[17] = "c2";
        node_names[18] = "s0_add";
        node_names[19] = "s1_add";
        node_names[20] = "s2_add";
        node_names[21] = "s3_add";
        node_names[22] = "op_reg[0]";
        node_names[23] = "op_reg[1]";
    end

    // -----------------------------------------------------------------
    // Main stimulus
    // -----------------------------------------------------------------
    initial begin
        $display("=================================================================");
        $display("  BIST / DFT PROJECT - 4-bit ALU stuck-at fault coverage run");
        $display("=================================================================");

        // ---------- 1. Capture golden signature ----------
        fault_en  = 1'b0;       // no fault for the golden run
        fault_sel = 5'd0;
        fault_val = 1'b0;
        run_bist;
        golden_signature = last_signature;
        $display("");
        $display("[GOLDEN]   BIST complete.  Golden MISR signature = 0x%04h",
                 golden_signature);

        // ---------- 2. Enumerate faults ----------
        total_faults     = 0;
        detected_faults  = 0;

        for (node = 0; node < 24; node = node + 1) begin
            for (sa = 0; sa <= 1; sa = sa + 1) begin
                total_faults = total_faults + 1;

                // Enable fault injection for this run
                fault_en  = 1'b1;
                fault_sel = node[4:0] + 5'd1;       // node is 0..23, fault_sel is 1..24
                fault_val = sa[0];

                // Run BIST
                run_bist;

                if (last_signature !== golden_signature) begin
                    detected = 1'b1;
                    detected_faults = detected_faults + 1;
                end else begin
                    detected = 1'b0;
                end

                $display("  Fault %02d:  %-12s SA%d  ->  sig=0x%04h  %s",
                         total_faults, node_names[node], sa,
                         last_signature,
                         detected ? "DETECTED" : "missed  ");
            end
        end

        // Disable fault
        fault_en = 1'b0;

        // ---------- 3. Report ----------
        $display("");
        $display("=================================================================");
        $display("  FAULT COVERAGE REPORT");
        $display("=================================================================");
        $display("  Total faults injected (single stuck-at, 24 nodes x 2) = %0d",
                 total_faults);
        $display("  Detected by BIST   = %0d", detected_faults);
        $display("  Missed / untestable= %0d", total_faults - detected_faults);
        $display("  Fault coverage     = %0.2f %%",
                 100.0 * detected_faults / total_faults);
        $display("=================================================================");

        if (detected_faults == total_faults)
            $display("  RESULT:  BIST engine achieves 100%% fault coverage.");
        else
            $display("  RESULT:  BIST engine detected %0d of %0d faults.",
                     detected_faults, total_faults);

        $finish;
    end

    // Safety: blow up if simulation runs too long (10 ms sim time)
    initial begin
        #10_000_000;
        $display("ERROR: simulation timeout");
        $finish;
    end

endmodule
