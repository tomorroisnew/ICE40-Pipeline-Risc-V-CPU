// For testbenches: the PC at the other end of a UART, like a terminal window.
// Use it with `include "tb/core/uart_terminal.svh"
//
// A byte on the wire: a 0 (start), 8 bits with the lowest first, a 1 (stop).
module UartTerminal #(
    parameter real BIT_TIME = 1040.0        // How long one bit takes
) (
    input  logic rx,                        // From the FPGA
    output logic tx                         // To the FPGA
);
    logic [7:0] received [$];               // Everything that arrived, oldest first
    string complaint = "";

    real send_speed = 1.0;                  // 1.02: the PC sends 2% too slowly
    initial tx = 1;

    logic [7:0] byte_in;
    always @(negedge rx) begin
        #(BIT_TIME / 2);
        if (rx !== 0) complaint = "a start bit was too short";
        for (int i = 0; i < 8; i++) begin
            #(BIT_TIME) byte_in[i] = rx;
        end
        #(BIT_TIME);
        if (rx !== 1) complaint = "no stop bit";
        if (^byte_in === 1'bx) complaint = "unknown bits";
        received.push_back(byte_in);
    end

    task automatic send(input logic [7:0] value);
        tx = 0;
        #(BIT_TIME * send_speed);
        for (int i = 0; i < 8; i++) begin
            tx = value[i];
            #(BIT_TIME * send_speed);
        end
        tx = 1;
        #(BIT_TIME * send_speed);
    endtask
endmodule
