// Top-of-book imbalance trigger with pre-trade risk checks, followed by a
// 14-byte simplified order message: 'O', token(4), side, quantity(4), price(4).
// The message is illustrative; it is not exchange-compliant OUCH.
`default_nettype none
module strategy_risk #(
  parameter logic [31:0] PRICE_BASE = 32'd1000000,
  parameter logic [31:0] ORDER_QTY  = 32'd100,
  parameter int          MAX_POS    = 1000,   // worst case: every order fills
  parameter int          MAX_ORDERS = 1000
)(
  input  wire         clk,
  input  wire         rst,
  input  wire         kill,
  input  wire         upd_valid,
  input  wire         bid_valid,
  input  wire  [9:0]  bid_idx,
  input  wire  [31:0] bid_qty,
  input  wire         ask_valid,
  input  wire  [9:0]  ask_idx,
  input  wire  [31:0] ask_qty,
  output logic [7:0]  m_data,
  output logic        m_valid,
  output logic        m_last,
  input  wire         m_ready,
  output logic [31:0] order_count,
  output logic [31:0] reject_count
);
  wire two_sided = bid_valid && ask_valid && bid_idx < ask_idx;
  wire want_buy  = two_sided && {2'b0, bid_qty} >= {ask_qty, 2'b0};
  wire want_sell = two_sided && {2'b0, ask_qty} >= {bid_qty, 2'b0};

  logic       prev_buy, prev_sell;
  logic       s1_valid, s1_buy;
  logic [9:0] s1_idx;
  logic signed [31:0] position;

  wire risk_ok = !kill && !m_valid && order_count < MAX_ORDERS &&
                 (s1_buy ? position + $signed(ORDER_QTY) <=  MAX_POS
                         : position - $signed(ORDER_QTY) >= -MAX_POS);

  logic [111:0] shreg;
  logic [3:0]   left;
  assign m_data = shreg[111:104];
  assign m_last = m_valid && left == 4'd1;

  always_ff @(posedge clk) begin
    // stage 1: trigger once when a signal appears
    s1_valid <= 1'b0;
    if (upd_valid) begin
      prev_buy  <= want_buy;
      prev_sell <= want_sell;
      s1_valid  <= (want_buy && !prev_buy) || (want_sell && !prev_sell);
      s1_buy    <= want_buy;
      s1_idx    <= want_buy ? ask_idx : bid_idx;
    end

    if (m_valid && m_ready) begin
      shreg <= {shreg[103:0], 8'h00};
      left  <= left - 4'd1;
      if (left == 4'd1) m_valid <= 1'b0;
    end

    // stage 2: risk check and message build
    if (s1_valid) begin
      if (risk_ok) begin
        shreg <= {8'h4F, order_count + 32'd1, s1_buy ? 8'h42 : 8'h53, ORDER_QTY,
                  PRICE_BASE + 32'(s1_idx) * 32'd100};
        left <= 4'd14;
        m_valid <= 1'b1;
        order_count <= order_count + 32'd1;
        position <= s1_buy ? position + $signed(ORDER_QTY) : position - $signed(ORDER_QTY);
      end else reject_count <= reject_count + 32'd1;
    end

    if (rst) begin
      prev_buy <= 1'b0; prev_sell <= 1'b0; s1_valid <= 1'b0; m_valid <= 1'b0; left <= '0;
      position <= '0; order_count <= '0; reject_count <= '0;
    end
  end

`ifdef FORMAL_SIM
  // simulation-time safety assertions
  always_ff @(posedge clk) if (!rst) begin
    assert (position <= MAX_POS && position >= -MAX_POS) else $error("position limit");
    assert (order_count <= MAX_ORDERS) else $error("order limit");
  end
`endif
endmodule
`default_nettype wire
