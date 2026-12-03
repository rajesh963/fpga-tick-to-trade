`default_nettype none
module tick_to_trade (
  input  wire         clk,
  input  wire         rst,
  input  wire         kill,
  output logic        ready,
  input  wire  [7:0]  s_data,
  input  wire         s_valid,
  input  wire         s_last,
  output logic [7:0]  m_data,
  output logic        m_valid,
  output logic        m_last,
  input  wire         m_ready,
  output logic        upd_valid,
  output logic        bid_valid,
  output logic [9:0]  bid_idx,
  output logic [31:0] bid_qty,
  output logic        ask_valid,
  output logic [9:0]  ask_idx,
  output logic [31:0] ask_qty,
  output logic [31:0] drop_count,
  output logic [31:0] order_count,
  output logic [31:0] reject_count,
  output logic        overrun
);
  logic        ev_valid, ev_is_buy;
  logic [2:0]  ev_type;
  logic [15:0] ev_locate;
  logic [63:0] ev_ref, ev_new_ref;
  logic [31:0] ev_shares, ev_price;

  itch_parser u_parser (
    .clk, .rst, .s_data, .s_valid, .s_last, .ev_valid, .ev_type, .ev_locate,
    .ev_ref, .ev_new_ref, .ev_is_buy, .ev_shares, .ev_price);

  order_book u_book (
    .clk, .rst, .ready, .ev_valid, .ev_type, .ev_locate, .ev_ref, .ev_new_ref,
    .ev_is_buy, .ev_shares, .ev_price, .upd_valid, .bid_valid, .bid_idx, .bid_qty,
    .ask_valid, .ask_idx, .ask_qty, .drop_count, .overrun);

  strategy_risk u_risk (
    .clk, .rst, .kill, .upd_valid, .bid_valid, .bid_idx, .bid_qty, .ask_valid,
    .ask_idx, .ask_qty, .m_data, .m_valid, .m_last, .m_ready, .order_count, .reject_count);
endmodule
`default_nettype wire
