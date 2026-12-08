// One independent command slot per channel. All bus transactions use ID zero.
module pravaha_dma #(
    parameter integer CHANNELS = 4,
    parameter integer MAX_BEATS = 16
) (
    input wire clk, rst_n,
    input wire [CHANNELS-1:0] cmd_valid,
    output wire [CHANNELS-1:0] cmd_ready,
    input wire [CHANNELS*32-1:0] cmd_src, cmd_dst, cmd_bytes,
    output reg [CHANNELS-1:0] done, error,
    output wire [31:0] m_araddr, m_awaddr,
    output wire [7:0] m_arlen, m_awlen,
    output wire [2:0] m_arsize, m_awsize,
    output wire [1:0] m_arburst, m_awburst,
    output wire m_arvalid, m_awvalid,
    input wire m_arready, m_awready,
    input wire [31:0] m_rdata,
    input wire [1:0] m_rresp,
    input wire m_rlast, m_rvalid,
    output wire m_rready,
    output wire [31:0] m_wdata,
    output wire [3:0] m_wstrb,
    output wire m_wlast, m_wvalid,
    input wire m_wready,
    input wire [1:0] m_bresp,
    input wire m_bvalid,
    output wire m_bready
);
    localparam IDLE=0, READ_ADDR=1, READ_DATA=2, WRITE_BURST=3, RESPONSE=4;
    localparam CW = CHANNELS > 1 ? $clog2(CHANNELS) : 1;
    reg [2:0] state;
    reg [CHANNELS-1:0] pending;
    reg [31:0] src [0:CHANNELS-1], dst [0:CHANNELS-1], remaining [0:CHANNELS-1];
    reg [31:0] buffer [0:MAX_BEATS-1];
    reg [CW-1:0] cursor, owner;
    integer grant, i, offset, candidate;
    reg [8:0] beats, index;
    reg bad_read, aw_sent, w_sent;

    // Iterate backwards so the first pending channel from cursor wins.
    always @* begin
        grant = -1;
        for (offset=CHANNELS-1; offset>=0; offset=offset-1) begin
            candidate = cursor + offset;
            if (candidate >= CHANNELS) candidate = candidate - CHANNELS;
            if (pending[candidate]) grant = candidate;
        end
    end

    function automatic [8:0] burst_size(input [31:0] s, d, count);
        integer n, s_room, d_room;
        begin
            n = count >> 2;
            s_room = (4096 - s[11:0]) >> 2;
            d_room = (4096 - d[11:0]) >> 2;
            if (n > MAX_BEATS) n = MAX_BEATS;
            if (n > s_room) n = s_room;
            if (n > d_room) n = d_room;
            burst_size = n;
        end
    endfunction

    assign cmd_ready = {CHANNELS{rst_n}} & ~pending;
    assign m_araddr = src[owner];
    assign m_awaddr = dst[owner];
    assign m_arlen = beats - 1'b1;
    assign m_awlen = m_arlen;
    assign m_arsize = 3'd2;
    assign m_awsize = 3'd2;
    assign m_arburst = 2'b01;
    assign m_awburst = 2'b01;
    assign m_arvalid = state == READ_ADDR;
    assign m_rready = state == READ_DATA;
    assign m_awvalid = state == WRITE_BURST && !aw_sent;
    assign m_wvalid = state == WRITE_BURST && !w_sent;
    assign m_wdata = buffer[index];
    assign m_wstrb = 4'hf;
    assign m_wlast = index == beats-1'b1;
    assign m_bready = state == RESPONSE;

    always @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            pending <= 0;
            done <= 0;
            error <= 0;
            cursor <= 0;
            owner <= 0;
            index <= 0;
            beats <= 1;
            bad_read <= 0;
            aw_sent <= 0;
            w_sent <= 0;
        end else begin
            done <= 0;
            error <= 0;
            for (i=0; i<CHANNELS; i=i+1) begin
                if (cmd_valid[i] && cmd_ready[i]) begin
                    if (cmd_bytes[i*32+:32] == 0 || (|cmd_src[i*32+:2]) ||
                        (|cmd_dst[i*32+:2]) || (|cmd_bytes[i*32+:2]) ||
                        cmd_src[i*32+:32] > ~(cmd_bytes[i*32+:32]-32'd1) ||
                        cmd_dst[i*32+:32] > ~(cmd_bytes[i*32+:32]-32'd1)) begin
                        error[i] <= 1;
                    end else begin
                        src[i] <= cmd_src[i*32+:32];
                        dst[i] <= cmd_dst[i*32+:32];
                        remaining[i] <= cmd_bytes[i*32+:32];
                        pending[i] <= 1;
                    end
                end
            end
            case (state)
                IDLE: if (grant >= 0) begin
                    owner <= grant;
                    cursor <= grant == CHANNELS-1 ? 0 : grant+1;
                    beats <= burst_size(src[grant], dst[grant], remaining[grant]);
                    index <= 0;
                    bad_read <= 0;
                    state <= READ_ADDR;
                end
                READ_ADDR: if (m_arready) state <= READ_DATA;
                READ_DATA: if (m_rvalid) begin
                    buffer[index] <= m_rdata;
                    if (m_rresp != 0) bad_read <= 1;
                    if (m_rlast) begin
                        index <= 0;
                        if (bad_read || m_rresp != 0 || index != beats-1'b1) begin
                            error[owner] <= 1;
                            pending[owner] <= 0;
                            state <= IDLE;
                        end else begin
                            aw_sent <= 0;
                            w_sent <= 0;
                            state <= WRITE_BURST;
                        end
                    end else if (index < beats-1'b1) index <= index+1'b1;
                    else bad_read <= 1; // Drain through RLAST before retiring.
                end
                WRITE_BURST: begin
                    if (m_awvalid && m_awready) aw_sent <= 1;
                    if (m_wvalid && m_wready) begin
                        if (m_wlast) w_sent <= 1;
                        else index <= index+1'b1;
                    end
                    if ((aw_sent || m_awready) &&
                        (w_sent || (m_wready && m_wlast))) state <= RESPONSE;
                end
                RESPONSE: if (m_bvalid) begin
                    if (m_bresp != 0) begin
                        error[owner] <= 1;
                        pending[owner] <= 0;
                    end else if (remaining[owner] == beats*4) begin
                        done[owner] <= 1;
                        pending[owner] <= 0;
                    end else begin
                        src[owner] <= src[owner] + beats*4;
                        dst[owner] <= dst[owner] + beats*4;
                        remaining[owner] <= remaining[owner] - beats*4;
                    end
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule
