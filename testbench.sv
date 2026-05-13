////////////////////////////////////////////////////
// FILE 2: testbench.sv
// UVM environment for the AHB-Lite slave DUT
// transaction → sequences → driver → monitor →
// scoreboard → agent → env → tests → tb top
//
// KEY AHB DIFFERENCE FROM APB:
//   APB  — address + data in the same cycle
//   AHB  — address phase (cycle N) is pipelined with
//           the data phase of the previous transfer,
//           so the monitor must track the pipeline
//           internally, just like the DUT does.
////////////////////////////////////////////////////

`timescale 1ns / 1ps
`include "uvm_macros.svh"
import uvm_pkg::*;

// ===================================================================
//  TRANSACTION
// ===================================================================
class ahb_transaction extends uvm_sequence_item;

    // Stimulus fields
    rand bit        hwrite;
    rand bit [31:0] haddr;
    rand bit [31:0] hwdata;

    // Response fields (filled by monitor)
    bit [31:0] hrdata;
    bit        hresp;

    // -------------------------------------------------------
    // Constraints
    // -------------------------------------------------------
    // Valid addresses: 0x00, 0x04, 0x08, 0x0C (word-aligned, in range)
    // Invalid: misaligned or out-of-range — 20% of random traffic
    rand bit addr_err;
    constraint addr_err_dist_c { addr_err dist { 0 := 80, 1 := 20 }; }
    constraint addr_c {
        if (!addr_err)
            haddr inside { 32'h0000_0000, 32'h0000_0004,
                           32'h0000_0008, 32'h0000_000C };
        else
            haddr inside { 32'h0000_0001,   // misaligned
                           32'h0000_0002,   // misaligned
                           32'h0000_0010,   // out of range
                           32'hDEAD_BEEF }; // way out of range
    }

    function new(string name = "ahb_transaction");
        super.new(name);
    endfunction

    `uvm_object_utils_begin(ahb_transaction)
        `uvm_field_int(hwrite,  UVM_DEFAULT)
        `uvm_field_int(haddr,   UVM_DEFAULT)
        `uvm_field_int(hwdata,  UVM_DEFAULT)
        `uvm_field_int(hrdata,  UVM_DEFAULT)
        `uvm_field_int(hresp,   UVM_DEFAULT)
    `uvm_object_utils_end

    function string convert2string();
        if (hwrite)
            return $sformatf("WRITE addr=0x%08h wdata=0x%08h | HRESP=%0b",
                             haddr, hwdata, hresp);
        else
            return $sformatf("READ  addr=0x%08h rdata=0x%08h | HRESP=%0b",
                             haddr, hrdata, hresp);
    endfunction

endclass : ahb_transaction


// ===================================================================
//  SEQUENCES
// ===================================================================

// -------------------------------------------------------------------
// Base sequence — write/read helper tasks
// -------------------------------------------------------------------
class ahb_base_seq extends uvm_sequence #(ahb_transaction);
    `uvm_object_utils(ahb_base_seq)

    function new(string name = "ahb_base_seq");
        super.new(name);
    endfunction

    task do_write(bit [31:0] addr, bit [31:0] data);
        ahb_transaction t = ahb_transaction::type_id::create("wr");
        t.hwrite = 1'b1;
        t.haddr  = addr;
        t.hwdata = data;
        start_item(t);
        finish_item(t);
        `uvm_info("SEQ", $sformatf("Write addr=0x%08h data=0x%08h", addr, data), UVM_MEDIUM)
    endtask

    task do_read(bit [31:0] addr);
        ahb_transaction t = ahb_transaction::type_id::create("rd");
        t.hwrite = 1'b0;
        t.haddr  = addr;
        t.hwdata = 32'h0;
        start_item(t);
        finish_item(t);
        `uvm_info("SEQ", $sformatf("Read  addr=0x%08h", addr), UVM_MEDIUM)
    endtask

endclass : ahb_base_seq

// -------------------------------------------------------------------
// Write-Read sequence
// Writes all 4 registers then reads them back
// -------------------------------------------------------------------
class ahb_write_read_seq extends ahb_base_seq;
    `uvm_object_utils(ahb_write_read_seq)

    function new(string name = "ahb_write_read_seq");
        super.new(name);
    endfunction

    virtual task body();
        `uvm_info("SEQ", "=== Write-Read Sequence (all 4 registers) ===", UVM_LOW)
        // Write all 4 registers
        do_write(32'h00, 32'hDEAD_BEEF);
        do_write(32'h04, 32'hCAFE_BABE);
        do_write(32'h08, 32'h1234_5678);
        do_write(32'h0C, 32'hA5A5_A5A5);
        // Read them back
        do_read(32'h00);
        do_read(32'h04);
        do_read(32'h08);
        do_read(32'h0C);
        // Overwrite and verify individual registers
        do_write(32'h00, 32'h0000_0001);
        do_read (32'h00);
        do_write(32'h0C, 32'h8000_0000);
        do_read (32'h0C);
        // Verify other registers were not disturbed
        do_read(32'h04);
        do_read(32'h08);
    endtask

endclass : ahb_write_read_seq

// -------------------------------------------------------------------
// Error sequence
// Accesses invalid (misaligned / out-of-range) addresses → HRESP=ERROR
// -------------------------------------------------------------------
class ahb_error_seq extends ahb_base_seq;
    `uvm_object_utils(ahb_error_seq)

    function new(string name = "ahb_error_seq");
        super.new(name);
    endfunction

    virtual task body();
        `uvm_info("SEQ", "=== Error Sequence (invalid addresses) ===", UVM_LOW)
        do_write(32'h0000_0001, 32'hBAD0_0001);  // misaligned byte 1
        do_read (32'h0000_0001);
        do_write(32'h0000_0002, 32'hBAD0_0002);  // misaligned byte 2
        do_read (32'h0000_0002);
        do_write(32'h0000_0003, 32'hBAD0_0003);  // misaligned byte 3
        do_read (32'h0000_0003);
        do_write(32'h0000_0010, 32'hBAD0_0010);  // out of range
        do_read (32'h0000_0010);
        do_write(32'hDEAD_BEEF, 32'hBAD0_DEAD);  // way out of range
        do_read (32'hDEAD_BEEF);
    endtask

endclass : ahb_error_seq

// -------------------------------------------------------------------
// Reset sequence
// After reset all registers should read back 0
// -------------------------------------------------------------------
class ahb_reset_seq extends ahb_base_seq;
    `uvm_object_utils(ahb_reset_seq)

    function new(string name = "ahb_reset_seq");
        super.new(name);
    endfunction

    virtual task body();
        `uvm_info("SEQ", "=== Reset Check Sequence ===", UVM_LOW)
        do_read(32'h00);
        do_read(32'h04);
        do_read(32'h08);
        do_read(32'h0C);
    endtask

endclass : ahb_reset_seq

// -------------------------------------------------------------------
// Back-to-back sequence
// Issues transfers with no idle gap between them.
// Exercises the AHB pipeline: address phase of transfer N+1 overlaps
// the data phase of transfer N.
// -------------------------------------------------------------------
class ahb_back2back_seq extends ahb_base_seq;
    `uvm_object_utils(ahb_back2back_seq)

    function new(string name = "ahb_back2back_seq");
        super.new(name);
    endfunction

    virtual task body();
        `uvm_info("SEQ", "=== Back-to-Back Sequence (pipeline stress) ===", UVM_LOW)
        // Four consecutive writes to four different registers
        do_write(32'h00, 32'h1111_1111);
        do_write(32'h04, 32'h2222_2222);
        do_write(32'h08, 32'h3333_3333);
        do_write(32'h0C, 32'h4444_4444);
        // Immediate reads — all values should be visible
        do_read(32'h00);
        do_read(32'h04);
        do_read(32'h08);
        do_read(32'h0C);
        // Interleaved write-read-write-read
        do_write(32'h00, 32'hAAAA_BBBB);
        do_read (32'h00);
        do_write(32'h04, 32'hCCCC_DDDD);
        do_read (32'h04);
    endtask

endclass : ahb_back2back_seq

// -------------------------------------------------------------------
// Boundary data sequence
// Writes corner-case bit patterns and reads each back
// -------------------------------------------------------------------
class ahb_boundary_data_seq extends ahb_base_seq;
    `uvm_object_utils(ahb_boundary_data_seq)

    function new(string name = "ahb_boundary_data_seq");
        super.new(name);
    endfunction

    virtual task body();
        `uvm_info("SEQ", "=== Boundary Data Sequence ===", UVM_LOW)
        do_write(32'h00, 32'hFFFF_FFFF); do_read(32'h00);  // all ones
        do_write(32'h00, 32'h0000_0000); do_read(32'h00);  // all zeros
        do_write(32'h00, 32'h5555_5555); do_read(32'h00);  // alternating 0101
        do_write(32'h00, 32'hAAAA_AAAA); do_read(32'h00);  // alternating 1010
        do_write(32'h00, 32'h0000_0001); do_read(32'h00);  // LSB only
        do_write(32'h00, 32'h8000_0000); do_read(32'h00);  // MSB only
        // Same corner cases on reg[3]
        do_write(32'h0C, 32'hFFFF_FFFF); do_read(32'h0C);
        do_write(32'h0C, 32'h0000_0000); do_read(32'h0C);
    endtask

endclass : ahb_boundary_data_seq

// -------------------------------------------------------------------
// Walking ones/zeros sequence
// Shifts a single '1' bit through all 32 positions on every register.
// Then repeats with walking zeros (all ones with one bit cleared).
// Catches stuck-at faults on individual data lines and address decode.
// -------------------------------------------------------------------
class ahb_walking_ones_seq extends ahb_base_seq;
    `uvm_object_utils(ahb_walking_ones_seq)

    // Valid register addresses
    localparam bit [31:0] REGS [4] = '{32'h00, 32'h04, 32'h08, 32'h0C};

    function new(string name = "ahb_walking_ones_seq");
        super.new(name);
    endfunction

    virtual task body();
        `uvm_info("SEQ", "=== Walking Ones/Zeros Sequence ===", UVM_LOW)
        foreach (REGS[r]) begin
            // Walking ones: 00000001, 00000002, 00000004, ... 80000000
            for (int b = 0; b < 32; b++) begin
                do_write(REGS[r], 32'h1 << b);
                do_read (REGS[r]);
            end
            // Walking zeros: FFFFFFFE, FFFFFFFD, FFFFFFFB, ... 7FFFFFFF
            for (int b = 0; b < 32; b++) begin
                do_write(REGS[r], ~(32'h1 << b));
                do_read (REGS[r]);
            end
        end
    endtask

endclass : ahb_walking_ones_seq

// -------------------------------------------------------------------
// Register non-interference sequence
// Writes a unique value to each register, then after every write
// reads ALL four registers to confirm no other register was disturbed.
// Catches address-decode bugs where a write hits multiple registers.
// -------------------------------------------------------------------
class ahb_reg_noninterference_seq extends ahb_base_seq;
    `uvm_object_utils(ahb_reg_noninterference_seq)

    function new(string name = "ahb_reg_noninterference_seq");
        super.new(name);
    endfunction

    virtual task body();
        `uvm_info("SEQ", "=== Register Non-Interference Sequence ===", UVM_LOW)

        // Phase 1: clear all registers
        do_write(32'h00, 32'h0000_0000);
        do_write(32'h04, 32'h0000_0000);
        do_write(32'h08, 32'h0000_0000);
        do_write(32'h0C, 32'h0000_0000);

        // Phase 2: write reg[0] only, read all four — only reg[0] should change
        do_write(32'h00, 32'hDEAD_0000);
        do_read(32'h00); do_read(32'h04); do_read(32'h08); do_read(32'h0C);

        // Phase 3: write reg[1] only, read all four
        do_write(32'h04, 32'hDEAD_0004);
        do_read(32'h00); do_read(32'h04); do_read(32'h08); do_read(32'h0C);

        // Phase 4: write reg[2] only, read all four
        do_write(32'h08, 32'hDEAD_0008);
        do_read(32'h00); do_read(32'h04); do_read(32'h08); do_read(32'h0C);

        // Phase 5: write reg[3] only, read all four
        do_write(32'h0C, 32'hDEAD_000C);
        do_read(32'h00); do_read(32'h04); do_read(32'h08); do_read(32'h0C);

        // Phase 6: overwrite all with distinct patterns and verify
        do_write(32'h00, 32'hAAAA_0000);
        do_write(32'h04, 32'hBBBB_0004);
        do_write(32'h08, 32'hCCCC_0008);
        do_write(32'h0C, 32'hDDDD_000C);
        do_read(32'h00); do_read(32'h04); do_read(32'h08); do_read(32'h0C);
    endtask

endclass : ahb_reg_noninterference_seq

// -------------------------------------------------------------------
// Random sequence
// -------------------------------------------------------------------
class ahb_random_seq extends ahb_base_seq;
    `uvm_object_utils(ahb_random_seq)

    int unsigned num_txns = 20;

    function new(string name = "ahb_random_seq");
        super.new(name);
    endfunction

    virtual task body();
        ahb_transaction t;
        `uvm_info("SEQ", "=== Random Sequence ===", UVM_LOW)
        repeat (num_txns) begin
            t = ahb_transaction::type_id::create("t");
            assert(t.randomize()) else `uvm_fatal("SEQ", "Randomization failed");
            start_item(t);
            finish_item(t);
        end
    endtask

endclass : ahb_random_seq


// ===================================================================
//  DRIVER
//
//  AHB-Lite transfer state machine — two phases per transfer:
//
//  CYCLE N   (Address phase):
//    Drive: HSEL=1, HADDR, HWRITE, HTRANS=NONSEQ, HBURST=SINGLE, HSIZE=word
//    Slave latches these into its pipeline registers at this posedge
//
//  CYCLE N+1 (Data phase):
//    Drive: HWDATA (for writes), HSEL=0, HTRANS=IDLE
//    Slave performs operation using latched regs + HWDATA
//    Slave drives HRDATA (for reads) combinationally
//    Poll HREADY — hold until slave is done (wait states)
//    Capture: HRDATA, HRESP
// ===================================================================
class ahb_driver extends uvm_driver #(ahb_transaction);
    `uvm_component_utils(ahb_driver)

    virtual ahb_if vif;

    function new(string name = "ahb_driver", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db #(virtual ahb_if)::get(this, "", "vif", vif))
            `uvm_fatal("DRV", "Cannot get virtual interface from config_db")
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_transaction tc;
        idle_bus();

        forever begin
            seq_item_port.get_next_item(tc);
            drive_transfer(tc);
            seq_item_port.item_done();
        end
    endtask

    // Drive all outputs to safe idle values
    task idle_bus();
        @(vif.driver_cb);
        vif.driver_cb.HSEL      <= 1'b0;
        vif.driver_cb.HADDR     <= 32'h0;
        vif.driver_cb.HWRITE    <= 1'b0;
        vif.driver_cb.HSIZE     <= 3'b010;   // word
        vif.driver_cb.HBURST    <= 3'b000;   // SINGLE
        vif.driver_cb.HTRANS    <= 2'b00;    // IDLE
        vif.driver_cb.HMASTLOCK <= 1'b0;
        vif.driver_cb.HWDATA    <= 32'h0;
    endtask

    // Full AHB single transfer: Address phase → Data phase → Idle
    task drive_transfer(ahb_transaction tc);

        // ---- ADDRESS PHASE (Cycle N) ----
        // Master presents address, direction, and transfer type.
        // Slave will latch these into its pipeline registers at this edge.
        @(vif.driver_cb);
        vif.driver_cb.HSEL      <= 1'b1;
        vif.driver_cb.HADDR     <= tc.haddr;
        vif.driver_cb.HWRITE    <= tc.hwrite;
        vif.driver_cb.HSIZE     <= 3'b010;   // word
        vif.driver_cb.HBURST    <= 3'b000;   // SINGLE
        vif.driver_cb.HTRANS    <= 2'b10;    // NONSEQ

        `uvm_info("DRV", $sformatf("ADDR_PHASE %s addr=0x%08h",
            tc.hwrite ? "WRITE" : "READ", tc.haddr), UVM_HIGH)

        // ---- DATA PHASE (Cycle N+1) ----
        // Drive HWDATA (master → slave for writes).
        // End the transfer: next address phase is IDLE.
        // Slave performs the operation this cycle.
        @(vif.driver_cb);
        vif.driver_cb.HWDATA    <= tc.hwdata;
        vif.driver_cb.HSEL      <= 1'b0;
        vif.driver_cb.HTRANS    <= 2'b00;    // IDLE

        // Poll HREADY — slave inserts wait states by holding HREADY=0
        while (!vif.driver_cb.HREADY) begin
            `uvm_info("DRV", "Wait state — HREADY=0", UVM_HIGH)
            @(vif.driver_cb);
        end

        // Capture response (HRDATA is combinational; HRESP reflects addr validity)
        tc.hrdata = vif.driver_cb.HRDATA;
        tc.hresp  = vif.driver_cb.HRESP;

        `uvm_info("DRV", $sformatf("DATA_PHASE %s addr=0x%08h rdata=0x%08h HRESP=%0b",
            tc.hwrite ? "WRITE" : "READ",
            tc.haddr, tc.hrdata, tc.hresp), UVM_MEDIUM)

    endtask

endclass : ahb_driver


// ===================================================================
//  MONITOR
//
//  AHB is pipelined, so the monitor must maintain its own pipeline
//  register — exactly like the DUT does — to correlate address-phase
//  info with the data-phase response one cycle later.
//
//  At every posedge:
//    1. If there was a valid address phase last cycle (mon_valid)
//       and HREADY=1 now → data phase is complete, emit transaction.
//    2. Update mon_valid / mon_haddr / mon_hwrite from the CURRENT
//       address-phase signals (for use next cycle).
//
//  The two steps must happen in this order to avoid the "current
//  address phase" overwriting data needed for "current data phase".
// ===================================================================
class ahb_monitor extends uvm_monitor;
    `uvm_component_utils(ahb_monitor)

    virtual ahb_if                        vif;
    uvm_analysis_port #(ahb_transaction)  ap;

    function new(string name = "ahb_monitor", uvm_component parent = null);
        super.new(name, parent);
        ap = new("ap", this);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db #(virtual ahb_if)::get(this, "", "vif", vif))
            `uvm_fatal("MON", "Cannot get virtual interface from config_db")
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_transaction t;

        // Internal pipeline register — mirrors dph_* in the DUT
        logic        mon_valid;
        logic [31:0] mon_haddr;
        logic        mon_hwrite;

        mon_valid = 1'b0;

        forever begin
            @(vif.monitor_cb);

            // ---------------------------------------------------
            // STEP 1 — DATA PHASE: capture completed transaction
            // If the previous address phase was active (mon_valid)
            // and the slave has asserted HREADY, the transfer is done.
            // ---------------------------------------------------
            if (mon_valid && vif.monitor_cb.HREADY) begin
                t = ahb_transaction::type_id::create("mon_t");
                t.haddr  = mon_haddr;
                t.hwrite = mon_hwrite;
                t.hwdata = vif.monitor_cb.HWDATA;   // what master drove
                t.hrdata = vif.monitor_cb.HRDATA;   // what slave returned
                t.hresp  = vif.monitor_cb.HRESP;

                `uvm_info("MON", $sformatf("Captured: %s", t.convert2string()), UVM_MEDIUM)
                ap.write(t);
            end

            // ---------------------------------------------------
            // STEP 2 — ADDRESS PHASE: latch for the next cycle
            // Only advance the pipeline when HREADY=1 (same rule as DUT)
            // ---------------------------------------------------
            if (vif.monitor_cb.HREADY) begin
                mon_valid  = vif.monitor_cb.HSEL &&
                             (vif.monitor_cb.HTRANS == 2'b10 ||  // NONSEQ
                              vif.monitor_cb.HTRANS == 2'b11);   // SEQ
                mon_haddr  = vif.monitor_cb.HADDR;
                mon_hwrite = vif.monitor_cb.HWRITE;
            end
        end
    endtask

endclass : ahb_monitor


// ===================================================================
//  SCOREBOARD
//  Reference model: 4 x 32-bit register file
//  Checks HRESP and read data against a software shadow copy.
// ===================================================================
class ahb_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(ahb_scoreboard)

    uvm_analysis_imp #(ahb_transaction, ahb_scoreboard) recv;

    // Shadow register file — 4 x 32-bit
    logic [31:0] shadow_reg [0:3];

    int unsigned pass_cnt;
    int unsigned fail_cnt;

    function new(string name = "ahb_scoreboard", uvm_component parent = null);
        super.new(name, parent);
        recv     = new("recv", this);
        pass_cnt = 0;
        fail_cnt = 0;
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        foreach (shadow_reg[i]) shadow_reg[i] = 32'h0;
    endfunction

    virtual function void write(input ahb_transaction t);
        bit          exp_hresp;
        logic [31:0] exp_hrdata;
        logic [1:0]  reg_idx;
        bit          addr_valid;

        `uvm_info("SCO", $sformatf("Checking: %s", t.convert2string()), UVM_MEDIUM)

        // -------------------------------------------------------
        // Expected HRESP: address must be word-aligned and in range
        //   Valid range: 0x00–0x0C with bits [1:0]==00 and [31:4]==0
        // -------------------------------------------------------
        addr_valid = (t.haddr[31:4] == 28'h0) && (t.haddr[1:0] == 2'b00);
        exp_hresp  = ~addr_valid;

        if (t.hresp !== exp_hresp) begin
            `uvm_error("SCO", $sformatf(
                "HRESP FAIL addr=0x%08h : got=%0b exp=%0b",
                t.haddr, t.hresp, exp_hresp))
            fail_cnt++;
        end else begin
            `uvm_info("SCO", $sformatf(
                "HRESP PASS addr=0x%08h : HRESP=%0b", t.haddr, t.hresp), UVM_LOW)
            pass_cnt++;
        end

        // -------------------------------------------------------
        // No data check for error transfers
        // -------------------------------------------------------
        if (exp_hresp) return;

        reg_idx = t.haddr[3:2];

        if (t.hwrite) begin
            // ---- WRITE: update shadow register ----
            shadow_reg[reg_idx] = t.hwdata;
            `uvm_info("SCO", $sformatf(
                "WRITE  reg[%0d] addr=0x%08h data=0x%08h → shadow=0x%08h",
                reg_idx, t.haddr, t.hwdata, shadow_reg[reg_idx]), UVM_LOW)

        end else begin
            // ---- READ: check HRDATA against shadow ----
            exp_hrdata = shadow_reg[reg_idx];

            if (t.hrdata === exp_hrdata) begin
                `uvm_info("SCO", $sformatf(
                    "READ   PASS reg[%0d] addr=0x%08h : got=0x%08h exp=0x%08h",
                    reg_idx, t.haddr, t.hrdata, exp_hrdata), UVM_LOW)
                pass_cnt++;
            end else begin
                `uvm_error("SCO", $sformatf(
                    "READ   FAIL reg[%0d] addr=0x%08h : got=0x%08h exp=0x%08h",
                    reg_idx, t.haddr, t.hrdata, exp_hrdata))
                fail_cnt++;
            end
        end

    endfunction

    virtual function void report_phase(uvm_phase phase);
        `uvm_info("SCO", $sformatf(
            "\n\n========================================\n  AHB SCOREBOARD SUMMARY\n  PASSED : %0d\n  FAILED : %0d\n========================================\n",
            pass_cnt, fail_cnt), UVM_NONE)
        if (fail_cnt > 0)
            `uvm_error("SCO", "*** VERIFICATION FAILED ***")
        else
            `uvm_info("SCO",  "*** VERIFICATION PASSED ***", UVM_NONE)
    endfunction

endclass : ahb_scoreboard


// ===================================================================
//  AGENT
// ===================================================================
class ahb_agent extends uvm_agent;
    `uvm_component_utils(ahb_agent)

    ahb_driver                       drv;
    ahb_monitor                      mon;
    uvm_sequencer #(ahb_transaction) seqr;

    function new(string name = "ahb_agent", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        drv  = ahb_driver ::type_id::create("drv",  this);
        mon  = ahb_monitor::type_id::create("mon",  this);
        seqr = uvm_sequencer #(ahb_transaction)::type_id::create("seqr", this);
    endfunction

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        drv.seq_item_port.connect(seqr.seq_item_export);
    endfunction

endclass : ahb_agent


// ===================================================================
//  ENVIRONMENT
// ===================================================================
class ahb_env extends uvm_env;
    `uvm_component_utils(ahb_env)

    ahb_agent      agent;
    ahb_scoreboard scoreboard;

    function new(string name = "ahb_env", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        agent      = ahb_agent     ::type_id::create("agent",      this);
        scoreboard = ahb_scoreboard::type_id::create("scoreboard", this);
    endfunction

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        agent.mon.ap.connect(scoreboard.recv);
    endfunction

endclass : ahb_env


// ===================================================================
//  TESTS
// ===================================================================

// Base test — builds the env, prints topology
class ahb_base_test extends uvm_test;
    `uvm_component_utils(ahb_base_test)
    ahb_env env;

    function new(string name = "ahb_base_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        env = ahb_env::type_id::create("env", this);
    endfunction

    virtual function void end_of_elaboration_phase(uvm_phase phase);
        uvm_top.print_topology();
    endfunction
endclass

// -------------------------------------------------------------------
// Full regression: reset → write/read → error → back2back → boundary
//                  → walking ones/zeros → non-interference → random
// -------------------------------------------------------------------
class ahb_full_test extends ahb_base_test;
    `uvm_component_utils(ahb_full_test)

    function new(string name = "ahb_full_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_reset_seq                rst_seq;
        ahb_write_read_seq           wr_seq;
        ahb_error_seq                err_seq;
        ahb_back2back_seq            b2b_seq;
        ahb_boundary_data_seq        bnd_seq;
        ahb_walking_ones_seq         walk_seq;
        ahb_reg_noninterference_seq  ni_seq;
        ahb_random_seq               rnd_seq;

        phase.raise_objection(this);
        `uvm_info("TEST", "=== AHB-Lite Full Regression Test ===", UVM_NONE)

        rst_seq  = ahb_reset_seq               ::type_id::create("rst_seq");
        wr_seq   = ahb_write_read_seq          ::type_id::create("wr_seq");
        err_seq  = ahb_error_seq               ::type_id::create("err_seq");
        b2b_seq  = ahb_back2back_seq           ::type_id::create("b2b_seq");
        bnd_seq  = ahb_boundary_data_seq       ::type_id::create("bnd_seq");
        walk_seq = ahb_walking_ones_seq        ::type_id::create("walk_seq");
        ni_seq   = ahb_reg_noninterference_seq ::type_id::create("ni_seq");
        rnd_seq  = ahb_random_seq              ::type_id::create("rnd_seq");
        rnd_seq.num_txns = 20;

        rst_seq .start(env.agent.seqr);
        wr_seq  .start(env.agent.seqr);
        err_seq .start(env.agent.seqr);
        b2b_seq .start(env.agent.seqr);
        bnd_seq .start(env.agent.seqr);
        walk_seq.start(env.agent.seqr);
        ni_seq  .start(env.agent.seqr);
        rnd_seq .start(env.agent.seqr);

        #200;
        phase.drop_objection(this);
    endtask
endclass

// -------------------------------------------------------------------
// Write-Read only
// -------------------------------------------------------------------
class ahb_wr_test extends ahb_base_test;
    `uvm_component_utils(ahb_wr_test)

    function new(string name = "ahb_wr_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_write_read_seq seq;
        phase.raise_objection(this);
        `uvm_info("TEST", "=== AHB Write-Read Test ===", UVM_NONE)
        seq = ahb_write_read_seq::type_id::create("seq");
        seq.start(env.agent.seqr);
        #50;
        phase.drop_objection(this);
    endtask
endclass

// -------------------------------------------------------------------
// Error / HRESP only
// -------------------------------------------------------------------
class ahb_error_test extends ahb_base_test;
    `uvm_component_utils(ahb_error_test)

    function new(string name = "ahb_error_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_error_seq seq;
        phase.raise_objection(this);
        `uvm_info("TEST", "=== AHB Error Test ===", UVM_NONE)
        seq = ahb_error_seq::type_id::create("seq");
        seq.start(env.agent.seqr);
        #50;
        phase.drop_objection(this);
    endtask
endclass

// -------------------------------------------------------------------
// Back-to-back / pipeline stress
// -------------------------------------------------------------------
class ahb_back2back_test extends ahb_base_test;
    `uvm_component_utils(ahb_back2back_test)

    function new(string name = "ahb_back2back_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_back2back_seq seq;
        phase.raise_objection(this);
        `uvm_info("TEST", "=== AHB Back-to-Back Test ===", UVM_NONE)
        seq = ahb_back2back_seq::type_id::create("seq");
        seq.start(env.agent.seqr);
        #50;
        phase.drop_objection(this);
    endtask
endclass

// -------------------------------------------------------------------
// Boundary data values
// -------------------------------------------------------------------
class ahb_boundary_data_test extends ahb_base_test;
    `uvm_component_utils(ahb_boundary_data_test)

    function new(string name = "ahb_boundary_data_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_boundary_data_seq seq;
        phase.raise_objection(this);
        `uvm_info("TEST", "=== AHB Boundary Data Test ===", UVM_NONE)
        seq = ahb_boundary_data_seq::type_id::create("seq");
        seq.start(env.agent.seqr);
        #50;
        phase.drop_objection(this);
    endtask
endclass

// -------------------------------------------------------------------
// Walking ones/zeros — all 4 registers
// -------------------------------------------------------------------
class ahb_walking_ones_test extends ahb_base_test;
    `uvm_component_utils(ahb_walking_ones_test)

    function new(string name = "ahb_walking_ones_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_walking_ones_seq seq;
        phase.raise_objection(this);
        `uvm_info("TEST", "=== AHB Walking Ones/Zeros Test ===", UVM_NONE)
        seq = ahb_walking_ones_seq::type_id::create("seq");
        seq.start(env.agent.seqr);
        #50;
        phase.drop_objection(this);
    endtask
endclass

// -------------------------------------------------------------------
// Register non-interference
// -------------------------------------------------------------------
class ahb_reg_noninterference_test extends ahb_base_test;
    `uvm_component_utils(ahb_reg_noninterference_test)

    function new(string name = "ahb_reg_noninterference_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_reg_noninterference_seq seq;
        phase.raise_objection(this);
        `uvm_info("TEST", "=== AHB Register Non-Interference Test ===", UVM_NONE)
        seq = ahb_reg_noninterference_seq::type_id::create("seq");
        seq.start(env.agent.seqr);
        #50;
        phase.drop_objection(this);
    endtask
endclass

// -------------------------------------------------------------------
// Random only
// -------------------------------------------------------------------
class ahb_random_test extends ahb_base_test;
    `uvm_component_utils(ahb_random_test)

    function new(string name = "ahb_random_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction

    virtual task run_phase(uvm_phase phase);
        ahb_random_seq seq;
        phase.raise_objection(this);
        `uvm_info("TEST", "=== AHB Random Test ===", UVM_NONE)
        seq = ahb_random_seq::type_id::create("seq");
        seq.num_txns = 30;
        seq.start(env.agent.seqr);
        #100;
        phase.drop_objection(this);
    endtask
endclass


// ===================================================================
//  TOP-LEVEL TESTBENCH MODULE
// ===================================================================
module tb;

    // Clock and reset
    logic HCLK;
    logic HRESETn;

    initial HCLK = 0;
    always #5 HCLK = ~HCLK;  // 100 MHz

    // Interface
    ahb_if dut_if (.HCLK(HCLK), .HRESETn(HRESETn));

    // DUT
    ahb_slave dut (.ahb(dut_if));

    // Reset: hold low for 5 cycles, then release
    initial begin
        HRESETn = 1'b0;
        repeat(5) @(posedge HCLK);
        HRESETn = 1'b1;
    end

    // Waveform dump
    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb);
    end

    // UVM config + run
    initial begin
        uvm_config_db #(virtual ahb_if)::set(
            null, "uvm_test_top.env.agent.*", "vif", dut_if);
        run_test("ahb_full_test");
    end

endmodule : tb
