////////////////////////////////////////////////////
// FILE 1: design.sv
// AHB-Lite Slave DUT + Interface
//
// AHB-Lite is a simplified AHB with a single master.
// It introduces pipelining and bursts — the two core
// concepts that lead directly into AXI4.
//
// KEY DIFFERENCE FROM APB:
//   APB  — address and data happen in the same transfer
//   AHB  — address phase of transfer N+1 overlaps the
//           data phase of transfer N (pipelined)
////////////////////////////////////////////////////

`timescale 1ns / 1ps

// ===================================================================
//  INTERFACE
// ===================================================================
interface ahb_if (input logic HCLK, input logic HRESETn);

    // ---------------------------------------------------------------
    // AHB-Lite signals
    // ---------------------------------------------------------------

    // --- Address/Control phase (driven by master) ---
    logic        HSEL;       // Slave select
    logic [31:0] HADDR;      // Address
    logic        HWRITE;     // 1=Write, 0=Read
    logic [2:0]  HSIZE;      // Transfer size: 000=byte 001=halfword 010=word
    logic [2:0]  HBURST;     // Burst type (see AHB_BURST_* parameters below)
    logic [1:0]  HTRANS;     // Transfer type (see AHB_TRANS_* parameters below)
    logic        HMASTLOCK;  // Locked transfer (not used in lite)

    // --- Data phase (driven by master on write) ---
    logic [31:0] HWDATA;     // Write data

    // --- Response (driven by slave) ---
    logic [31:0] HRDATA;     // Read data
    logic        HREADY;     // 1=transfer complete, 0=insert wait state
    logic        HRESP;      // 0=OKAY, 1=ERROR

    // ---------------------------------------------------------------
    // HTRANS encoding — what kind of transfer is this?
    // ---------------------------------------------------------------
    // IDLE   : master is not performing a transfer (bus idle)
    // BUSY   : master is in a burst but pausing (inserting idle beat)
    // NONSEQ : first beat of a burst, or a single transfer
    // SEQ    : subsequent beats of a burst (address increments automatically)
    // ---------------------------------------------------------------
    localparam HTRANS_IDLE   = 2'b00;
    localparam HTRANS_BUSY   = 2'b01;
    localparam HTRANS_NONSEQ = 2'b10;
    localparam HTRANS_SEQ    = 2'b11;

    // ---------------------------------------------------------------
    // HBURST encoding — what burst pattern?
    // ---------------------------------------------------------------
    // SINGLE : one transfer only
    // INCR   : incrementing burst, undefined length
    // WRAP4  : 4-beat wrapping burst
    // INCR4  : 4-beat incrementing burst
    // WRAP8  : 8-beat wrapping burst
    // INCR8  : 8-beat incrementing burst
    // WRAP16 : 16-beat wrapping burst
    // INCR16 : 16-beat incrementing burst
    // ---------------------------------------------------------------
    localparam HBURST_SINGLE = 3'b000;
    localparam HBURST_INCR   = 3'b001;
    localparam HBURST_WRAP4  = 3'b010;
    localparam HBURST_INCR4  = 3'b011;
    localparam HBURST_WRAP8  = 3'b100;
    localparam HBURST_INCR8  = 3'b101;
    localparam HBURST_WRAP16 = 3'b110;
    localparam HBURST_INCR16 = 3'b111;

    // ---------------------------------------------------------------
    // HRESP encoding
    // ---------------------------------------------------------------
    localparam HRESP_OKAY  = 1'b0;
    localparam HRESP_ERROR = 1'b1;

    // ---------------------------------------------------------------
    // Driver clocking block
    // Outputs driven by the master (testbench), inputs sampled from slave
    // ---------------------------------------------------------------
    clocking driver_cb @(posedge HCLK);
        default input #1 output #1;
        output HSEL;
        output HADDR;
        output HWRITE;
        output HSIZE;
        output HBURST;
        output HTRANS;
        output HMASTLOCK;
        output HWDATA;
        input  HRDATA;
        input  HREADY;
        input  HRESP;
    endclocking

    // ---------------------------------------------------------------
    // Monitor clocking block — observes everything
    // ---------------------------------------------------------------
    clocking monitor_cb @(posedge HCLK);
        default input #1 output #1;
        input HSEL;
        input HADDR;
        input HWRITE;
        input HSIZE;
        input HBURST;
        input HTRANS;
        input HMASTLOCK;
        input HWDATA;
        input HRDATA;
        input HREADY;
        input HRESP;
    endclocking

    modport DRIVER  (clocking driver_cb,  input HCLK, HRESETn);
    modport MONITOR (clocking monitor_cb, input HCLK, HRESETn);
    modport slave   (input  HSEL, HADDR, HWRITE, HSIZE, HBURST,
                            HTRANS, HMASTLOCK, HWDATA,
                     output HRDATA, HREADY, HRESP,
                     input  HCLK, HRESETn);

endinterface : ahb_if


// ===================================================================
//  DUT — AHB-Lite Slave
//
//  A small register file with 4 x 32-bit registers:
//    0x00 → reg[0]
//    0x04 → reg[1]
//    0x08 → reg[2]
//    0x0C → reg[3]
//
//  Any access outside 0x00–0x0C returns HRESP=ERROR.
//
//  KEY CONCEPT — PIPELINING:
//  AHB separates each transfer into two phases:
//
//    Cycle 1 (Address phase):
//      Master drives HADDR, HWRITE, HTRANS, HBURST, HSIZE
//      Slave registers these — it now knows what's coming
//
//    Cycle 2 (Data phase):
//      Master drives HWDATA (if write) — this is the actual data
//      Slave performs the operation and drives HRDATA (if read)
//      Slave asserts HREADY=1 when done (or 0 to insert wait states)
//
//  This means at any clock edge, the slave is simultaneously:
//    - Executing the DATA phase of the PREVIOUS transfer
//    - Registering the ADDRESS phase of the NEXT transfer
//
//  That pipeline overlap is what makes AHB faster than APB and is
//  exactly the same concept as AXI4 channels operating in parallel.
// ===================================================================
module ahb_slave (ahb_if.slave ahb);

    // ---------------------------------------------------------------
    // Register file — 4 words
    // ---------------------------------------------------------------
    localparam NUM_REGS  = 4;
    localparam ADDR_MASK = 32'hFFFF_FFFC;  // word-align address

    logic [31:0] regfile [0:NUM_REGS-1];

    // ---------------------------------------------------------------
    // Pipeline registers
    // Capture address-phase signals so they are available during
    // the data phase one cycle later
    // ---------------------------------------------------------------
    logic        dph_hsel;    // data-phase: slave was selected
    logic [31:0] dph_haddr;   // data-phase: address being accessed
    logic        dph_hwrite;  // data-phase: direction
    logic [1:0]  dph_htrans;  // data-phase: transfer type
    logic        dph_valid;   // data-phase: transfer is actually active

    // ---------------------------------------------------------------
    // Address decode helpers (combinational, based on pipeline regs)
    // ---------------------------------------------------------------
    logic [1:0]  reg_idx;     // which register (0-3)
    logic        addr_valid;  // address is within the register file

    assign reg_idx   = dph_haddr[3:2];               // word index from bits [3:2]
    assign addr_valid = (dph_haddr[31:4] == 28'h0) &&// upper bits must be 0
                        (dph_haddr[1:0]  == 2'b00);  // must be word-aligned

    // ---------------------------------------------------------------
    // HREADY / HRESP — always-ready slave (no wait states)
    // HRESP=ERROR only when address is invalid during data phase
    // ---------------------------------------------------------------
    assign ahb.HREADY = 1'b1;  // extend to 0 here to insert wait states
    assign ahb.HRESP  = (dph_valid && !addr_valid) ? 1'b1 : 1'b0;

    // ---------------------------------------------------------------
    // Pipeline stage — latch address phase on every active HREADY
    // This is the core of AHB pipelining
    // ---------------------------------------------------------------
    always_ff @(posedge ahb.HCLK or negedge ahb.HRESETn) begin
        if (!ahb.HRESETn) begin
            dph_hsel   <= 1'b0;
            dph_haddr  <= 32'h0;
            dph_hwrite <= 1'b0;
            dph_htrans <= 2'b00;
        end else if (ahb.HREADY) begin
            // Only advance the pipeline when the current data phase completes
            dph_hsel   <= ahb.HSEL;
            dph_haddr  <= ahb.HADDR;
            dph_hwrite <= ahb.HWRITE;
            dph_htrans <= ahb.HTRANS;
        end
    end

    // A data-phase transfer is valid when:
    //   - slave was selected in the address phase
    //   - transfer type was NONSEQ or SEQ (not IDLE or BUSY)
    assign dph_valid = dph_hsel &&
                       (dph_htrans == 2'b10 || dph_htrans == 2'b11);

    // ---------------------------------------------------------------
    // Write logic — data phase
    // HWDATA is valid NOW (driven by master this cycle)
    // dph_haddr/dph_hwrite tell us what the master decided last cycle
    // ---------------------------------------------------------------
    always_ff @(posedge ahb.HCLK or negedge ahb.HRESETn) begin
        if (!ahb.HRESETn) begin
            for (int i = 0; i < NUM_REGS; i++)
                regfile[i] <= 32'h0;
        end else if (dph_valid && dph_hwrite && addr_valid) begin
            regfile[reg_idx] <= ahb.HWDATA;
        end
    end

    // ---------------------------------------------------------------
    // Read logic — combinational, data phase
    // ---------------------------------------------------------------
    always_comb begin
        if (dph_valid && !dph_hwrite && addr_valid)
            ahb.HRDATA = regfile[reg_idx];
        else
            ahb.HRDATA = 32'h0000_0000;
    end

endmodule : ahb_slave
