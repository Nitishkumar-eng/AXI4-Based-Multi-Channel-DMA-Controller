`timescale 1ns/1ps
// Rising-edge samples are taken before the DUT updates its registers.
module tb_waveform;
    dma_fixture f();
    integer scenario, cycle=0;
    initial begin
        if (!$value$plusargs("case=%d",scenario)) scenario=0;
        if ($test$plusargs("dump")) begin
            $dumpfile("pravaha.vcd");
            $dumpvars(1,f);
        end
        f.run_case(scenario);
        $display("Checked scenario %0d",scenario);
        $finish;
    end
    always @(posedge f.clk) begin
        if (f.rst_n) begin
            $display("TRACE %0d %0d %b %b %b %b %b %b %b %b %b %b %b %b %h %h %h %h %h",
                     scenario,cycle,f.cmd_valid[0],f.cmd_ready[0],f.m_arvalid,f.m_arready,
                     f.m_rvalid,f.m_rready,f.m_awvalid,f.m_awready,f.m_wvalid,f.m_wready,
                     f.m_bvalid,f.m_bready,f.done,f.m_araddr,f.m_arlen,f.m_awaddr,f.m_wdata);
            cycle=cycle+1;
        end
    end
endmodule
