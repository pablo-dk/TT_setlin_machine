/*
 * Copyright (c) 2026 Pablo Martín Villanueva 
 * SPDX-License-Identifier: Apache-2.0
 */

// ============================================================================
// Tsetlin Machine Classifier for Tiny Tapeout
// ============================================================================
//
// A compact, synthesizable Tsetlin Machine (TM) binary classifier.
//
// Architecture:
//   - 4 binary input features
//   - 4 clauses: 2 positive polarity (vote FOR class 1),
//                2 negative polarity (vote AGAINST class 1)
//   - 8 literals per clause (positive + negative literal per feature)
//   - 32 Tsetlin Automata total, each a 4-bit saturating counter (0..15)
//   - Inclusion threshold = 8: state >= 8 means the literal is "included"
//
// Operation:
//   INFERENCE (ui_in[5]=0): Clauses AND their included literals.
//       Positive clauses vote +1, negative vote -1. Output = majority.
//   TRAINING  (ui_in[5]=1): Type I feedback reinforces same-polarity clauses;
//       Type II feedback breaks opposite-polarity clauses. One training step
//       per clock edge while train_mode is held high.
//
// I/O Mapping:
//   ui_in[3:0] = 4 binary features
//   ui_in[4]   = target class (training label)
//   ui_in[5]   = mode select: 0=inference, 1=train
//   ui_in[7:6] = unused
//   uo_out[0]  = predicted class
//   uo_out[7:1]= unused (tied low)
//
// ============================================================================

`default_nettype none
 
module tt_um_tsetlin_machine (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path  (unused)
    output wire [7:0] uio_out,  // IOs: Output path (unused)
    output wire [7:0] uio_oe,   // IOs: Enable path (unused)
    input  wire       ena,      // Always 1 when powered (ignored)
    input  wire       clk,      // Clock
    input  wire       rst_n     // Active-low reset
);
 
    // ========================================================================
    // Tie all unused outputs to zero (prevents synthesis warnings / latches)
    // ========================================================================
    assign uio_out    = 8'b0;
    assign uio_oe     = 8'b0;
    assign uo_out[7:1] = 7'b0;
 
    // Suppress unused-input warnings
    wire _unused = &{ena, ui_in[7:6], uio_in};
 
    // ========================================================================
    // Input Signal Mapping
    // ========================================================================
    wire [3:0] features;     // The 4 binary input features
    wire       target;       // Target class label for training
    wire       train_mode;   // 0 = inference, 1 = train
 
    assign features   = ui_in[3:0];
    assign target     = ui_in[4];
    assign train_mode = ui_in[5];
 
    // ========================================================================
    // Parameters
    // ========================================================================
    localparam STATE_BITS = 4;
    localparam [STATE_BITS-1:0] THRESHOLD  = 4'd8;  // Include literal if state >= 8
    localparam [STATE_BITS-1:0] STATE_MAX  = 4'd15;
    localparam [STATE_BITS-1:0] STATE_MIN  = 4'd0;
    localparam [STATE_BITS-1:0] INIT_STATE = 4'd8;  // Start at threshold boundary
 
    // ========================================================================
    // Tsetlin Automata State Registers (32 total)
    // ========================================================================
    //
    // Flat array indexed as:  ta[ clause*8 + feature*2 + polarity ]
    //
    //   clause   : 0..3  (0,1 = positive polarity; 2,3 = negative polarity)
    //   feature  : 0..3  (the four input features)
    //   polarity : 0 = positive literal (x_i), 1 = negative literal (~x_i)
    //
    reg [STATE_BITS-1:0] ta [0:31];
 
    // ========================================================================
    // Literal Values
    // ========================================================================
    //
    // For each feature we generate two literals:
    //   lit[f*2 + 0] = x_f          (positive literal)
    //   lit[f*2 + 1] = ~x_f         (negative literal)
    //
    wire [7:0] lit;
 
    assign lit[0] =  features[0];   // x0
    assign lit[1] = ~features[0];   // ~x0
    assign lit[2] =  features[1];   // x1
    assign lit[3] = ~features[1];   // ~x1
    assign lit[4] =  features[2];   // x2
    assign lit[5] = ~features[2];   // ~x2
    assign lit[6] =  features[3];   // x3
    assign lit[7] = ~features[3];   // ~x3
 
    // ========================================================================
    // Include Signals
    // ========================================================================
    //
    // An automaton "includes" its literal when its state >= THRESHOLD.
    //
    wire [31:0] inc;
 
    genvar g;
    generate
        for (g = 0; g < 32; g = g + 1) begin : gen_include
            assign inc[g] = (ta[g] >= THRESHOLD);
        end
    endgenerate
 
    // ========================================================================
    // Clause Computation (Combinational)
    // ========================================================================
    //
    // Each clause computes the AND of all its *included* literals.
    // A literal that is NOT included is treated as "don't care" (1'b1).
    //
    // clause_out[c] = AND over all l in {0..7}:
    //     if (inc[c*8+l]) then lit[l] else 1
    //
    wire [3:0] clause_out;
 
    genvar c, l;
    generate
        for (c = 0; c < 4; c = c + 1) begin : gen_clause
            // Compute each literal's contribution within this clause
            wire [7:0] term;
            for (l = 0; l < 8; l = l + 1) begin : gen_term
                // If included, the literal must be true; otherwise pass (1)
                assign term[l] = inc[c*8 + l] ? lit[l] : 1'b1;
            end
            // Clause output is the AND-reduction of all terms
            assign clause_out[c] = &term;
        end
    endgenerate
 
    // ========================================================================
    // Summation / Voting (Combinational)
    // ========================================================================
    //
    // Clauses 0, 1 have POSITIVE polarity → vote FOR class 1
    // Clauses 2, 3 have NEGATIVE polarity → vote AGAINST class 1
    //
    // vote_sum = (clause_out[0] + clause_out[1]) - (clause_out[2] + clause_out[3])
    //
    // Predicted class = 1 if positive votes strictly exceed negative votes.
    //
    wire [1:0] pos_votes;
    wire [1:0] neg_votes;
    wire       prediction;
 
    assign pos_votes  = {1'b0, clause_out[0]} + {1'b0, clause_out[1]};
    assign neg_votes  = {1'b0, clause_out[2]} + {1'b0, clause_out[3]};
    assign prediction = (pos_votes > neg_votes);
 
    assign uo_out[0] = prediction;
 
    // ========================================================================
    // Training Logic (Sequential — one update per clock edge)
    // ========================================================================
    //
    // The Tsetlin Machine uses two feedback types:
    //
    // TYPE I  — Applied to clauses whose polarity MATCHES the target.
    //   Purpose: strengthen clauses that correctly predict the target class.
    //   - If clause is active (output=1):
    //       * Literal is TRUE  → increment automaton (reinforce inclusion)
    //       * Literal is FALSE → decrement automaton (discourage inclusion)
    //   - If clause is inactive (output=0):
    //       * Decrement all automata in clause (push toward exclusion / forget)
    //
    // TYPE II — Applied to clauses whose polarity OPPOSES the target.
    //   Purpose: break clauses that incorrectly vote against the target.
    //   - If clause is active (output=1):
    //       * Literal is NOT included AND literal is FALSE →
    //         increment automaton (try to include a false literal to break clause)
    //
    // Clause polarity mapping:
    //   Clauses 0, 1 → positive polarity (matches target=1)
    //   Clauses 2, 3 → negative polarity (matches target=0)
    //
 
    integer ci, li;
 
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            // ----------------------------------------------------------------
            // Reset: initialize all 32 automata to INIT_STATE
            // ----------------------------------------------------------------
            for (ci = 0; ci < 4; ci = ci + 1) begin
                for (li = 0; li < 8; li = li + 1) begin
                    ta[ci * 8 + li] <= INIT_STATE;
                end
            end
        end else if (train_mode) begin
            // ----------------------------------------------------------------
            // Training: update all 32 automata in one clock cycle
            // ----------------------------------------------------------------
            for (ci = 0; ci < 4; ci = ci + 1) begin
                for (li = 0; li < 8; li = li + 1) begin
 
                    // Determine if this clause gets Type I or Type II feedback.
                    //   Positive-polarity clauses (ci < 2) match target=1.
                    //   Negative-polarity clauses (ci >= 2) match target=0.
 
                    if ((target && (ci < 2)) || (!target && (ci >= 2))) begin
                        // ====================================================
                        // TYPE I FEEDBACK (clause polarity matches target)
                        // ====================================================
                        if (clause_out[ci]) begin
                            // Clause is ACTIVE — reinforce correct pattern
                            if (lit[li]) begin
                                // Literal is true: reward inclusion (increment)
                                if (ta[ci*8 + li] < STATE_MAX)
                                    ta[ci*8 + li] <= ta[ci*8 + li] + 4'd1;
                            end else begin
                                // Literal is false: penalize inclusion (decrement)
                                if (ta[ci*8 + li] > STATE_MIN)
                                    ta[ci*8 + li] <= ta[ci*8 + li] - 4'd1;
                            end
                        end else begin
                            // Clause is INACTIVE — push all automata toward
                            // exclusion (forgetting / generalization pressure)
                            if (ta[ci*8 + li] > STATE_MIN)
                                ta[ci*8 + li] <= ta[ci*8 + li] - 4'd1;
                        end
 
                    end else begin
                        // ====================================================
                        // TYPE II FEEDBACK (clause polarity opposes target)
                        // ====================================================
                        //
                        // Only acts on ACTIVE clauses (they are voting wrong).
                        // Strategy: include a literal that is currently FALSE
                        // and NOT yet included, which will make the clause
                        // evaluate to 0 in the future (breaking it).
                        //
                        if (clause_out[ci] && !inc[ci*8 + li] && !lit[li]) begin
                            if (ta[ci*8 + li] < STATE_MAX)
                                ta[ci*8 + li] <= ta[ci*8 + li] + 4'd1;
                        end
                    end
 
                end // for li
            end // for ci
        end // train_mode
        // In inference mode (train_mode=0), automata states are held constant.
    end
 
endmodule