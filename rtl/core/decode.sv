module decode(
    input logic clk,
    input logic rst_n, 
    input logic reg_wen,

    output logic [31:0] inst, 
    output logic [31:0] imm, 
    output logic [31:0] data1,
    output logic [31:0] data2,
    output logic [31:0] ex_pc, 



);
    logic [31:0] imm; 
    logic [31:0]

    logic [31:0] reg_file [31:0];

    always_comb begin 
        unique case 
    end 


    always_ff @(posedge clk or negedge rst_n) begin 
        if (rst) begin 
            for (i = 0; i < 32; i = i + 1) begin 
                reg_file[i] <= 32'b0;
            end 
        end else if (reg_wen) begin
            reg_file[]
        end 
    end

    always_comb begin 


    end 

    assign data1 = reg_file[]
    assign data2 = reg_file[]

endmodule; 