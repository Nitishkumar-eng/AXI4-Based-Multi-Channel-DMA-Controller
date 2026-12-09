`timescale 1ns/1ps
module dma_fixture;
    localparam C=3, B=8, WORDS=8192;
    bit clk;
    always #5 clk = ~clk;
    reg rst_n=0;
    reg [C-1:0] cmd_valid=0;
    reg [C*32-1:0] cmd_src=0, cmd_dst=0, cmd_bytes=0;
    wire [C-1:0] cmd_ready, done, error;
    wire [31:0] m_araddr,m_awaddr,m_wdata;
    wire [7:0] m_arlen,m_awlen;
    wire [2:0] m_arsize,m_awsize;
    wire [1:0] m_arburst,m_awburst;
    wire [3:0] m_wstrb;
    wire m_arvalid,m_awvalid,m_rready,m_wvalid,m_wlast,m_bready;
    reg [31:0] m_rdata;
    reg [1:0] m_rresp,m_bresp;
    reg m_rvalid,m_rlast,m_bvalid;
    reg [31:0] random_state,seed;
    initial if (!$value$plusargs("seed=%d",seed) || seed==0) seed=1;
    always @(posedge clk)
        if (!rst_n) random_state<=seed;
        else random_state<={random_state[30:0],random_state[31]^random_state[21]^random_state[1]^random_state[0]};
    wire m_arready=rst_n && random_state[1];
    integer mode=0;
    reg got_aw,got_last,reading;
    // Modes 1 and 2 force opposite AW/W orderings with legal backpressure.
    wire m_awready=rst_n && !got_aw && random_state[4] && (mode!=1 || got_last);
    wire m_wready=rst_n && !got_last && random_state[7] && (mode!=2 || got_aw);
    pravaha_dma #(.CHANNELS(C), .MAX_BEATS(B)) dut(.*);

    reg [31:0] mem[0:WORDS-1], expected_mem[0:WORDS-1], payload[0:B-1];
    integer overlap;
    integer ra,wa,rleft,awbeats,nw,j,reads,writes,fail_read_at,fail_write_at;
    integer src_log[0:255],size_log[0:255];
    integer hits[0:7];
    reg [C-1:0] seen_done,seen_error;
    reg ar_stall,aw_stall,w_stall;
    reg [39:0] held_ar,held_aw;
    reg [36:0] held_w;
    always @(posedge clk) begin
        if (!rst_n) begin
            m_rvalid<=0; m_bvalid<=0; reading<=0; got_aw<=0; got_last<=0;
            overlap<=0; nw<=0; reads<=0; writes<=0; seen_done<=0; seen_error<=0;
            ar_stall<=0; aw_stall<=0; w_stall<=0;
        end else begin
            if (m_rready && (m_wvalid || m_awvalid || m_bready)) overlap<=overlap+1;
            if ((seen_done|seen_error) & (done|error) || (done & error))
                $fatal(1,"duplicate completion");
            seen_done<=seen_done|done;
            seen_error<=seen_error|error;
            if (ar_stall && (!m_arvalid || {m_araddr,m_arlen}!==held_ar)) $fatal(1,"AR changed during stall");
            if (aw_stall && (!m_awvalid || {m_awaddr,m_awlen}!==held_aw)) $fatal(1,"AW changed during stall");
            if (w_stall && (!m_wvalid || {m_wdata,m_wstrb,m_wlast}!==held_w)) $fatal(1,"W changed during stall");
            ar_stall<=m_arvalid&&!m_arready; held_ar<={m_araddr,m_arlen};
            aw_stall<=m_awvalid&&!m_awready; held_aw<={m_awaddr,m_awlen};
            w_stall<=m_wvalid&&!m_wready; held_w<={m_wdata,m_wstrb,m_wlast};
            if (m_arvalid && m_arready) begin
                if (reading || m_araddr[11:0]+4*(m_arlen+1)>4096 ||
                    m_arlen>=B || m_arsize!==2 || m_arburst!==1 || m_araddr/4+m_arlen>=WORDS)
                    $fatal(1,"invalid read burst");
                reading<=1; ra<=m_araddr/4; rleft<=m_arlen+1;
                src_log[reads]<=m_araddr; size_log[reads]<=m_arlen+1; reads<=reads+1;
            end
            if (reading && !m_rvalid && random_state[12]) begin
                m_rvalid<=1; m_rdata<=mem[ra]; m_rlast<=rleft==1;
                m_rresp<=(reads==fail_read_at && rleft==2) ? 2'b10 : 0;
            end
            if (m_rvalid && m_rready) begin
                m_rvalid<=0; ra<=ra+1; rleft<=rleft-1;
                if (m_rlast) reading<=0;
            end
            if (m_awvalid && m_awready) begin
                if (m_awaddr[11:0]+4*(m_awlen+1)>4096 || m_awlen>=B ||
                    m_awsize!==2 || m_awburst!==1 || m_awaddr/4+m_awlen>=WORDS)
                    $fatal(1,"invalid write burst");
                got_aw<=1; wa<=m_awaddr/4; awbeats<=m_awlen+1;
            end
            if (m_wvalid && m_wready) begin
                if (nw>=B || m_wstrb!==4'hf) $fatal(1,"invalid W beat");
                payload[nw]<=m_wdata; nw<=nw+1;
                if (m_wlast) got_last<=1;
            end
            if (got_aw && got_last && !m_bvalid && random_state[16]) begin
                if (nw!=awbeats) $fatal(1,"WLAST/AWLEN mismatch");
                // This memory model discards the burst on injected write failure.
                if (writes+1!=fail_write_at)
                    for (j=0;j<nw;j=j+1) mem[wa+j]<=payload[j];
                m_bresp<=writes+1==fail_write_at ? 2'b10 : 0;
                m_bvalid<=1; writes<=writes+1;
            end
            if (m_bvalid && m_bready) begin
                m_bvalid<=0; got_aw<=0; got_last<=0; nw<=0;
            end
        end
    end

    task automatic command(input integer ch,s,d,n, copied);
        integer k;
        begin
            cmd_valid[ch]=1; cmd_src[ch*32+:32]=s;
            cmd_dst[ch*32+:32]=d; cmd_bytes[ch*32+:32]=n;
            for (k=0;k<copied;k=k+4) expected_mem[(d+k)/4]=mem[(s+k)/4];
        end
    endtask

    task automatic run_case(input integer id);
        integer k,cycles;
        reg [C-1:0] good,bad;
        begin
            @(negedge clk); rst_n=0; cmd_valid=0;
            repeat (3) @(negedge clk);
            for (k=0;k<WORDS;k=k+1) begin
                mem[k]=(k*32'h9e3779b9)^seed;
                expected_mem[k]=mem[k];
            end
            mode=0; fail_read_at=-1; fail_write_at=-1; good=1; bad=0;
            rst_n=1;
            case (id)
                0: command(0,64,8192,4,4);
                1: begin mode=1; command(0,4088,12288,44,44); end
                2: begin mode=2; command(0,256,12284,48,48); end
                3: begin
                    good=7;
                    for (k=0;k<C;k=k+1) command(k,128*k,16384+128*k,68,68);
                end
                4: begin
                    good=0; bad=7;
                    command(0,0,8192,0,0); command(1,3,8192,4,0); command(2,0,8192,7,0);
                end
                5: begin
                    fail_read_at=2; good=0; bad=1; command(0,128,8192,80,32);
                end
                6: begin
                    fail_write_at=2; good=0; bad=1; command(0,128,8192,80,32);
                end
                7: begin
                    good=0; bad=7;
                    command(0,-4,8192,8,0); command(1,0,-4,8,0); command(2,0,8193,4,0);
                end
                default: $fatal(1,"unknown test");
            endcase
            #1;
            if ((cmd_ready & cmd_valid)!==cmd_valid) $fatal(1,"command refused");
            @(negedge clk); cmd_valid=0;
            cycles=0;
            while ((seen_done|seen_error)!=(good|bad) && cycles<10000) begin
                @(negedge clk); cycles=cycles+1;
            end
            repeat (3) @(negedge clk);
            if (seen_done!==good || seen_error!==bad || cmd_ready!=={C{1'b1}})
                $fatal(1,"case %0d status done=%b error=%b",id,seen_done,seen_error);
            for (k=0;k<WORDS;k=k+1)
                if (mem[k]!==expected_mem[k]) $fatal(1,"case %0d word %0d mismatch",id,k);
            case (id)
                0: if (reads!=1 || writes!=1 || size_log[0]!=1) $fatal;
                1: if (reads!=3 || size_log[0]!=2 || size_log[1]!=8 || size_log[2]!=1) $fatal;
                2: if (reads!=3 || size_log[0]!=1 || size_log[1]!=8 || size_log[2]!=3) $fatal;
                3: begin
                    if (reads!=9 || writes!=9) $fatal;
                    for (k=0;k<9;k=k+1)
                        if (src_log[k]!=(k%3)*128+(k/3)*32) $fatal(1,"arbitration order");
                end
                4,7: if (reads!=0 || writes!=0) $fatal;
                5: if (reads!=2 || writes!=1) $fatal;
                6: if (reads!=3 || writes!=2) $fatal;
            endcase
            if (id==3 && overlap==0) $fatal(1,"no read/write overlap");
            $display("METRIC case=%0d cycles=%0d overlap=%0d",id,cycles,overlap);
            hits[id]=hits[id]+1;
        end
    endtask
    initial for (integer h=0;h<8;h=h+1) hits[h]=0;
    task automatic report;
        for (integer h=0;h<8;h=h+1) begin
            if (!hits[h]) $fatal(1,"coverage hole %0d",h);
            $display("scenario[%0d] hits=%0d",h,hits[h]);
        end
    endtask
endmodule
