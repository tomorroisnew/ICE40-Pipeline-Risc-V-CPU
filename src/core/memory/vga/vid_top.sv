/*
 * vid_top.v
 *
 * Top-level for the video module
 *
 * vim: ts=4 sw=4
 *
 * Copyright (C) 2021  Sylvain Munaut <tnt@246tNt.com>
 * SPDX-License-Identifier: CERN-OHL-P-2.0
 *
 * MODIFIED on 2026-12-27 for https://github.com/tomorroisnew/ICE40-Pipeline-Risc-V-CPU
 * The original is projects/riscv_doom/rtl/vid_top.v
 * in https://github.com/smunaut/ice40-playground
 * Changes:
 * - 800x600 at 56 Hz, made with an 18 MHz clock: half the pixel clock. Each of the 320x200
 *   pixels is 2 wide and 3 high, with a black border left and right
 * - No palette and no dithering: a byte is a colour, 3 bits red, 3 green, 2 blue
 * - VGA pins instead of HDMI, both sync signals are 1 during the pulse
 * - A pipelined Wishbone port with STALL_O and SEL_I, and byte addresses
 * - vs_in_vbl has a reset, and default_nettype is set back at the end
 */

`default_nettype none

module vid_top (
	// Video output
	output reg  [3:0] vga_r,
	output reg  [3:0] vga_g,
	output reg  [3:0] vga_b,
	output reg        vga_hs,
	output reg        vga_vs,

	// Wishbone, pipelined. ADR_I[16] = 0: the picture, 1: the status
	input  wire [16:0] ADR_I,
	input  wire [31:0] DAT_I,
	input  wire [ 3:0] SEL_I,
	input  wire        WE_I,
	input  wire        CYC_I,
	input  wire        STB_I,
	output wire [31:0] DAT_O,
	output reg         ACK_O,
	output wire        STALL_O,

	// Clock / Reset
	input  wire        clk,
	input  wire        rst
);

	// Signals
	// -------

	// Frame Buffer
	wire [13:0] fb_v_addr_0;
	wire [31:0] fb_v_data_1;
	wire        fb_v_re_0;
	wire [13:0] fb_a_addr_0;
	wire [31:0] fb_a_rdata_1;
	wire [31:0] fb_a_wdata_0;
	wire [ 3:0] fb_a_wmsk_0;
	wire        fb_a_we_0;
	wire        fb_a_rdy_0;

	// Timing gen
	wire        tg_hsync_0;
	wire        tg_vsync_0;
	wire        tg_active_0;
	wire        tg_h_first_0;
	wire        tg_h_last_0;
	wire        tg_v_first_0;
	wire        tg_v_last_0;

	// Video status
	reg  [15:0] vs_frame_cnt;
	reg         vs_in_vbl;

	// Pixel pipeline
	reg         pp_active_1;
	reg  [15:0] pp_addr_base_1;
	reg  [15:0] pp_addr_cur_1;

	reg         pp_data_load_2;
	reg  [31:0] pp_data_3;




	// Frame Buffer
	// ------------

	vid_framebuf fb_I (
		.v_addr_0  (fb_v_addr_0),
		.v_data_1  (fb_v_data_1),
		.v_re_0    (fb_v_re_0),
		.a_addr_0  (fb_a_addr_0),
		.a_rdata_1 (fb_a_rdata_1),
		.a_wdata_0 (fb_a_wdata_0),
		.a_wmsk_0  (fb_a_wmsk_0),
		.a_we_0    (fb_a_we_0),
		.a_rdy_0   (fb_a_rdy_0),
		.clk       (clk)
	);


	// Timing Generator
	// ----------------

	// 800x600 at 56 Hz has a 36 MHz pixel clock: twice this clock. The picture is 320 x 2 wide,
	// so 40 cycles of black border on both sides are part of the porches
	vid_tgen #(
		.H_WIDTH(9), .H_FP(12+40), .H_SYNC(36), .H_BP(64+40), .H_ACTIVE(320),
		.V_WIDTH(10), .V_FP(1), .V_SYNC(2), .V_BP(22), .V_ACTIVE(600)
	) tgen_I (
		.vid_hsync   (tg_hsync_0),
		.vid_vsync   (tg_vsync_0),
		.vid_active  (tg_active_0),
		.vid_h_first (tg_h_first_0),
		.vid_h_last  (tg_h_last_0),
		.vid_v_first (tg_v_first_0),
		.vid_v_last  (tg_v_last_0),
		.clk         (clk),
		.rst         (rst)
	);


	// Video Status and counter
	// ------------------------

	always @(posedge clk)
		if (rst)
			vs_in_vbl <= 1'b0;
		else
			vs_in_vbl <= (vs_in_vbl & ~tg_v_first_0) | (tg_v_last_0 & tg_h_last_0);

	always @(posedge clk)
		if (rst)
			vs_frame_cnt <= 0;
		else
			vs_frame_cnt <= vs_frame_cnt + (tg_v_last_0 & tg_h_last_0);


	// Video Pipeline
	// --------------

	// Pixel fetch
		// Every line is shown three times: 200 x 3 = 600
	reg [1:0] pp_line_1;
	always @(posedge clk) begin
		pp_active_1 <= tg_active_0;
		if (tg_h_first_0) pp_line_1 <= (tg_v_first_0 | pp_line_1 == 2'd2) ? 2'd0 : pp_line_1 + 2'd1;
	end

		// Counters
	always @(posedge clk)
		if (tg_h_first_0) begin
			if (tg_v_first_0)
				pp_addr_base_1 <= 0;
			else
				pp_addr_base_1 <= pp_addr_base_1 + (pp_line_1 == 2'd1 ? 16'd320 : 16'd0);
		end

	always @(posedge clk)
		if (tg_h_first_0)
			pp_addr_cur_1 <= tg_v_first_0 ? 16'd0 : pp_addr_base_1;
		else
			pp_addr_cur_1 <= pp_addr_cur_1 + 16'd1;

		// Frame Buffer
	assign fb_v_addr_0 = pp_addr_cur_1[15:2];
	assign fb_v_re_0   = pp_active_1 & (pp_addr_cur_1[1:0] == 2'b00);

		// Shift Reg
	always @(posedge clk)
		pp_data_load_2 <= fb_v_re_0;

	always @(posedge clk)
		pp_data_3 <= pp_data_load_2 ? fb_v_data_1 : { 8'h00, pp_data_3[31:8] };

	// The byte is the colour: 3 bits red, 3 green, 2 blue
	reg [2:0] dly_hs, dly_vs, dly_de;
	always @(posedge clk) begin
		dly_hs <= {dly_hs[1:0], tg_hsync_0};
		dly_vs <= {dly_vs[1:0], tg_vsync_0};
		dly_de <= {dly_de[1:0], tg_active_0};
		vga_hs <= dly_hs[2];
		vga_vs <= dly_vs[2];
		vga_r  <= dly_de[2] ? {pp_data_3[7:5], pp_data_3[7]}   : 4'd0;
		vga_g  <= dly_de[2] ? {pp_data_3[4:2], pp_data_3[4]}   : 4'd0;
		vga_b  <= dly_de[2] ? {pp_data_3[1:0], pp_data_3[1:0]} : 4'd0;
	end


	// Bus Interface
	// -------------

	// The screen can't wait, so the bus does. It reads one word every 4 cycles
	assign STALL_O = ~fb_a_rdy_0;

	wire bus_take_0 = CYC_I & STB_I & ~STALL_O;
	reg  bus_status_1;

	always @(posedge clk) begin
		ACK_O        <= bus_take_0 & ~rst;
		bus_status_1 <= ADR_I[16];
	end

	assign DAT_O = bus_status_1 ? { 15'h0000, vs_in_vbl, vs_frame_cnt } : fb_a_rdata_1;

	// Frame Buffer access
	assign fb_a_addr_0  = ADR_I[15:2];
	assign fb_a_wdata_0 = DAT_I;
	assign fb_a_wmsk_0  = SEL_I;
	assign fb_a_we_0    = bus_take_0 & WE_I & ~ADR_I[16];

endmodule // vid_top

`default_nettype wire
