// ss_ctrl.v
//
// Chromatic save state: control state machine (hClk domain).
//
// * Boot: whenever the emulator core is in reset and a cartridge is ready,
//   read the cartridge header and put the mapper into its power-on state
//   (ss_cart_engine OP_HDR + OP_INIT). The core reset is extended until done.
// * Commands from the MCU (ss_spi_link SSCMD, crossed in with a toggle):
//     1 SAVE   : core state -> PSRAM (gb_savestates), cart SRAM -> PSRAM, mapper restore
//     2 LOAD   : PSRAM -> core state, PSRAM -> cart SRAM, mapper restore
//     3 CLEAR  : back to IDLE, clear error and indicator
//     4 NOTIFY : arg = on-screen indicator (0 off, 1 OK, 2 error, 3 busy)
//   The image in PSRAM is read/written by the MCU over the SPI link.
// * Status (state, err, seq, flags) is published through INFO.

module ss_ctrl #(
    parameter integer CLK_HZ = 16777216
)
(
    input               clk,            // hClk
    input               rst,

    // command (from xClk domain)
    input               cmd_t,
    input       [7:0]   cmd_op,
    input       [7:0]   cmd_seq,
    input       [7:0]   cmd_arg,

    // emulator core
    input               gbreset,
    input               cart_ready,
    input               sleep_savestate,
    input               gb_ss_busy,
    input               gb_ss_loaded,   // pulse: state loaded successfully
    output reg          save_state = 1'b0,
    output reg          load_state = 1'b0,
    output reg          vsync_force = 1'b0,
    output reg          ss_hold = 1'b0, // pause the core
    output              hold_reset,     // extend the core reset (boot capture)

    // cartridge engine
    output reg          eng_start = 1'b0,
    output reg  [2:0]   eng_op = 3'd0,
    output reg          eng_abort = 1'b0,
    input               eng_busy,
    input               eng_done,
    input               hdr_valid,
    input               mapper_ok,

    // status
    output reg  [7:0]   st_state = 8'd0,
    output reg  [7:0]   st_err = 8'd0,
    output reg  [7:0]   st_seq = 8'd0,
    output      [7:0]   st_flags,
    output reg  [1:0]   overlay = 2'd0  // 0 off, 1 OK (green), 2 error (red), 3 busy (amber)
);

    localparam [2:0] OP_HDR = 3'd1, OP_INIT = 3'd2, OP_SAVE = 3'd3, OP_LOAD = 3'd4, OP_RESTORE = 3'd5;

    localparam [7:0] ST_IDLE = 8'd0, ST_SAVING = 8'd1, ST_SAVED = 8'd2,
                     ST_LOADING = 8'd3, ST_LOADED = 8'd4, ST_ERROR = 8'd7;

    localparam [7:0] E_OK = 8'd0, E_NOCART = 8'd1, E_NOHDR = 8'd2, E_UNSUPPORTED = 8'd3,
                     E_PAUSE_TIMEOUT = 8'd4, E_BAD_STATE = 8'd5, E_BUSY = 8'd6, E_ABORTED = 8'd7,
                     E_TIMEOUT = 8'd8;

    localparam [31:0] T_VSYNC   = CLK_HZ / 25;      // force a vsync every 40 ms while waiting
    localparam [31:0] T_PAUSE   = CLK_HZ / 2;       // 500 ms to reach the paused state
    localparam [31:0] T_OP      = CLK_HZ * 2;       // 2 s for any other phase
    localparam [31:0] T_SHOW    = CLK_HZ * 2;       // show OK/error for 2 s
    localparam [31:0] T_BUSYMAX = CLK_HZ * 20;      // busy indicator safety timeout

    // ------------------------------------------------------------------ command CDC
    reg [2:0] cmd_sync = 3'd0;
    wire      cmd_new  = cmd_sync[2] ^ cmd_sync[1];

    // ------------------------------------------------------------------ boot capture
    reg boot_done = 1'b0;
    reg gbreset_q = 1'b0;
    assign hold_reset = cart_ready & ~boot_done;

    // ------------------------------------------------------------------ main FSM
    localparam F_IDLE      = 4'd0,
               F_BOOT_HDR  = 4'd1,
               F_BOOT_INIT = 4'd2,
               F_SV_REQ    = 4'd3,
               F_SV_SLEEP  = 4'd4,
               F_SV_CORE   = 4'd5,
               F_SV_CRAM   = 4'd6,
               F_RESTORE   = 4'd7,
               F_LD_REQ    = 4'd8,
               F_LD_BUSY   = 4'd9,
               F_LD_DONE   = 4'd10,
               F_LD_CRAM   = 4'd11,
               F_ENG_WAIT  = 4'd12;

    reg [3:0]  f = F_IDLE;
    reg [3:0]  f_after;          // next state after F_ENG_WAIT
    reg [31:0] timer = 32'd0;
    reg [31:0] vtimer = 32'd0;
    reg        loading = 1'b0;
    reg        loaded_seen = 1'b0;
    reg [31:0] ovl_timer = 32'd0;

    assign st_flags = {3'd0, ~boot_done, ss_hold, mapper_ok, cart_ready, hdr_valid};

    task fail(input [7:0] code);
        begin
            st_state <= ST_ERROR;
            st_err   <= code;
            ss_hold  <= 1'b0;
            overlay  <= 2'd2;
            ovl_timer <= 32'd0;
            f        <= F_IDLE;
        end
    endtask

    task start_eng(input [2:0] o, input [3:0] next);
        begin
            eng_op    <= o;
            eng_start <= 1'b1;
            f_after   <= next;
            timer     <= 32'd0;
            f         <= F_ENG_WAIT;
        end
    endtask

    always @(posedge clk) begin
        cmd_sync    <= {cmd_sync[1:0], cmd_t};
        gbreset_q   <= gbreset;
        save_state  <= 1'b0;
        load_state  <= 1'b0;
        vsync_force <= 1'b0;
        eng_start   <= 1'b0;
        eng_abort   <= 1'b0;

        if (timer != 32'hFFFFFFFF) timer <= timer + 32'd1;

        // indicator timeouts
        if (ovl_timer != 32'hFFFFFFFF) ovl_timer <= ovl_timer + 32'd1;
        if ((overlay == 2'd1 || overlay == 2'd2) && ovl_timer >= T_SHOW) overlay <= 2'd0;
        if (overlay == 2'd3 && ovl_timer >= T_BUSYMAX) overlay <= 2'd0;

        if (rst) begin
            f         <= F_IDLE;
            boot_done <= 1'b0;
            ss_hold   <= 1'b0;
            st_state  <= ST_IDLE;
            st_err    <= E_OK;
            overlay   <= 2'd0;
            eng_abort <= 1'b1;
        end else begin
            // a new core reset requires a new header capture
            if (gbreset & ~gbreset_q)
                boot_done <= 1'b0;

            // NOTIFY / CLEAR are accepted in any state
            if (cmd_new) begin
                st_seq <= cmd_seq;
                if (cmd_op == 8'd4) begin
                    overlay   <= cmd_arg[1:0];
                    ovl_timer <= 32'd0;
                end
                if (cmd_op == 8'd3 && f == F_IDLE) begin
                    st_state <= ST_IDLE;
                    st_err   <= E_OK;
                    overlay  <= 2'd0;
                end
            end

            case (f)
            // ----------------------------------------------------------
            F_IDLE: begin
                ss_hold <= 1'b0;
                if (~boot_done & gbreset & cart_ready & ~eng_busy) begin
                    start_eng(OP_HDR, F_BOOT_HDR);
                end else if (cmd_new && (cmd_op == 8'd1 || cmd_op == 8'd2)) begin
                    loading     <= (cmd_op == 8'd2);
                    loaded_seen <= 1'b0;
                    overlay     <= 2'd3;
                    ovl_timer   <= 32'd0;
                    st_err      <= E_OK;
                    if (~cart_ready)
                        fail(E_NOCART);
                    else if (gbreset | ~boot_done | ~hdr_valid)
                        fail(E_NOHDR);
                    else if (~mapper_ok)
                        fail(E_UNSUPPORTED);
                    else if (cmd_op == 8'd1) begin
                        st_state <= ST_SAVING;
                        f        <= F_SV_REQ;
                    end else begin
                        st_state <= ST_LOADING;
                        f        <= F_LD_REQ;
                    end
                end
            end

            // ---------------------------------------------------------- boot
            F_BOOT_HDR: begin
                // header captured: put the mapper into its power-on state
                start_eng(OP_INIT, F_BOOT_INIT);
            end
            F_BOOT_INIT: begin
                boot_done <= 1'b1;
                f         <= F_IDLE;
            end

            // ---------------------------------------------------------- save
            F_SV_REQ: begin
                save_state <= 1'b1;            // gb_statemanager detects the rising edge
                timer      <= 32'd0;
                vtimer     <= 32'd0;
                f          <= F_SV_SLEEP;
            end
            F_SV_SLEEP: begin
                vtimer <= vtimer + 32'd1;
                if (sleep_savestate) begin
                    ss_hold <= 1'b1;           // keep the core paused after the engine releases it
                    timer   <= 32'd0;
                    f       <= F_SV_CORE;
                end else if (timer >= T_PAUSE) begin
                    fail(E_PAUSE_TIMEOUT);
                end else if (vtimer >= T_VSYNC) begin
                    vsync_force <= 1'b1;       // LCD off: no vsync would ever come
                    vtimer      <= 32'd0;
                end
            end
            F_SV_CORE: begin
                if (~gb_ss_busy)
                    start_eng(OP_SAVE, F_RESTORE);
                else if (timer >= T_OP)
                    fail(E_TIMEOUT);
            end

            // ---------------------------------------------------------- load
            F_LD_REQ: begin
                ss_hold    <= 1'b1;
                load_state <= 1'b1;
                timer      <= 32'd0;
                f          <= F_LD_BUSY;
            end
            F_LD_BUSY: begin
                if (gb_ss_busy) begin
                    timer <= 32'd0;
                    f     <= F_LD_DONE;
                end else if (timer >= T_PAUSE)
                    fail(E_PAUSE_TIMEOUT);
            end
            F_LD_DONE: begin
                if (gb_ss_loaded) loaded_seen <= 1'b1;
                if (~gb_ss_busy) begin
                    if (loaded_seen | gb_ss_loaded)
                        f <= F_LD_CRAM;
                    else
                        fail(E_BAD_STATE);     // header mismatch: nothing was changed
                end else if (timer >= T_OP)
                    fail(E_TIMEOUT);
            end
            F_LD_CRAM: begin
                // one cycle after ss_reset so the mapper shadow holds the loaded values
                start_eng(OP_LOAD, F_RESTORE);
            end

            // ---------------------------------------------------------- common
            F_RESTORE: begin
                start_eng(OP_RESTORE, F_IDLE);
                // st_state is updated when the restore completes (F_ENG_WAIT)
            end

            F_ENG_WAIT: begin
                if (eng_done) begin
                    f <= f_after;
                    if (f_after == F_IDLE && eng_op == OP_RESTORE) begin
                        ss_hold  <= 1'b0;
                        st_state <= loading ? ST_LOADED : ST_SAVED;
                    end
                end else if (timer >= T_OP && ~eng_start) begin
                    eng_abort <= 1'b1;
                    if (eng_op == OP_HDR || eng_op == OP_INIT) begin
                        boot_done <= 1'b1;     // do not block the core forever
                        f         <= F_IDLE;
                    end else
                        fail(E_TIMEOUT);
                end
            end

            default: f <= F_IDLE;
            endcase

            // core reset while a save/load is in progress
            if (gbreset && f != F_IDLE && f != F_BOOT_HDR && f != F_BOOT_INIT &&
                !(f == F_ENG_WAIT && (eng_op == OP_HDR || eng_op == OP_INIT))) begin
                eng_abort <= 1'b1;
                fail(E_ABORTED);
            end
        end
    end

endmodule
