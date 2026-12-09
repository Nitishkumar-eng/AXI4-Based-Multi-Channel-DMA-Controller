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
    localparam R_IDLE=0, R_ADDR=1, R_DATA=2;
    localparam W_IDLE=0, W_SEND=1, W_RESP=2;
    localparam CW = CHANNELS > 1 ? $clog2(CHANNELS) : 1;
    reg [1:0] rstate, wstate;
    reg [CHANNELS-1:0] pending;
    reg [31:0] src [0:CHANNELS-1], dst [0:CHANNELS-1], remaining [0:CHANNELS-1];
    reg [31:0] buffer [0:2*MAX_BEATS-1];
    reg [CW-1:0] cursor, owner, writer;
    integer grant, i, offset, candidate;
    reg [8:0] beats, index, wbeats, windex;
    reg [31:0] write_addr;
    reg bank, wbank, last_write, bad_read, aw_sent, w_sent, discard;
    wire response = wstate == W_RESP && m_bvalid;
    wire failed = response && m_bresp != 0;
    wire read_end = rstate == R_DATA && m_rvalid && m_rlast;
    wire read_error = bad_read || m_rresp != 0 || index != beats-1'b1;
    // Only one burst may wait behind the active write. Keep its metadata
    // stable in the read registers until the older B response retires.
    reg buffered, buffered_error;

    // Iterate backwards so the first pending channel from cursor wins.
    always @* begin
        grant = -1;
        for (offset=CHANNELS-1; offset>=0; offset=offset-1) begin
            candidate = cursor + offset;
            if (candidate >= CHANNELS) candidate = candidate - CHANNELS;
            if (pending[candidate] && remaining[candidate]!=0) grant = candidate;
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
    assign m_awaddr = write_addr;
    assign m_arlen = beats - 1'b1;
    assign m_awlen = wbeats - 1'b1;
    assign m_arsize = 3'd2;
    assign m_awsize = 3'd2;
    assign m_arburst = 2'b01;
    assign m_awburst = 2'b01;
    assign m_arvalid = rstate == R_ADDR;
    assign m_rready = rstate == R_DATA;
    assign m_awvalid = wstate == W_SEND && !aw_sent;
    assign m_wvalid = wstate == W_SEND && !w_sent;
    assign m_wdata = buffer[wbank*MAX_BEATS+windex];
    assign m_wstrb = 4'hf;
    assign m_wlast = windex == wbeats-1'b1;
    assign m_bready = wstate == W_RESP;

    always @(posedge clk) begin
        if (!rst_n) begin
            rstate <= R_IDLE;
            wstate <= W_IDLE;
            buffered <= 0;
            buffered_error <= 0;
            discard <= 0;
            bank <= 0;
            wbank <= 0;
            writer <= 0;
            wbeats <= 1;
            windex <= 0;
            write_addr <= 0;
            last_write <= 0;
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
            case (rstate)
                R_IDLE: if (!buffered && grant >= 0 && !failed) begin
                    owner <= grant;
                    cursor <= grant == CHANNELS-1 ? 0 : grant+1;
                    beats <= burst_size(src[grant], dst[grant], remaining[grant]);
                    index <= 0;
                    bad_read <= 0;
                    rstate <= R_ADDR;
                end
                R_ADDR: if (m_arready) rstate <= R_DATA;
                R_DATA: if (m_rvalid) begin
                    buffer[bank*MAX_BEATS+index] <= m_rdata;
                    if (m_rresp != 0) bad_read <= 1;
                    if (m_rlast) begin
                        buffered <= !discard;
                        buffered_error <= read_error;
                        rstate <= R_IDLE;
                        if (discard) begin
                            discard <= 0;
                            pending[owner] <= 0;
                            error[owner] <= 1;
                        end
                    end else if (index < beats-1'b1) index <= index+1'b1;
                    else bad_read <= 1;
                end
                default: rstate <= R_IDLE;
            endcase

            case (wstate)
                W_IDLE: if (buffered) begin
                    buffered <= 0;
                    if (buffered_error) begin
                        pending[owner] <= 0;
                        error[owner] <= 1;
                    end else begin
                        writer <= owner;
                        write_addr <= dst[owner];
                        wbeats <= beats;
                        wbank <= bank;
                        bank <= ~bank;
                        last_write <= remaining[owner] == beats*4;
                        // Reserve this burst before the next arbitration.
                        src[owner] <= src[owner] + beats*4;
                        dst[owner] <= dst[owner] + beats*4;
                        remaining[owner] <= remaining[owner] - beats*4;
                        windex <= 0;
                        aw_sent <= 0;
                        w_sent <= 0;
                        wstate <= W_SEND;
                    end
                end
                W_SEND: begin
                    if (m_awvalid && m_awready) aw_sent <= 1;
                    if (m_wvalid && m_wready) begin
                        if (m_wlast) w_sent <= 1;
                        else windex <= windex+1'b1;
                    end
                    if ((aw_sent || m_awready) &&
                        (w_sent || (m_wready && m_wlast))) wstate <= W_RESP;
                end
                W_RESP: if (m_bvalid) begin
                    wstate <= W_IDLE;
                    if (failed) begin
                        // Never retract stalled ARVALID. Drain any younger
                        // read of this command before reopening its slot.
                        if (owner == writer && rstate != R_IDLE && !read_end)
                            discard <= 1;
                        else begin
                            if (owner == writer) buffered <= 0;
                            error[writer] <= 1;
                            pending[writer] <= 0;
                        end
                    end else if (last_write) begin
                        done[writer] <= 1;
                        pending[writer] <= 0;
                    end
                end
                default: wstate <= W_IDLE;
            endcase
        end
    end
endmodule
