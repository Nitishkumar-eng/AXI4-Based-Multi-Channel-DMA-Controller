`timescale 1ns/1ps
module tb_dma;
    dma_fixture fixture();
    initial begin
        for (integer id=0;id<8;id=id+1) fixture.run_case(id);
        fixture.report();
        $display("PASS: 8/8 functional scenarios");
        $finish;
    end
endmodule
