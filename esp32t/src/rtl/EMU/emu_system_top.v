// emu_system_top.v

module emu_system_top
(
    input               hclk,
    input               pclk,
    input               fclk, 
    input               xclk,
    input               reset_n,
    input               POWER_GOOD,
    
    input               customPaletteEna,
    input [63:0]        paletteBGIn,
    input [63:0]        paletteOBJ0In,
    input [63:0]        paletteOBJ1In,
    input [2:0]         gbc_color_temp,
    input               paletteOff,
    input               force_dmg,          // boot carts in DMG mode (async, quasi-static)
    input               sysctl_ready,       // MCU settings received: release the core (async)
    output              gbc_mode,
    output [63:0]       gpd,
    
    input               BTN_NODIAGONAL,
    input               BTN_A,
    input               BTN_B,
    input               BTN_DPAD_DOWN,
    input               BTN_DPAD_LEFT,
    input               BTN_DPAD_RIGHT,
    input               BTN_DPAD_UP,
    input               BTN_MENU,
    input               BTN_SEL,
    input               BTN_START,
    input               MENU_CLOSED,
    output              boot_rom_enabled,
    output  [15:0]      CART_A,
    output              CART_CLK,
    output              CART_CS,
    input   [7:0]       CART_D_IN,
    output  [7:0]       CART_D_OUT,
    output              CART_RD,
    output              CART_WR,
    output              CART_DATA_DIR_E,

    input               IR_RX,
    output              IR_LED,

    inout               LINK_CLK,
    output              LINK_CLK_DIR_LV,
    input               LINK_IN,
    output              LINK_OUT,

    output [15:0]       left,
    output [15:0]       right,

    output lcd_on_int,
    output lcd_off_overwrite,
    
    input               LCD_INIT_DONE,
    output              gb_lcd_clkena,
    output [14:0]       gb_lcd_data,
    output [1:0]        gb_lcd_mode,
    output              gb_lcd_on,
    output              gb_lcd_vsync,

    input               latched_cart_rst_n,
    output  wire        o_emulator_reset,   // core reset should be used to paint black screen

    // Chromatic save state
    input               ss_cmd_t,           // toggles once per command (xClk domain)
    input   [7:0]       ss_cmd_op,
    input   [7:0]       ss_cmd_seq,
    input   [7:0]       ss_cmd_arg,
    output              ss_br_req,          // PSRAM bridge (hClk side)
    output              ss_br_rnw,
    output  [22:0]      ss_br_addr,
    output  [63:0]      ss_br_wdata,
    input               ss_br_done,
    input   [63:0]      ss_br_rdata,
    output  [319:0]     ss_info,            // INFO block for the SPI link (quasi-static)
    output  [1:0]       ss_overlay          // on-screen indicator: 0 off, 1 OK, 2 error, 3 busy
);

    // FPGA version reported in INFO (keep in sync with system_monitor.sv)
    localparam [7:0] SS_FPGA_VER_MAJOR = 8'd18;
    localparam [7:0] SS_FPGA_VER_MINOR = 8'd15;
    localparam [7:0] SS_FORMAT_VERSION = 8'd1;
    localparam [23:0] SS_CORE_LEN      = 24'd50472;   // bytes written by gb_savestates



    // force_dmg comes from system_control (gClk domain): synchronize to hclk
    reg force_dmg_r1, force_dmg_r2;
    reg sysctl_ready_r1, sysctl_ready_r2;
    always @(posedge hclk) begin
        force_dmg_r1 <= force_dmg;
        force_dmg_r2 <= force_dmg_r1;
        sysctl_ready_r1 <= sysctl_ready;
        sysctl_ready_r2 <= sysctl_ready_r1;
    end

    parameter SRSIZE = 15;

    reg [SRSIZE-1:0] BTN_DPAD_DOWN_sr;
    reg [SRSIZE-1:0] BTN_DPAD_UP_sr;
    reg [SRSIZE-1:0] BTN_DPAD_LEFT_sr;
    reg [SRSIZE-1:0] BTN_DPAD_RIGHT_sr;

    reg [SRSIZE-1:0] BTN_START_sr;
    reg [SRSIZE-1:0] BTN_SEL_sr;
    reg [SRSIZE-1:0] BTN_B_sr;
    reg [SRSIZE-1:0] BTN_A_sr;

    reg BTN_DPAD_DOWN_filtered;
    reg BTN_DPAD_UP_filtered;
    reg BTN_DPAD_LEFT_filtered;
    reg BTN_DPAD_RIGHT_filtered;
    reg BTN_START_filtered;
    reg BTN_SEL_filtered;
    reg BTN_B_filtered;
    reg BTN_A_filtered;
    
    reg BTN_DPAD_DOWN_filtered_dir;
    reg BTN_DPAD_UP_filtered_dir;
    reg BTN_DPAD_LEFT_filtered_dir;
    reg BTN_DPAD_RIGHT_filtered_dir;

    always@(posedge pclk)
    begin
        BTN_DPAD_DOWN_sr <= {BTN_DPAD_DOWN_sr[SRSIZE-2:0], BTN_DPAD_DOWN&~BTN_MENU&MENU_CLOSED};
        BTN_DPAD_UP_sr <= {BTN_DPAD_UP_sr[SRSIZE-2:0], BTN_DPAD_UP&~BTN_MENU&MENU_CLOSED};
        BTN_DPAD_LEFT_sr <= {BTN_DPAD_LEFT_sr[SRSIZE-2:0], BTN_DPAD_LEFT&~BTN_MENU&MENU_CLOSED};
        BTN_DPAD_RIGHT_sr <= {BTN_DPAD_RIGHT_sr[SRSIZE-2:0], BTN_DPAD_RIGHT&~BTN_MENU&MENU_CLOSED};
        BTN_START_sr <= {BTN_START_sr [SRSIZE-2:0], BTN_START&~BTN_MENU&MENU_CLOSED};
        BTN_SEL_sr <= {BTN_SEL_sr [SRSIZE-2:0], BTN_SEL&~BTN_MENU&MENU_CLOSED};
        BTN_A_sr <= {BTN_A_sr [SRSIZE-2:0], BTN_A&~BTN_MENU&MENU_CLOSED};
        BTN_B_sr <= {BTN_B_sr [SRSIZE-2:0], BTN_B&~BTN_MENU&MENU_CLOSED};

        BTN_DPAD_DOWN_filtered <= &BTN_DPAD_DOWN_sr[SRSIZE-1:1];
        BTN_DPAD_UP_filtered <= &BTN_DPAD_UP_sr[SRSIZE-1:1];
        BTN_DPAD_LEFT_filtered <= &BTN_DPAD_LEFT_sr[SRSIZE-1:1];
        BTN_DPAD_RIGHT_filtered <= &BTN_DPAD_RIGHT_sr[SRSIZE-1:1];
        BTN_START_filtered <= &BTN_START_sr[SRSIZE-1:1];
        BTN_SEL_filtered <= &BTN_SEL_sr[SRSIZE-1:1];
        BTN_A_filtered <= &BTN_A_sr[SRSIZE-1:1];
        BTN_B_filtered <= &BTN_B_sr[SRSIZE-1:1];
        
        if (BTN_NODIAGONAL) begin
            BTN_DPAD_DOWN_filtered_dir  <= BTN_DPAD_DOWN_filtered  & ~BTN_DPAD_UP_filtered & ~BTN_DPAD_LEFT_filtered_dir & ~BTN_DPAD_RIGHT_filtered_dir;
            BTN_DPAD_UP_filtered_dir    <= BTN_DPAD_UP_filtered    & ~BTN_DPAD_DOWN_filtered & ~BTN_DPAD_LEFT_filtered_dir & ~BTN_DPAD_RIGHT_filtered_dir;
            BTN_DPAD_LEFT_filtered_dir  <= BTN_DPAD_LEFT_filtered  & ~BTN_DPAD_RIGHT_filtered & ~BTN_DPAD_UP_filtered_dir & ~BTN_DPAD_DOWN_filtered_dir;
            BTN_DPAD_RIGHT_filtered_dir <= BTN_DPAD_RIGHT_filtered & ~BTN_DPAD_LEFT_filtered & ~BTN_DPAD_UP_filtered_dir & ~BTN_DPAD_DOWN_filtered_dir;
        end else begin
            BTN_DPAD_DOWN_filtered_dir  <= BTN_DPAD_DOWN_filtered  & ~BTN_DPAD_UP_filtered;
            BTN_DPAD_UP_filtered_dir    <= BTN_DPAD_UP_filtered    & ~BTN_DPAD_DOWN_filtered;
            BTN_DPAD_LEFT_filtered_dir  <= BTN_DPAD_LEFT_filtered  & ~BTN_DPAD_RIGHT_filtered;
            BTN_DPAD_RIGHT_filtered_dir <= BTN_DPAD_RIGHT_filtered & ~BTN_DPAD_LEFT_filtered;
        end
        
    end

    wire [3:0] btn_key = {
        BTN_DPAD_DOWN_filtered_dir, 
        BTN_DPAD_UP_filtered_dir,
        BTN_DPAD_LEFT_filtered_dir, 
        BTN_DPAD_RIGHT_filtered_dir
    }; 
     
    wire [3:0] dpad_key = {
        BTN_START_filtered,
        BTN_SEL_filtered,
        BTN_B_filtered,
        BTN_A_filtered
    };

    reg [3:0] joy_din;
    wire [1:0] joy_p54;
    always@(posedge hclk)
    begin
        case(joy_p54)
            2'b00: joy_din <= (~btn_key) & (~dpad_key); 
            2'b01: joy_din <= ~dpad_key;
            2'b10: joy_din <= ~btn_key; 
            2'b11: joy_din <= 4'hF;
        endcase
    end

    wire wr;
    wire rd;
    wire [7:0] CART_DOUT;
    wire nCS;

    wire [7:0]  CART_DIN; 
    assign CART_DIN = CART_D_IN;

    wire cpu_speed;
    wire cpu_halt;
    wire cpu_stop;
    
    wire [7:0] CART_DIN_r1;
    wire [15:0] a;
    wire [2:0] TSTATEo;
    wire sleep_savestate;
    wire ss_hold;          // save state: keep the core paused
    wire ss_hold_reset;    // save state: extend the core reset (cartridge header capture)

    // Chromatic: rd/wr come combinationally from the CPU's opcode decode, which
    // starts at the cartridge data register (falling pclk edge, half a pclk before
    // hclk). Register them here: speedcontrol decides at clkdiv = 2, one hclk after
    // the last possible CPU step (ce / ce_2x), so the registered copy has the same
    // value there (see speedcontrol.vhd). Stock left this path unused (pause was
    // constant), so it was never timed.
    reg cart_act_r = 1'b0;
    always @(posedge hclk) cart_act_r <= rd | wr;

    speedcontrol u_speedcontrol
    (
        .clk_sys     (hclk),
        .pause       (sleep_savestate | ss_hold),
        .speedup     (1'b0),
        .cart_act    (cart_act_r),
        .DMA_on      (1'b0),
        .ce          (ce),
        .ce_2x       (ce_2x),
        .refresh     (),
        .ff_on       ()
    );

    wire sel_cram = a[15:13] == 3'b101;           // 8k cart ram at $a000
    wire cart_oe = (rd & ~a[15]) | (sel_cram & rd);



    reg gbreset;
    reg gbreset_ungated;
    reg CART_RST_r1;
    reg CART_RST_r2;
    reg ce_2x_r1;
    always@(posedge hclk)
        ce_2x_r1 <= ce_2x;


    // bring out the manufactured reset, will be used to generate black pixels
    assign o_emulator_reset = gbreset;

    always@(posedge hclk or negedge reset_n)
    begin
        if(~reset_n)
        begin
            gbreset <= 1'd1;
            gbreset_ungated <= 1'd1;
        end
        else
        begin
            // latched_cart_rst_n in "xClk" 75 MHz clock domain and was stretched
            // to 256 clock cycles.  This is sufficient to be detected in ~16MHz hclk
            // domain.  Use synchronization registers to avoid metastability. 
            //
            // CART_RST is pulled high ordinarily, pulled low by cartridge under certain 
            // circumstances. 
            ///
            // => using 3-state synchronizer = > safe to false path
            CART_RST_r1 <= latched_cart_rst_n;  
            CART_RST_r2 <= CART_RST_r1;
            // also held until the MCU settings arrived, so the boot ROM sees force_dmg
            gbreset_ungated <= (~LCD_INIT_DONE | ~sysctl_ready_r2) ? 1'b1 : (~CART_RST_r2 | ss_hold_reset);
            if(~ce_2x_r1 & ce_2x & ce)
                gbreset <= gbreset_ungated;
                
            if (MENU_CLOSED & BTN_MENU & BTN_A & BTN_B & BTN_START & BTN_SEL) gbreset <= 1'd1;
            
            if (~POWER_GOOD) gbreset <= 1'b1;
        end
    end




    
    wire DMA_on;
    wire hdma_active;

    // save state: cartridge bus override
    wire        ovr_en;
    wire [15:0] ovr_a;
    wire        ovr_rd, ovr_wr, ovr_cs, ovr_dir, ovr_phi;
    wire [7:0]  ovr_dout;

    cart u_cart
    (
       .hclk            (hclk           ),
       .pclk            (pclk           ),
       .ce              (ce             ),
       .ce_2x           (ce_2x          ),
       .gbreset         (gbreset        ), 
       .cpu_speed       (cpu_speed      ),
       .cpu_halt        (cpu_halt       ),
       .cpu_stop        (cpu_stop       ),
       .wr              (wr             ),
       .rd              (rd             ),
       .a               (a              ),
       .CART_DOUT       (CART_DOUT      ),
       .nCS             (nCS            ),
       .TSTATEo         (TSTATEo        ),
       .DMA_on          (DMA_on         ),
       .hdma_active     (hdma_active    ),
                                        
       .ovr_en          (ovr_en         ),
       .ovr_a           (ovr_a          ),
       .ovr_rd          (ovr_rd         ),
       .ovr_wr          (ovr_wr         ),
       .ovr_cs          (ovr_cs         ),
       .ovr_dir         (ovr_dir        ),
       .ovr_dout        (ovr_dout       ),
       .ovr_phi         (ovr_phi        ),
       .CART_A          (CART_A         ),
       .CART_CLK        (CART_CLK       ),
       .CART_CS         (CART_CS        ),
       .CART_D_IN       (CART_D_IN      ),
       .CART_D_OUT      (CART_D_OUT     ),
       .CART_RD         (CART_RD        ),
       .CART_WR         (CART_WR        ),
       .CART_DATA_DIR_E (CART_DATA_DIR_E),
       .CART_DIN_r1     (CART_DIN_r1    )
    );

    wire sc_int_clock2;
    wire serial_clk_in;
    wire serial_clk_out;
    wire serial_data_out;
    
    reg LINK_IN_r1;
    reg LINK_CLK_r1;
    reg serial_clk_out_r1;
    reg sc_int_clock2_r1;
    reg serial_data_out_r1;
    always@(posedge hclk)
    begin
        LINK_IN_r1         <= LINK_IN;
        LINK_CLK_r1        <= LINK_CLK;
        serial_clk_out_r1  <= serial_clk_out;
        sc_int_clock2_r1   <= sc_int_clock2;
        serial_data_out_r1 <= serial_data_out;
    end


    // when sc_int_clock2_r1 == 1'b1 , output => A->B
    assign LINK_CLK_DIR_LV = sc_int_clock2_r1; 

    assign LINK_CLK = sc_int_clock2_r1 ? serial_clk_out_r1 : 1'bZ;
    assign serial_clk_in = LINK_CLK_r1;

    wire serial_data_in = LINK_IN_r1;
    assign LINK_OUT = serial_data_out_r1;

    wire [63:0] SAVE_out_Din  ;
    wire [63:0] SAVE_out_Dout ;
    wire [25:0] SAVE_out_Adr  ;
    wire SAVE_out_rnw  ;                    
    wire SAVE_out_ena  ;                                    
    wire SAVE_out_done ; 
    
    wire [7:0]  SAVE_out_be;
    wire [63:0] SaveStateExt_Din;
    wire [9:0]  SaveStateExt_Adr;
    wire        SaveStateExt_wren;
    wire        SaveStateExt_rst;
    wire [63:0] SaveStateExt_Dout;
    wire        SaveStateExt_load;
    wire        gb_ss_busy;
    wire        gb_ss_reset;
    wire        ss_save_state;
    wire        ss_load_state;
    wire        ss_vsync_force;

    wire [15:0] snd_l;  
    wire [15:0] snd_r;  



    gb u_gb(
        .reset(gbreset),

        .clk_sys(hclk),
        .ce(ce),
        .ce_2x(ce_2x),

        .isGBC(1'd1),
        .real_cgb_boot(1'd0),
        .customPaletteEna(customPaletteEna),
        .paletteBGIn(paletteBGIn),
        .paletteOBJ0In(paletteOBJ0In),
        .paletteOBJ1In(paletteOBJ1In),
        .gbc_color_temp(gbc_color_temp),

        .paletteOff(paletteOff),
        .gbc_mode(gbc_mode),
        .gpd(gpd),

        // cartridge interface
        // can adress up to 1MB ROM
        .ext_bus_addr(a[14:0]),
        .ext_bus_a15(a[15]),
        .cart_rd(rd),
        .cart_wr(wr),
        .cart_do(CART_DIN_r1),
        .cart_di(CART_DOUT),
        .cart_oe(cart_oe),
        .TSTATEo(TSTATEo),
        .TSTATE1(TSTATE1),
        .TSTATE2(TSTATE2),
        .TSTATE3(TSTATE3),
        .TSTATE4(TSTATE4),
        // WRAM or Cart RAM CS
        .nCS(nCS),

        .cgb_boot_download(1'd0),
        .dmg_boot_download(1'd0),
        .ioctl_wr(1'd0),
        .ioctl_addr(25'd0),
        .ioctl_dout(16'd0),

        // Bootrom features
        .boot_rom_enabled(boot_rom_enabled),

        .boot_gba_en(1'd0),
        .fast_boot_en(1'd0),
        .force_dmg(force_dmg_r2),
        // audio
        .audio_l(snd_l),
        .audio_r(snd_r),

        // Megaduck?
        .megaduck(1'd0),

        .IR_RX(IR_RX),
        .IR_LED(IR_LED),

        // lcd interface
        .lcd_clkena(gb_lcd_clkena),
        .lcd_data(gb_lcd_data),
        //      .lcd_data_gb(),
        .lcd_mode(gb_lcd_mode),
        .lcd_on(gb_lcd_on),
        .lcd_vsync(gb_lcd_vsync),

        .joy_p54(joy_p54),
        .joy_din(joy_din),

        .lcd_on_int(lcd_on_int),
        .lcd_off_overwrite(lcd_off_overwrite),

        .speed(cpu_speed),   //GBC
        .cpu_stop(cpu_stop),
        .cpu_halt(cpu_halt),
        .DMA_on(DMA_on),
        .hdma_active(hdma_active),
        .gg_reset(1'd0),
        .gg_en(1'd0),
        .gg_code(129'd0),
        .gg_available(),

        //serial port
        .sc_int_clock2(sc_int_clock2),
        .serial_clk_in(serial_clk_in),
        .serial_clk_out(serial_clk_out),
        .serial_data_in(serial_data_in),
        .serial_data_out(serial_data_out),

        // savestates
        // PSRAM has no byte mask: always write the complete 64-bit header word
        .increaseSSHeaderCount(1'd1),
        // 512 byte slot, used for the CGB palettes (cart SRAM: ss_cart_engine)
        .cart_ram_size(8'd0),
        .save_state(ss_save_state),
        .load_state(ss_load_state),
        .savestate_number(2'd0),
        .sleep_savestate(sleep_savestate),

        .SaveStateExt_Din(SaveStateExt_Din),
        .SaveStateExt_Adr(SaveStateExt_Adr),
        .SaveStateExt_wren(SaveStateExt_wren),
        .SaveStateExt_rst(SaveStateExt_rst),
        .SaveStateExt_Dout(SaveStateExt_Dout),
        .SaveStateExt_load(SaveStateExt_load),

        .Savestate_CRAMAddr(),     
        .Savestate_CRAMRWrEn(),    
        .Savestate_CRAMWriteData(),
        .Savestate_CRAMReadData(8'd0),

        .SAVE_out_Din  (SAVE_out_Din ),    // data read from savestate
        .SAVE_out_Dout (SAVE_out_Dout),  // data written to savestate
        .SAVE_out_Adr  (SAVE_out_Adr ),    // all addresses are DWORD addresses!
        .SAVE_out_rnw  (SAVE_out_rnw ),     // read = 1, write = 0
        .SAVE_out_ena  (SAVE_out_ena ),     // one cycle high for each action
        .SAVE_out_be   (SAVE_out_be  ),
        .SAVE_out_done (SAVE_out_done),    // should be one cycle high when write is done or read value is valid

        .rewind_on(1'd0),
        .rewind_active(1'd0),

        .ss_vsync_force(ss_vsync_force),
        .ss_busy(gb_ss_busy),
        .ss_reset(gb_ss_reset)
    );
    
    audio_filter u_audio_filter
    (
       .reset    (~reset_n),
       .clk      (hclk),

       .core_l   (snd_l),
       .core_r   (snd_r),

       .filter_l (left),
       .filter_r (right)
    );
    
// ---------------------------------------------------------------------------
// Chromatic save state
// ---------------------------------------------------------------------------
    // cartridge engine <-> PSRAM bridge
    wire        eng_br_req, eng_br_rnw;
    wire [22:0] eng_br_addr;
    wire [63:0] eng_br_wdata;

    // Save state modules: synchronous reset in hclk. reset_n (memrst in top.v) is
    // generated in another clock domain and only used asynchronously by stock logic.
    reg [1:0] ss_rst_sync = 2'b11;
    always @(posedge hclk) ss_rst_sync <= {ss_rst_sync[0], ~reset_n};
    wire ss_rst = ss_rst_sync[1];

    // gb_savestates uses the bridge while it is busy, the cartridge engine otherwise
    wire br_sel_gb = gb_ss_busy;
    assign ss_br_req     = br_sel_gb ? SAVE_out_ena : eng_br_req;
    assign ss_br_rnw     = br_sel_gb ? SAVE_out_rnw : eng_br_rnw;
    assign ss_br_addr    = br_sel_gb ? {SAVE_out_Adr[20:0], 2'b00} : eng_br_addr;   // DWORD -> byte
    assign ss_br_wdata   = br_sel_gb ? SAVE_out_Din : eng_br_wdata;
    assign SAVE_out_done = br_sel_gb & ss_br_done;
    assign SAVE_out_Dout = ss_br_rdata;

    wire        eng_start, eng_abort, eng_busy, eng_done;
    wire [2:0]  eng_op;
    wire        hdr_valid, mapper_ok;
    wire [127:0] hdr_title;
    wire [7:0]  hdr_cart_type, hdr_rom_size, hdr_ram_size, hdr_chk, hdr_gchk_hi, hdr_gchk_lo;
    wire [2:0]  mapper_class;
    wire [17:0] cram_len;
    wire [7:0]  sh_ramg, sh_rom_lo;
    wire        sh_rom_hi, sh_mode;
    wire [3:0]  sh_ram_bank;
    wire [7:0]  st_state, st_err, st_seq, st_flags;

    ss_mbc_shadow u_ss_mbc_shadow
    (
        .clk               (hclk),
        .mapper_class      (mapper_class),
        .ovr_en            (ovr_en),
        .cart_wr_n         (CART_WR),
        .cart_a            (CART_A),
        .cart_d            (CART_D_OUT),
        .SaveStateBus_Din  (SaveStateExt_Din),
        .SaveStateBus_Adr  (SaveStateExt_Adr),
        .SaveStateBus_wren (SaveStateExt_wren),
        .SaveStateBus_rst  (SaveStateExt_rst),
        .SaveStateBus_Dout (SaveStateExt_Dout),
        .ss_reset          (gb_ss_reset),
        .ramg              (sh_ramg),
        .rom_lo            (sh_rom_lo),
        .rom_hi            (sh_rom_hi),
        .ram_bank          (sh_ram_bank),
        .mode              (sh_mode)
    );

    ss_cart_engine u_ss_cart_engine
    (
        .clk           (hclk),
        .rst           (ss_rst),
        .start         (eng_start),
        .op            (eng_op),
        .abort         (eng_abort),
        .busy          (eng_busy),
        .done          (eng_done),
        .sh_ramg       (sh_ramg),
        .sh_rom_lo     (sh_rom_lo),
        .sh_rom_hi     (sh_rom_hi),
        .sh_ram_bank   (sh_ram_bank),
        .sh_mode       (sh_mode),
        .ovr_en        (ovr_en),
        .ovr_a         (ovr_a),
        .ovr_rd        (ovr_rd),
        .ovr_wr        (ovr_wr),
        .ovr_cs        (ovr_cs),
        .ovr_dir       (ovr_dir),
        .ovr_dout      (ovr_dout),
        .ovr_phi       (ovr_phi),
        .cart_din      (CART_D_IN),
        .br_req        (eng_br_req),
        .br_rnw        (eng_br_rnw),
        .br_addr       (eng_br_addr),
        .br_wdata      (eng_br_wdata),
        .br_done       (~br_sel_gb & ss_br_done),
        .br_rdata      (ss_br_rdata),
        .hdr_valid     (hdr_valid),
        .hdr_title     (hdr_title),
        .hdr_cart_type (hdr_cart_type),
        .hdr_rom_size  (hdr_rom_size),
        .hdr_ram_size  (hdr_ram_size),
        .hdr_chk       (hdr_chk),
        .hdr_gchk_hi   (hdr_gchk_hi),
        .hdr_gchk_lo   (hdr_gchk_lo),
        .mapper_class  (mapper_class),
        .mapper_ok     (mapper_ok),
        .cram_len      (cram_len)
    );

    ss_ctrl u_ss_ctrl
    (
        .clk             (hclk),
        .rst             (ss_rst),
        .cmd_t           (ss_cmd_t),
        .cmd_op          (ss_cmd_op),
        .cmd_seq         (ss_cmd_seq),
        .cmd_arg         (ss_cmd_arg),
        .gbreset         (gbreset),
        .cart_ready      (POWER_GOOD),
        .sleep_savestate (sleep_savestate),
        .gb_ss_busy      (gb_ss_busy),
        .gb_ss_loaded    (SaveStateExt_load),
        .save_state      (ss_save_state),
        .load_state      (ss_load_state),
        .vsync_force     (ss_vsync_force),
        .ss_hold         (ss_hold),
        .hold_reset      (ss_hold_reset),
        .eng_start       (eng_start),
        .eng_op          (eng_op),
        .eng_abort       (eng_abort),
        .eng_busy        (eng_busy),
        .eng_done        (eng_done),
        .hdr_valid       (hdr_valid),
        .mapper_ok       (mapper_ok),
        .st_state        (st_state),
        .st_err          (st_err),
        .st_seq          (st_seq),
        .st_flags        (st_flags),
        .overlay         (ss_overlay)
    );

    // INFO block (byte i = ss_info[8*i +: 8]); byte 1 is replaced by the link status
    wire [23:0] cram_len24 = {6'd0, cram_len};
    assign ss_info = {
        8'h5C,                                                     // 39 end marker
        SS_FORMAT_VERSION,                                         // 38
        SS_CORE_LEN[23:16], SS_CORE_LEN[15:8], SS_CORE_LEN[7:0],   // 37..35 core length (LE)
        cram_len24[23:16], cram_len24[15:8], cram_len24[7:0],      // 34..32 cart RAM length (LE)
        hdr_title,                                                 // 31..16 title 0x134-0x143
        hdr_title[127:120],                                        // 15 CGB flag (0x143)
        hdr_gchk_lo,                                               // 14 0x14F
        hdr_gchk_hi,                                               // 13 0x14E
        hdr_chk,                                                   // 12 0x14D
        hdr_ram_size,                                              // 11 0x149
        hdr_rom_size,                                              // 10 0x148
        hdr_cart_type,                                             //  9 0x147
        {5'd0, mapper_class},                                      //  8
        SS_FPGA_VER_MINOR,                                         //  7
        SS_FPGA_VER_MAJOR,                                         //  6
        st_flags,                                                  //  5
        st_seq,                                                    //  4
        st_err,                                                    //  3
        st_state,                                                  //  2
        8'h00,                                                     //  1 (link status)
        8'hC5                                                      //  0 magic
    };

    
endmodule
