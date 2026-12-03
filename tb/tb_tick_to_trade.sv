`timescale 1ns/1ps
module tb_tick_to_trade;
  logic clk = 0, rst = 1, kill = 0;
  always #2 clk = ~clk;
  logic [7:0] s_data = 0; logic s_valid = 0, s_last = 0;
  logic [7:0] m_data; logic m_valid, m_last, ready, upd_valid, bid_valid, ask_valid, overrun;
  logic [9:0] bid_idx, ask_idx;
  logic [31:0] bid_qty, ask_qty, drop_count, order_count, reject_count;
  logic m_ready = 1;

  tick_to_trade dut (.*);

  int fin, fbook, ford, code, gaps = 0;
  logic [8:0] word;
  int cyc = 0, t_ev = 0, t_upd_ev = 0;
  int umin = 1000000, umax = 0, un = 0, omin = 1000000, omax = 0, on = 0;
  longint usum = 0, osum = 0;
  logic mv_d = 0;
  string order_hex = "";

  // latency counts from the cycle that accepts a message's last byte
  always @(posedge clk) begin
    cyc <= cyc + 1;
    mv_d <= m_valid;
    if (dut.ev_valid && dut.ev_locate == 16'd1) t_ev = cyc - 1;
    if (upd_valid) begin
      int l; l = cyc - t_ev;
      t_upd_ev = t_ev;
      if (l < umin) umin = l; if (l > umax) umax = l; usum += l; un++;
      $fdisplay(fbook, "B %0d %0d %0d %0d", bid_valid ? int'(bid_idx) : -1, bid_qty,
                ask_valid ? int'(ask_idx) : -1, ask_qty);
    end
    if (m_valid && !mv_d) begin
      int l; l = cyc - t_upd_ev;
      if (l < omin) omin = l; if (l > omax) omax = l; osum += l; on++;
    end
    if (m_valid && m_ready) begin
      order_hex = {order_hex, $sformatf("%02x", m_data)};
      if (m_last) begin $fdisplay(ford, "O %s", order_hex); order_hex = ""; end
    end
  end

  initial begin
    void'($value$plusargs("gaps=%d", gaps));
    fin = $fopen("build/frames.hex", "r");
    fbook = $fopen("build/rtl_book.txt", "w");
    ford = $fopen("build/rtl_orders.txt", "w");
    if (fin == 0) $fatal(1, "run model/gen.py first");
    repeat (5) @(negedge clk);
    rst = 0;
    wait (ready);
    @(negedge clk);
    code = 1;
    while (code == 1) begin
      code = $fscanf(fin, "%h\n", word);
      if (code == 1) begin
      if (gaps != 0) while ($urandom_range(0, 3) == 0) begin s_valid = 0; @(negedge clk); end
      s_valid = 1; s_data = word[7:0]; s_last = word[8];
      @(negedge clk);
      if (word[8]) begin s_valid = 0; s_last = 0; repeat (12) @(negedge clk); end
      end
    end
    s_valid = 0;
    repeat (100) @(negedge clk);
    $fdisplay(fbook, "S %0d %0d %0d", drop_count, order_count, reject_count);
    if (overrun) $fatal(1, "book overrun");
    $display("book update latency (cycles): min %0d avg %0.2f max %0d, n=%0d", umin, real'(usum)/un, umax, un);
    if (on) $display("first order byte latency (cycles): min %0d avg %0.2f max %0d, n=%0d", omin, real'(osum)/on, omax, on);
    $finish;
  end
endmodule
