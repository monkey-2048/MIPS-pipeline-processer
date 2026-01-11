module SP_pipeline(
    // INPUT SIGNAL
    clk,
    rst_n,
    in_valid,
    inst,
    mem_dout,
    // OUTPUT SIGNAL
    out_valid,
    inst_addr,
    mem_wen,
    mem_addr,
    mem_din
);

//------------------------------------------------------------------------
//   INPUT AND OUTPUT DECLARATION
//------------------------------------------------------------------------
input                   clk, rst_n, in_valid;
input            [31:0] inst;
input  signed    [31:0] mem_dout;
output reg              out_valid;
output reg       [11:0] inst_addr;
output reg              mem_wen;      // HIGH: read, LOW: write
output reg       [11:0] mem_addr;
output reg signed [31:0] mem_din;

//==============================================//
//        REGISTER FILE                         //
//==============================================//
reg signed [31:0] r [0:31];
integer i;

//==============================================//
//           Pipeline Registers                 //
//==============================================//

// --- IF/ID Pipeline Registers ---
reg [31:0] if_id_inst;
reg        if_id_valid;

// --- ID/EX Pipeline Registers ---
reg signed [31:0] id_ex_rs_data, id_ex_rt_data, id_ex_immediate;
reg [4:0]         id_ex_shamt, id_ex_dest_reg;
reg [2:0]         id_ex_alu_op;
reg               id_ex_register_write, id_ex_memory_write, id_ex_memory_read, id_ex_memoy_result;
reg               id_ex_is_shift, id_ex_use_immediate;
reg               id_ex_valid;

// --- MEM/WB Pipeline Registers (Stage 1 wait) ---
reg signed [31:0] mem_wb_alu_result;
reg [4:0]         mem_wb_dest_reg;
reg               mem_wb_register_write, mem_wb_memoy_result;
reg               mem_wb_valid;

// --- MEM2 Pipeline Registers (Stage 2 wait - Data Ready at output of this stage) ---
reg signed [31:0] mem2_alu_result;
reg [4:0]         mem2_dest_reg;
reg               mem2_register_write;
reg               mem2_memoy_result;
reg               mem2_valid;

//==============================================//
//                  design                      //
//==============================================//

//======================//
//        IF stage      //
//======================//
reg [11:0] pc;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        pc        <= 12'd0;
    end else if (in_valid) begin
        pc        <= pc + 12'd1;
    end
end

always @(*) begin
    inst_addr = pc;
end

// Delay chain to match Instruction Memory Latency (2 cycles)
reg in_valid_d1, in_valid_d2;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        in_valid_d1 <= 1'b0;
        in_valid_d2 <= 1'b0;
    end else begin
        in_valid_d1 <= in_valid;
        in_valid_d2 <= in_valid_d1;
    end
end

//======================//
//      IF/ID stage     //
//======================//
always @(posedge clk or negedge rst_n) begin  
    if (!rst_n) begin
        if_id_inst  <= 32'd0;
        if_id_valid <= 1'b0;
    end
    else begin
        if_id_inst  <= inst;
        if_id_valid <= in_valid_d2;
    end
end

//======================//
//        ID stage      //
//======================//
wire [5:0]  op        = if_id_inst[31:26];
wire [4:0]  rs        = if_id_inst[25:21];
wire [4:0]  rt        = if_id_inst[20:16];
wire [4:0]  rd        = if_id_inst[15:11];
wire [4:0]  shamt     = if_id_inst[10:6];
wire [5:0]  funct     = if_id_inst[5:0];
wire [15:0] immediate = if_id_inst[15:0];

wire signed [31:0] rs_raw = r[rs];
wire signed [31:0] rt_raw = r[rt];

// --- FORWARDING LOGIC ---
wire [31:0] forward_wb_data = (mem2_memoy_result) ? mem_dout : mem2_alu_result;

wire signed [31:0] rs_data = (mem2_valid && mem2_register_write && mem2_dest_reg == rs) ? 
                             forward_wb_data : rs_raw;

wire signed [31:0] rt_data = (mem2_valid && mem2_register_write && mem2_dest_reg == rt) ? 
                             forward_wb_data : rt_raw;
// ------------------------

wire signed [31:0] sign_immediate = {{16{immediate[15]}}, immediate};
wire        [31:0] zero_immediate = {16'd0, immediate};

// Control Signals
reg [2:0] alu_op;
reg       register_write;
reg       memory_write, memory_read;
reg       use_sign_immediate, use_zero_immediate;
reg       memoy_result; 
reg       is_shift;
reg [4:0] dest_reg;
reg       use_immediate;

always @(*) begin
    // Defaults
    alu_op             = 3'd2; // add
    register_write     = 1'b0;
    memory_write       = 1'b0;
    memory_read        = 1'b0;
    use_sign_immediate = 1'b0;
    use_zero_immediate = 1'b0;
    memoy_result       = 1'b0;
    is_shift           = 1'b0;
    dest_reg           = rt;   
    use_immediate      = 1'b0;

    case (op)
        6'h00: begin // R-type
            dest_reg       = rd;
            register_write = 1'b1;
            case (funct)
                6'h00: alu_op = 3'd0; // and
                6'h01: alu_op = 3'd1; // or
                6'h02: alu_op = 3'd2; // add
                6'h03: alu_op = 3'd3; // sub
                6'h04: alu_op = 3'd4; // slt
                6'h05: alu_op = 3'd5; // sll
                6'h06: alu_op = 3'd6; // nor
                default: register_write = 1'b0;
            endcase
        end
        6'h01: begin // andi
            alu_op = 3'd0; register_write = 1'b1; use_zero_immediate = 1'b1; use_immediate = 1'b1;
        end
        6'h02: begin // ori
            alu_op = 3'd1; register_write = 1'b1; use_zero_immediate = 1'b1; use_immediate = 1'b1;
        end
        6'h03: begin // addi
            alu_op = 3'd2; register_write = 1'b1; use_sign_immediate = 1'b1; use_immediate = 1'b1;
        end
        6'h04: begin // subi
            alu_op = 3'd3; register_write = 1'b1; use_sign_immediate = 1'b1; use_immediate = 1'b1;
        end
        6'h05: begin // lw
            alu_op = 3'd2; register_write = 1'b1; memory_read = 1'b1; memoy_result = 1'b1;
            use_sign_immediate = 1'b1; use_immediate = 1'b1;
        end
        6'h06: begin // sw
            alu_op = 3'd2; memory_write = 1'b1; use_sign_immediate = 1'b1; use_immediate = 1'b1;
        end
        6'h09: begin // lui
            register_write = 1'b1; is_shift = 1'b1; use_zero_immediate = 1'b1; use_immediate = 1'b1;
        end
    endcase
end

wire signed [31:0] id_immediate = use_sign_immediate ? sign_immediate : (use_zero_immediate ? $signed(zero_immediate) : 32'sd0);

//=============================//
//        ID/EX stage          //
//=============================//
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        id_ex_rs_data        <= 32'sd0;
        id_ex_rt_data        <= 32'sd0;
        id_ex_immediate      <= 32'sd0;
        id_ex_shamt          <= 5'd0;
        id_ex_dest_reg       <= 5'd0;
        id_ex_alu_op         <= 3'd0;
        id_ex_register_write <= 1'b0;
        id_ex_memory_write   <= 1'b0;
        id_ex_memory_read    <= 1'b0;
        id_ex_memoy_result   <= 1'b0;
        id_ex_is_shift       <= 1'b0;
        id_ex_use_immediate  <= 1'b0;
        id_ex_valid          <= 1'b0;
    end
    else begin
        id_ex_rs_data       <= rs_data; 
        id_ex_rt_data       <= rt_data;
        
        id_ex_immediate     <= id_immediate;
        id_ex_shamt         <= shamt;
        id_ex_dest_reg      <= dest_reg;
        id_ex_alu_op        <= alu_op;
        id_ex_is_shift      <= is_shift;
        id_ex_use_immediate <= use_immediate;
        id_ex_memoy_result  <= memoy_result;

        if (if_id_valid) begin
            id_ex_register_write <= register_write;
            id_ex_memory_write   <= memory_write;
            id_ex_memory_read    <= memory_read;
            id_ex_valid          <= 1'b1;
        end
        else begin
            id_ex_register_write <= 1'b0;
            id_ex_memory_write   <= 1'b0;
            id_ex_memory_read    <= 1'b0;
            id_ex_valid          <= 1'b0;
        end
    end
end

//======================//
//        EX stage      //
//======================//
reg signed [31:0] ex_alu_src2;
reg signed [31:0] ex_alu_result;

always @(*) begin
    if (id_ex_use_immediate) ex_alu_src2 = id_ex_immediate;
    else ex_alu_src2 = id_ex_rt_data;
end

always @(*) begin
    if (id_ex_is_shift) begin
        ex_alu_result = id_ex_immediate << 16; // lui
    end
    else begin
        case (id_ex_alu_op)
            3'd0: ex_alu_result = id_ex_rs_data & ex_alu_src2;        
            3'd1: ex_alu_result = id_ex_rs_data | ex_alu_src2;        
            3'd2: ex_alu_result = id_ex_rs_data + ex_alu_src2;        
            3'd3: ex_alu_result = id_ex_rs_data - ex_alu_src2;        
            3'd4: ex_alu_result = (id_ex_rs_data < ex_alu_src2) ? 32'sd1 : 32'sd0; 
            3'd5: ex_alu_result = id_ex_rs_data << id_ex_shamt;       
            3'd6: ex_alu_result = ~(id_ex_rs_data | ex_alu_src2);     
            default: ex_alu_result = 32'sd0;
        endcase
    end
end

//======================//
//       MEM stage      //
//======================//
always @(*) begin
    mem_addr = 12'd0;
    mem_wen  = 1'b1;        
    mem_din  = 32'sd0;

    if (id_ex_valid && (id_ex_memory_read || id_ex_memory_write)) begin
        mem_addr = ex_alu_result[11:0];
        mem_din  = id_ex_rt_data;
        if (id_ex_memory_write) mem_wen = 1'b0; // write
        else mem_wen = 1'b1; // read
    end
end

//=============================//
//       MEM/WB stage          //
//=============================//
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        mem_wb_alu_result     <= 32'sd0;
        mem_wb_dest_reg       <= 5'd0;
        mem_wb_register_write <= 1'b0;
        mem_wb_memoy_result   <= 1'b0;
        mem_wb_valid          <= 1'b0;
    end
    else begin
        mem_wb_alu_result   <= ex_alu_result;
        mem_wb_dest_reg     <= id_ex_dest_reg;
        mem_wb_memoy_result <= id_ex_memoy_result;

        if (id_ex_valid) begin
            mem_wb_register_write <= id_ex_register_write;
            mem_wb_valid          <= 1'b1;
        end else begin
            mem_wb_register_write <= 1'b0;
            mem_wb_valid          <= 1'b0;
        end
    end
end

//=============================//
//       MEM2 (WB) Stage       //
//=============================//
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        mem2_alu_result     <= 32'sd0;
        mem2_dest_reg       <= 5'd0;
        mem2_register_write <= 1'b0;
        mem2_memoy_result   <= 1'b0;
        mem2_valid          <= 1'b0;
    end
    else begin
        mem2_alu_result     <= mem_wb_alu_result;
        mem2_dest_reg       <= mem_wb_dest_reg;
        mem2_memoy_result   <= mem_wb_memoy_result;
        
        if (mem_wb_valid) begin
            mem2_register_write <= mem_wb_register_write;
            mem2_valid          <= 1'b1;
        end else begin
            mem2_register_write <= 1'b0;
            mem2_valid          <= 1'b0;
        end
    end
end

//======================//
//        WB Action     //
//======================//
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        for (i = 0; i < 32; i = i + 1) r[i] <= 32'sd0;
        out_valid <= 1'b0;
    end
    else begin
        if (mem2_valid && mem2_register_write) begin
            if (mem2_memoy_result)
                r[mem2_dest_reg] <= mem_dout; 
            else
                r[mem2_dest_reg] <= mem2_alu_result;
        end

        // 修正：out_valid 跟隨 mem2_valid，當管線排空時會降為 0
        out_valid <= mem2_valid;
    end
end

endmodule