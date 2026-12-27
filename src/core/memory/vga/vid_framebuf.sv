/*
 * vid_framebuf.v
 *
 * Video framebuffer memory
 *
 * vim: ts=4 sw=4
 *
 * Copyright (C) 2021  Sylvain Munaut <tnt@246tNt.com>
 * SPDX-License-Identifier: CERN-OHL-P-2.0
 *
 * MODIFIED on 2026-12-27 for https://github.com/tomorroisnew/ICE40-Pipeline-Risc-V-CPU
 * The original is projects/riscv_doom/rtl/vid_framebuf.v
 * in https://github.com/smunaut/ice40-playground
 * Changes: the memory is written so that Yosys makes the two SPRAMs itself,
 * as in Spram.sv, and it also works in simulation. a_wmsk_0 is now 1 for a byte to write, like
 * SEL_I. default_nettype is set back at the end, for the files after this one.
 */

`default_nettype none

module vid_framebuf (
	// Video Read port
	input  wire [13:0] v_addr_0,
	output wire [31:0] v_data_1,
	input  wire        v_re_0,

	// Aux R/W port
	input  wire [13:0] a_addr_0,
	output wire [31:0] a_rdata_1,
	input  wire [31:0] a_wdata_0,
	input  wire [ 3:0] a_wmsk_0,
	input  wire        a_we_0,
	output wire        a_rdy_0,

	// Clock
	input  wire clk
);

	// Signals
	// -------

	wire [13:0] ram_addr;
	wire        ram_we;


	// Memory
	// ------

	(* ram_style = "huge" *) reg [31:0] mem [0:16383];
	reg [31:0] ram_rdata;

	always @(posedge clk)
		if (ram_we) begin
			if (a_wmsk_0[0]) mem[ram_addr][ 7: 0] <= a_wdata_0[ 7: 0];
			if (a_wmsk_0[1]) mem[ram_addr][15: 8] <= a_wdata_0[15: 8];
			if (a_wmsk_0[2]) mem[ram_addr][23:16] <= a_wdata_0[23:16];
			if (a_wmsk_0[3]) mem[ram_addr][31:24] <= a_wdata_0[31:24];
		end else
			ram_rdata <= mem[ram_addr];


	// Muxing
	// ------

	assign ram_addr = v_re_0 ? v_addr_0 : a_addr_0;

	assign ram_we = a_we_0 & ~v_re_0;

	assign a_rdata_1 = ram_rdata;
	assign v_data_1  = ram_rdata;

	assign a_rdy_0 = ~v_re_0;

endmodule // vid_framebuf

`default_nettype wire
