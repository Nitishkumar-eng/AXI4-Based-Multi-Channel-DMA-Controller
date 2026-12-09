// Compile with a simulator that provides Accellera UVM.
`timescale 1ns/1ps
module uvm_top_dma;
    import uvm_pkg::*;
    `include "uvm_macros.svh"
    dma_fixture fixture();

    // Keep timed signal drives in a static module process. The UVM driver
    // retires an item only after the fixture has checked the memory image.
    mailbox #(int) requests = new();
    mailbox #(int) responses = new();
    initial begin : bus_agent
        int id;
        forever begin
            requests.get(id);
            fixture.run_case(id);
            responses.put(id);
        end
    end

    class dma_scenario extends uvm_sequence_item;
        `uvm_object_utils(dma_scenario)
        int unsigned scenario_id;
        function new(string name="dma_scenario"); super.new(name); endfunction
    endclass

    class dma_sequence extends uvm_sequence #(dma_scenario);
        `uvm_object_utils(dma_sequence)
        function new(string name="dma_sequence"); super.new(name); endfunction
        task body();
            for (int id=0; id<8; id++) begin
                dma_scenario item=dma_scenario::type_id::create("item");
                start_item(item);
                item.scenario_id=id;
                finish_item(item);
            end
        endtask
    endclass

    class dma_driver extends uvm_driver #(dma_scenario);
        `uvm_component_utils(dma_driver)
        function new(string name,uvm_component parent); super.new(name,parent); endfunction
        task run_phase(uvm_phase phase);
            int completed;
            forever begin
                seq_item_port.get_next_item(req);
                requests.put(req.scenario_id);
                responses.get(completed);
                if (completed != req.scenario_id)
                    `uvm_fatal("ORDER", "Mismatched scenario response")
                seq_item_port.item_done();
            end
        endtask
    endclass

    class dma_test extends uvm_test;
        `uvm_component_utils(dma_test)
        uvm_sequencer #(dma_scenario) sequencer;
        dma_driver driver;
        function new(string name,uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sequencer=new("sequencer",this);
            driver=dma_driver::type_id::create("driver",this);
        endfunction
        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            driver.seq_item_port.connect(sequencer.seq_item_export);
        endfunction
        task run_phase(uvm_phase phase);
            dma_sequence seq=dma_sequence::type_id::create("seq");
            phase.raise_objection(this);
            seq.start(sequencer);
            fixture.report();
            phase.drop_objection(this);
        endtask
    endclass
    initial run_test("dma_test");
endmodule
