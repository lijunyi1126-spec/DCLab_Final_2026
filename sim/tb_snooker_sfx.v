// tb_snooker_sfx.v - replays tb_events.txt into snooker_sfx and writes every sample to rtl_out.txt.
// Then: python3 compare_rtl.py  (must report 0 mismatches against expected_out.txt)
//
//   python3 sfx_model.py consts && python3 sfx_model.py vectors
//   iverilog -g2005 -o tb_sfx tb_snooker_sfx.v snooker_sfx.v && vvp tb_sfx
//   python3 compare_rtl.py
//
// The DUT runs with CLK_HZ = 128 * FS so the simulation is fast; the RTL is the same at 65 MHz.
`timescale 1ns/1ps
module tb_snooker_sfx;
    localparam integer FS = 48000;
    localparam integer CLK_HZ = FS * 128;

    reg        clk = 1'b0, rst = 1'b1;
    reg        hit_stb = 1'b0, pocket_stb = 1'b0;
    reg  [7:0] hit_vel = 8'd0;
    wire signed [15:0] sample;
    wire       sample_stb, pdm_out;

    snooker_sfx #(.CLK_HZ(CLK_HZ), .FS(FS)) dut (
        .clk(clk), .rst(rst), .hit_stb(hit_stb), .hit_vel(hit_vel), .pocket_stb(pocket_stb),
        .sample(sample), .sample_stb(sample_stb), .pdm_out(pdm_out));

    always #5 clk = ~clk;

    integer fe, fo, r, n, i, have, ev_idx, ev_kind, ev_vel, n_ev;
    initial begin
        fe = $fopen("tb_events.txt", "r");
        fo = $fopen("rtl_out.txt", "w");
        if (fe == 0) begin $display("ERROR: tb_events.txt not found"); $finish; end
        r = $fscanf(fe, "%d\n", n);
        have = ($fscanf(fe, "%d %d %d\n", ev_idx, ev_kind, ev_vel) == 3);
        n_ev = 0;

        repeat (4) @(negedge clk);
        rst = 1'b0;

        for (i = 0; i < n; i = i + 1) begin
            // events consumed by sample i: pulse each for exactly one clock
            while (have && ev_idx == i) begin
                @(negedge clk);
                if (ev_kind == 1) begin hit_stb = 1'b1; hit_vel = ev_vel; end
                else begin pocket_stb = 1'b1; hit_vel = ev_vel; end
                @(negedge clk);
                hit_stb = 1'b0; pocket_stb = 1'b0;
                n_ev = n_ev + 1;
                have = ($fscanf(fe, "%d %d %d\n", ev_idx, ev_kind, ev_vel) == 3);
            end
            // wait for sample i
            @(negedge clk);
            while (!sample_stb) @(negedge clk);
            $fwrite(fo, "%0d\n", sample);
        end
        $fclose(fo);
        $display("tb_snooker_sfx: %0d samples, %0d events written to rtl_out.txt", n, n_ev);
        $finish;
    end
endmodule
