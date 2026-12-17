module Decoder (
    // Instruction fetched by the dispatcher
    input logic [31:0] instruction,

    // Decoded flags used by the backend
    output logic [2:0] unit

);
    
endmodule