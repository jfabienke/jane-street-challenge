module sbb03_seq_hardcaml (
    csr_trap_vector,
    rx_field_val,
    rx_frame_done,
    tx_frame_busy,
    tx_frame_done,
    glitch_trig,
    arb_lost,
    rx_fifo_full,
    rx_fifo_empty,
    tx_fifo_full,
    tx_fifo_empty,
    crc_valid,
    sync_locked,
    timer1_running,
    timer0_running,
    host_flag1,
    host_flag0,
    event_latch,
    bit_monitor_err,
    rx_sampled_bit,
    sync_uio_in,
    csr_cond_pin_sel,
    timer1_zero,
    timer0_zero,
    instr_word,
    trap_ack,
    stuff_err,
    rst_n,
    clk,
    single_step,
    core_run,
    pc,
    exec_pc,
    active_ucode,
    current_ucode,
    imm_val,
    imm_dest,
    next_addr_sel,
    cond_code,
    loop_ctrl,
    branch_target,
    halted,
    trapped,
    step_done,
    cond_met,
    loop_cnt,
    illegal_insn_trap,
    in_delay_slot
);

    input [7:0] csr_trap_vector;
    input [7:0] rx_field_val;
    input rx_frame_done;
    input tx_frame_busy;
    input tx_frame_done;
    input glitch_trig;
    input arb_lost;
    input rx_fifo_full;
    input rx_fifo_empty;
    input tx_fifo_full;
    input tx_fifo_empty;
    input crc_valid;
    input sync_locked;
    input timer1_running;
    input timer0_running;
    input host_flag1;
    input host_flag0;
    input event_latch;
    input bit_monitor_err;
    input rx_sampled_bit;
    input [7:0] sync_uio_in;
    input [3:0] csr_cond_pin_sel;
    input timer1_zero;
    input timer0_zero;
    input [63:0] instr_word;
    input trap_ack;
    input stuff_err;
    input rst_n;
    input clk;
    input single_step;
    input core_run;
    output [7:0] pc;
    output [7:0] exec_pc;
    output [63:0] active_ucode;
    output [63:0] current_ucode;
    output [7:0] imm_val;
    output [1:0] imm_dest;
    output [2:0] next_addr_sel;
    output [3:0] cond_code;
    output [1:0] loop_ctrl;
    output [5:0] branch_target;
    output halted;
    output trapped;
    output step_done;
    output cond_met;
    output [7:0] loop_cnt;
    output illegal_insn_trap;
    output in_delay_slot;

    wire _99;
    wire _178;
    wire _180;
    wire _181;
    wire _182;
    wire _2;
    reg illegal_insn_trap_q;
    wire _6;
    reg step_done_q;
    wire _186;
    wire [5:0] _189;
    wire [1:0] _190;
    wire [3:0] _191;
    wire [2:0] _192;
    wire [1:0] _193;
    wire [7:0] _194;
    wire [63:0] _187;
    wire [63:0] _188;
    wire [7:0] _199;
    wire [7:0] _198;
    wire [7:0] _230;
    wire [7:0] _222;
    wire [1:0] _219;
    wire [1:0] _218;
    wire _220;
    wire [7:0] _223;
    wire [5:0] _213;
    wire _214;
    wire [1:0] _215;
    wire [7:0] _216;
    wire [7:0] _20;
    wire [7:0] _201;
    wire [7:0] _202;
    wire [7:0] _203;
    wire [7:0] _204;
    wire [7:0] _21;
    reg [7:0] exec_pc_q;
    wire [7:0] _217;
    reg [7:0] _224;
    wire [7:0] _225;
    wire [7:0] _212;
    wire [7:0] _226;
    wire [7:0] _227;
    wire [7:0] _228;
    wire [7:0] _231;
    wire [7:0] _232;
    wire [7:0] _233;
    wire [7:0] _22;
    reg [7:0] pc_reg;
    wire _297;
    wire [2:0] _206;
    wire _207;
    wire _208;
    wire _258;
    wire _172;
    wire [2:0] _169;
    wire _170;
    wire _171;
    wire _173;
    wire _174;
    wire [7:0] _253;
    wire [7:0] _254;
    wire [7:0] _249;
    wire [7:0] _24;
    wire [7:0] _244;
    wire [1:0] _241;
    wire [1:0] _240;
    wire _242;
    wire [7:0] _245;
    wire _247;
    wire _248;
    wire [7:0] _250;
    wire [1:0] _238;
    wire _239;
    wire [7:0] _251;
    wire _237;
    wire [7:0] _255;
    wire [1:0] _234;
    wire _235;
    wire [7:0] _256;
    wire [7:0] _257;
    wire [7:0] _25;
    reg [7:0] loop_cnt_q;
    wire _166;
    wire _167;
    wire [1:0] _159;
    wire _161;
    wire _168;
    wire _175;
    wire _158;
    wire _176;
    wire _259;
    wire _260;
    wire _262;
    wire _263;
    wire _264;
    wire _26;
    reg in_delay_slot_q;
    wire _177;
    wire _209;
    wire _205;
    wire _210;
    wire _28;
    wire _30;
    wire _32;
    wire _34;
    wire _36;
    wire _38;
    wire _40;
    wire _42;
    wire _44;
    wire _46;
    wire _151;
    wire _48;
    wire _50;
    wire _52;
    wire _54;
    wire _56;
    wire _58;
    wire _60;
    wire _62;
    wire _149;
    wire _148;
    wire _147;
    wire _146;
    wire _145;
    wire _144;
    wire _143;
    wire [7:0] _64;
    wire _142;
    wire [3:0] _66;
    reg _150;
    wire [3:0] _141;
    reg _152;
    wire [2:0] _138;
    wire [2:0] _137;
    wire _139;
    wire _140;
    wire _153;
    wire _68;
    wire _70;
    wire _133;
    wire _134;
    wire _268;
    wire [63:0] _269;
    wire [63:0] _270;
    wire [63:0] _271;
    wire [63:0] _272;
    wire [63:0] _71;
    reg [63:0] hold_reg;
    wire [63:0] _73;
    wire _273;
    wire _275;
    wire _277;
    wire _279;
    wire _280;
    wire _74;
    reg hold_valid;
    wire [63:0] _130;
    wire _131;
    wire _132;
    wire _135;
    wire _122;
    wire _123;
    wire _136;
    wire _154;
    wire _155;
    wire _120;
    wire _121;
    wire _156;
    wire _157;
    wire _282;
    wire _284;
    wire _285;
    wire _286;
    wire _75;
    reg trap_triggered;
    wire _290;
    wire _77;
    wire _288;
    wire _291;
    wire _78;
    reg trapped_q;
    wire _118;
    wire _292;
    wire _293;
    wire _294;
    wire _295;
    wire _79;
    reg ext_trap_d;
    wire _113;
    wire _81;
    wire _114;
    wire _119;
    wire _298;
    wire _299;
    wire _300;
    wire _82;
    reg trap_bubble;
    wire vdd;
    wire _84;
    wire _86;
    wire _87;
    reg core_run_d;
    wire _104;
    wire _105;
    wire _109;
    wire _89;
    wire _91;
    wire _97;
    wire _301;
    wire _302;
    wire [7:0] _303;
    assign _99 = 1'b0;
    assign _178 = _157 ? _177 : illegal_insn_trap_q;
    assign _180 = _119 ? _99 : _178;
    assign _181 = _109 ? illegal_insn_trap_q : _180;
    assign _182 = _97 ? _181 : illegal_insn_trap_q;
    assign _2 = _182;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            illegal_insn_trap_q <= _99;
        else
            illegal_insn_trap_q <= _2;
    end
    assign _6 = _89;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            step_done_q <= _99;
        else
            step_done_q <= _6;
    end
    assign _186 = ~ _91;
    assign _189 = _188[31:26];
    assign _190 = _188[33:32];
    assign _191 = _188[37:34];
    assign _192 = _188[40:38];
    assign _193 = _188[55:54];
    assign _194 = _188[63:56];
    assign _187 = 64'b0000000000000000000000000000000000000000000000000000000000000000;
    assign _188 = _154 ? _130 : _187;
    assign _199 = 8'b00000000;
    assign _198 = 8'b00000001;
    assign _230 = _20 + _198;
    assign _222 = _130[63:56];
    assign _219 = 2'b10;
    assign _218 = _130[55:54];
    assign _220 = _218 == _219;
    assign _223 = _220 ? _222 : _199;
    assign _213 = _130[31:26];
    assign _214 = _213[5:5];
    assign _215 = { _214,
                    _214 };
    assign _216 = { _215,
                    _213 };
    assign _20 = csr_trap_vector;
    assign _201 = _157 ? pc_reg : exec_pc_q;
    assign _202 = _119 ? _20 : _201;
    assign _203 = _109 ? exec_pc_q : _202;
    assign _204 = _97 ? _203 : exec_pc_q;
    assign _21 = _204;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            exec_pc_q <= _199;
        else
            exec_pc_q <= _21;
    end
    assign _217 = exec_pc_q + _216;
    always @* begin
        case (_137)
        0:
            _224 <= _212;
        1:
            _224 <= _217;
        2:
            _224 <= _223;
        3:
            _224 <= _217;
        4:
            _224 <= _20;
        5:
            _224 <= _212;
        6:
            _224 <= _212;
        default:
            _224 <= _212;
        endcase
    end
    assign _225 = _168 ? _217 : _224;
    assign _212 = pc_reg + _198;
    assign _226 = _176 ? _225 : _212;
    assign _227 = _210 ? _20 : _226;
    assign _228 = _157 ? _227 : pc_reg;
    assign _231 = _119 ? _230 : _228;
    assign _232 = _109 ? pc_reg : _231;
    assign _233 = _97 ? _232 : pc_reg;
    assign _22 = _233;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            pc_reg <= _198;
        else
            pc_reg <= _22;
    end
    assign _297 = 1'b1;
    assign _206 = 3'b100;
    assign _207 = _137 == _206;
    assign _208 = _207 & _152;
    assign _258 = ~ _210;
    assign _172 = ~ _139;
    assign _169 = 3'b000;
    assign _170 = _137 == _169;
    assign _171 = ~ _170;
    assign _173 = _171 & _172;
    assign _174 = _173 & _152;
    assign _253 = loop_cnt_q - _198;
    assign _254 = _168 ? _253 : loop_cnt_q;
    assign _249 = _24 & _245;
    assign _24 = rx_field_val;
    assign _244 = _130[63:56];
    assign _241 = 2'b00;
    assign _240 = _130[55:54];
    assign _242 = _240 == _241;
    assign _245 = _242 ? _244 : _199;
    assign _247 = _245 == _199;
    assign _248 = ~ _247;
    assign _250 = _248 ? _249 : _24;
    assign _238 = 2'b11;
    assign _239 = _159 == _238;
    assign _251 = _239 ? _250 : loop_cnt_q;
    assign _237 = _159 == _219;
    assign _255 = _237 ? _254 : _251;
    assign _234 = 2'b01;
    assign _235 = _159 == _234;
    assign _256 = _235 ? _245 : _255;
    assign _257 = _154 ? _256 : loop_cnt_q;
    assign _25 = _257;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            loop_cnt_q <= _199;
        else
            loop_cnt_q <= _25;
    end
    assign _166 = loop_cnt_q == _199;
    assign _167 = ~ _166;
    assign _159 = _130[33:32];
    assign _161 = _159 == _219;
    assign _168 = _161 & _167;
    assign _175 = _168 | _174;
    assign _158 = ~ _109;
    assign _176 = _158 & _175;
    assign _259 = _176 & _258;
    assign _260 = _157 ? _259 : in_delay_slot_q;
    assign _262 = _119 ? _99 : _260;
    assign _263 = _109 ? in_delay_slot_q : _262;
    assign _264 = _97 ? _263 : in_delay_slot_q;
    assign _26 = _264;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            in_delay_slot_q <= _99;
        else
            in_delay_slot_q <= _26;
    end
    assign _177 = in_delay_slot_q & _176;
    assign _209 = _177 | _208;
    assign _205 = ~ _109;
    assign _210 = _205 & _209;
    assign _28 = rx_frame_done;
    assign _30 = tx_frame_busy;
    assign _32 = tx_frame_done;
    assign _34 = glitch_trig;
    assign _36 = arb_lost;
    assign _38 = rx_fifo_full;
    assign _40 = rx_fifo_empty;
    assign _42 = tx_fifo_full;
    assign _44 = tx_fifo_empty;
    assign _46 = crc_valid;
    assign _151 = ~ _150;
    assign _48 = sync_locked;
    assign _50 = timer1_running;
    assign _52 = timer0_running;
    assign _54 = host_flag1;
    assign _56 = host_flag0;
    assign _58 = event_latch;
    assign _60 = bit_monitor_err;
    assign _62 = rx_sampled_bit;
    assign _149 = _64[7:7];
    assign _148 = _64[6:6];
    assign _147 = _64[5:5];
    assign _146 = _64[4:4];
    assign _145 = _64[3:3];
    assign _144 = _64[2:2];
    assign _143 = _64[1:1];
    assign _64 = sync_uio_in;
    assign _142 = _64[0:0];
    assign _66 = csr_cond_pin_sel;
    always @* begin
        case (_66)
        0:
            _150 <= _142;
        1:
            _150 <= _143;
        2:
            _150 <= _144;
        3:
            _150 <= _145;
        4:
            _150 <= _146;
        5:
            _150 <= _147;
        6:
            _150 <= _148;
        7:
            _150 <= _149;
        8:
            _150 <= _62;
        9:
            _150 <= _60;
        10:
            _150 <= _58;
        11:
            _150 <= _56;
        12:
            _150 <= _54;
        13:
            _150 <= _52;
        14:
            _150 <= _50;
        default:
            _150 <= _48;
        endcase
    end
    assign _141 = _130[37:34];
    always @* begin
        case (_141)
        0:
            _152 <= vdd;
        1:
            _152 <= _150;
        2:
            _152 <= _151;
        3:
            _152 <= _70;
        4:
            _152 <= _68;
        5:
            _152 <= _46;
        6:
            _152 <= _44;
        7:
            _152 <= _42;
        8:
            _152 <= _40;
        9:
            _152 <= _38;
        10:
            _152 <= _81;
        11:
            _152 <= _36;
        12:
            _152 <= _34;
        13:
            _152 <= _32;
        14:
            _152 <= _30;
        default:
            _152 <= _28;
        endcase
    end
    assign _138 = 3'b101;
    assign _137 = _130[40:38];
    assign _139 = _137 == _138;
    assign _140 = ~ _139;
    assign _153 = _140 | _152;
    assign _68 = timer1_zero;
    assign _70 = timer0_zero;
    assign _133 = _130[16:16];
    assign _134 = _133 ? _68 : _70;
    assign _268 = ~ hold_valid;
    assign _269 = _268 ? _73 : hold_reg;
    assign _270 = _156 ? _269 : hold_reg;
    assign _271 = trap_triggered ? hold_reg : _270;
    assign _272 = _97 ? _271 : hold_reg;
    assign _71 = _272;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            hold_reg <= _187;
        else
            hold_reg <= _71;
    end
    assign _73 = instr_word;
    assign _273 = ~ _109;
    assign _275 = _273 ? _99 : hold_valid;
    assign _277 = _156 ? _297 : _275;
    assign _279 = trap_triggered ? _99 : _277;
    assign _280 = _97 ? _279 : hold_valid;
    assign _74 = _280;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            hold_valid <= _99;
        else
            hold_valid <= _74;
    end
    assign _130 = hold_valid ? hold_reg : _73;
    assign _131 = _130[13:13];
    assign _132 = ~ _131;
    assign _135 = _132 | _134;
    assign _122 = ~ _109;
    assign _123 = _97 & _122;
    assign _136 = _123 & _135;
    assign _154 = _136 & _153;
    assign _155 = ~ _154;
    assign _120 = ~ _109;
    assign _121 = _97 & _120;
    assign _156 = _121 & _155;
    assign _157 = ~ _156;
    assign _282 = _157 ? _210 : _99;
    assign _284 = _119 ? _297 : _282;
    assign _285 = _109 ? _99 : _284;
    assign _286 = _97 ? _285 : _99;
    assign _75 = _286;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            trap_triggered <= _99;
        else
            trap_triggered <= _75;
    end
    assign _290 = trap_triggered ? _297 : _288;
    assign _77 = trap_ack;
    assign _288 = _77 ? _99 : trapped_q;
    assign _291 = _97 ? _290 : _288;
    assign _78 = _291;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            trapped_q <= _99;
        else
            trapped_q <= _78;
    end
    assign _118 = ~ trapped_q;
    assign _292 = ~ _105;
    assign _293 = _292 ? _81 : ext_trap_d;
    assign _294 = _109 ? _293 : _81;
    assign _295 = _97 ? _294 : ext_trap_d;
    assign _79 = _295;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            ext_trap_d <= _99;
        else
            ext_trap_d <= _79;
    end
    assign _113 = ~ ext_trap_d;
    assign _81 = stuff_err;
    assign _114 = _81 & _113;
    assign _119 = _114 & _118;
    assign _298 = _119 ? _297 : _99;
    assign _299 = _109 ? _99 : _298;
    assign _300 = _97 ? _299 : _99;
    assign _82 = _300;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            trap_bubble <= _99;
        else
            trap_bubble <= _82;
    end
    assign vdd = 1'b1;
    assign _84 = rst_n;
    assign _86 = clk;
    assign _87 = _91;
    always @(posedge _86 or negedge _84) begin
        if (_84 == 0)
            core_run_d <= _99;
        else
            core_run_d <= _87;
    end
    assign _104 = ~ core_run_d;
    assign _105 = _91 & _104;
    assign _109 = _105 | trap_bubble;
    assign _89 = single_step;
    assign _91 = core_run;
    assign _97 = _91 | _89;
    assign _301 = ~ _97;
    assign _302 = _301 | _109;
    assign _303 = _302 ? exec_pc_q : pc_reg;
    assign pc = _303;
    assign exec_pc = exec_pc_q;
    assign active_ucode = _188;
    assign current_ucode = _130;
    assign imm_val = _194;
    assign imm_dest = _193;
    assign next_addr_sel = _192;
    assign cond_code = _191;
    assign loop_ctrl = _190;
    assign branch_target = _189;
    assign halted = _186;
    assign trapped = trapped_q;
    assign step_done = step_done_q;
    assign cond_met = _152;
    assign loop_cnt = loop_cnt_q;
    assign illegal_insn_trap = illegal_insn_trap_q;
    assign in_delay_slot = in_delay_slot_q;

endmodule
