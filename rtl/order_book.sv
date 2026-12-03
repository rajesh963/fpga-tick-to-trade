// Single-symbol limit order book.
//  - direct-mapped order-reference table in block RAM (collisions drop and count)
//  - per-price share totals for NLVL one-cent levels above PRICE_BASE
//  - two-level occupancy bitmap with pipelined best bid / best ask search
`default_nettype none
module order_book #(
  parameter logic [15:0] LOCATE     = 16'd1,
  parameter logic [31:0] PRICE_BASE = 32'd1000000,  // $100.0000
  parameter int          AW         = 12            // order table address bits
)(
  input  wire         clk,
  input  wire         rst,
  output logic        ready,
  input  wire         ev_valid,
  input  wire  [2:0]  ev_type,
  input  wire  [15:0] ev_locate,
  input  wire  [63:0] ev_ref,
  input  wire  [63:0] ev_new_ref,
  input  wire         ev_is_buy,
  input  wire  [31:0] ev_shares,
  input  wire  [31:0] ev_price,
  output logic        upd_valid,   // pulses once the book reflects an event
  output logic        bid_valid,
  output logic [9:0]  bid_idx,
  output logic [31:0] bid_qty,
  output logic        ask_valid,
  output logic [9:0]  ask_idx,
  output logic [31:0] ask_qty,
  output logic [31:0] drop_count,  // collisions, unknown refs, out-of-window prices
  output logic        overrun      // event arrived while busy (sticky)
);
  localparam int ENTRY_W = 1 + 64 + 1 + 10 + 32;  // valid, ref, side, level, qty

  typedef enum logic [3:0] {
    S_INIT, S_IDLE, S_PRICE, S_PCHK, S_ORD_RD, S_ORD_WAIT, S_ORD_USE,
    S_LVL_RD, S_LVL_WR, S_SCAN1, S_SCAN2, S_SCAN3, S_BEST_RD, S_BEST_WAIT,
    S_BEST_BID, S_BEST_ASK
  } state_t;
  state_t state;

  (* ram_style = "block" *) logic [ENTRY_W-1:0] ord_mem [0:(1<<AW)-1];
  (* ram_style = "block" *) logic [31:0]        lvl_mem [0:2047];     // {side, level}
  logic [AW-1:0]      ord_addr;
  logic               ord_we, lvl_we;
  logic [ENTRY_W-1:0] ord_wdata, ord_q;
  logic [10:0]        lvl_addr;
  logic [31:0]        lvl_wdata, lvl_q;

  always_ff @(posedge clk) begin
    if (ord_we) ord_mem[ord_addr] <= ord_wdata;
    ord_q <= ord_mem[ord_addr];
    if (lvl_we) lvl_mem[lvl_addr] <= lvl_wdata;
    lvl_q <= lvl_mem[lvl_addr];
  end

  function automatic logic [AW-1:0] hash(input logic [63:0] r);
    hash = r[AW-1:0] ^ r[2*AW-1:AW];
  endfunction

  // latched event
  logic [2:0]  typ;
  logic [63:0] ref_q, new_ref_q;
  logic        buy_q;
  logic [31:0] shr_q, price_q;
  logic        phase;      // 1 while inserting the new order of a replace

  // price -> level index: multiply by ceil(2^26/100) instead of dividing
  logic [31:0] delta;
  logic [37:0] prod;
  logic        below;
  wire [11:0]  qidx   = prod[37:26];
  wire [31:0]  qback  = 32'(qidx) * 32'd100;
  wire         px_ok  = !below && delta < 32'd102400 && qback == delta;
  logic        px_ok_q;    // registered to cut the DSP-to-compare-to-write path

  // pending level modification
  logic        m_side;       // 1 = bid
  logic [9:0]  m_idx;
  logic        m_add;
  logic [31:0] m_qty;

  logic [1023:0] occ_bid, occ_ask;
  logic [31:0]   sum_bid, sum_ask;
  logic [4:0]    gb, ga;

  function automatic logic [4:0] hi32(input logic [31:0] v);
    hi32 = '0;
    for (int i = 0; i < 32; i++) if (v[i]) hi32 = 5'(i);
  endfunction
  function automatic logic [4:0] lo32(input logic [31:0] v);
    lo32 = '0;
    for (int i = 31; i >= 0; i--) if (v[i]) lo32 = 5'(i);
  endfunction

  always_ff @(posedge clk) begin
    for (int g = 0; g < 32; g++) begin
      sum_bid[g] <= |occ_bid[g*32 +: 32];
      sum_ask[g] <= |occ_ask[g*32 +: 32];
    end
  end

  wire              e_valid = ord_q[ENTRY_W-1];
  wire [63:0]       e_ref   = ord_q[106:43];
  wire              e_side  = ord_q[42];
  wire [9:0]        e_idx   = ord_q[41:32];
  wire [31:0]       e_qty   = ord_q[31:0];
  wire              hit     = e_valid && e_ref == ref_q;
  wire              is_ins  = typ == 3'd0 || phase;
  wire              full    = typ == 3'd3 || typ == 3'd4 || shr_q >= e_qty;

  wire [31:0] lvl_new = m_add ? lvl_q + m_qty : lvl_q - m_qty;
  // same as lvl_new != 0, without waiting for the carry chain
  wire        lvl_nz  = m_add || lvl_q != m_qty;

  always_ff @(posedge clk) begin
    ord_we <= 1'b0;
    lvl_we <= 1'b0;
    upd_valid <= 1'b0;
    if (ev_valid && state != S_IDLE && ev_locate == LOCATE) overrun <= 1'b1;

    case (state)
      S_INIT: begin   // clear both RAMs after reset
        ord_we <= 1'b1; ord_wdata <= '0;
        lvl_we <= 1'b1; lvl_wdata <= '0;
        if (ord_we) begin
          ord_addr <= ord_addr + 1'b1;
          lvl_addr <= lvl_addr + 1'b1;
          if (&ord_addr) begin ord_we <= 1'b0; lvl_we <= 1'b0; state <= S_IDLE; ready <= 1'b1; end
        end
      end

      S_IDLE: if (ev_valid && ev_locate == LOCATE) begin
        typ <= ev_type; ref_q <= ev_ref; new_ref_q <= ev_new_ref; buy_q <= ev_is_buy;
        shr_q <= ev_shares; price_q <= ev_price; phase <= 1'b0;
        ord_addr <= hash(ev_ref);
        state <= (ev_type == 3'd0) ? S_PRICE : S_ORD_WAIT;
      end

      S_PRICE: begin
        below <= price_q < PRICE_BASE;
        delta <= price_q - PRICE_BASE;
        state <= S_PCHK;
      end
      S_PCHK: begin
        prod  <= 38'(delta[16:0]) * 38'd671089;
        state <= S_ORD_RD;
      end
      S_ORD_RD: begin
        ord_addr <= hash(phase ? new_ref_q : ref_q);
        state <= S_ORD_WAIT;
      end
      S_ORD_WAIT: begin px_ok_q <= px_ok; state <= S_ORD_USE; end

      S_ORD_USE: begin
        // Data registers load whether or not the event is accepted; only the
        // write enable and next state depend on the tag compare (timing).
        if (is_ins) begin
          ord_wdata <= {1'b1, phase ? new_ref_q : ref_q, buy_q, qidx[9:0], shr_q};
          m_side <= buy_q; m_idx <= qidx[9:0]; m_add <= 1'b1; m_qty <= shr_q;
          lvl_addr <= {buy_q, qidx[9:0]};
        end else begin
          ord_wdata <= full ? '0 : {1'b1, ref_q, e_side, e_idx, e_qty - shr_q};
          buy_q  <= e_side;
          m_side <= e_side; m_idx <= e_idx; m_add <= 1'b0; m_qty <= full ? e_qty : shr_q;
          lvl_addr <= {e_side, e_idx};
        end
        if (is_ins ? (!px_ok_q || shr_q == 0 || e_valid) : !hit) begin
          drop_count <= drop_count + 1;
          state <= S_SCAN1;            // a replace may already have removed the old order
        end else begin
          ord_we <= 1'b1;
          state <= S_LVL_RD;
        end
      end

      S_LVL_RD: state <= S_LVL_WR;
      S_LVL_WR: begin
        lvl_we <= 1'b1; lvl_wdata <= lvl_new;
        if (m_side) occ_bid[m_idx] <= lvl_nz;
        else        occ_ask[m_idx] <= lvl_nz;
        if (typ == 3'd4 && !phase) begin phase <= 1'b1; state <= S_PRICE; end
        else state <= S_SCAN1;
      end

      S_SCAN1: state <= S_SCAN2;       // summary bits settle
      S_SCAN2: begin
        bid_valid <= |sum_bid; ask_valid <= |sum_ask;
        gb <= hi32(sum_bid);   ga <= lo32(sum_ask);
        state <= S_SCAN3;
      end
      S_SCAN3: begin
        bid_idx <= {gb, hi32(occ_bid[{gb, 5'd0} +: 32])};
        ask_idx <= {ga, lo32(occ_ask[{ga, 5'd0} +: 32])};
        state <= S_BEST_RD;
      end
      S_BEST_RD:   begin lvl_addr <= {1'b1, bid_idx}; state <= S_BEST_WAIT; end
      S_BEST_WAIT: begin lvl_addr <= {1'b0, ask_idx}; state <= S_BEST_BID; end
      S_BEST_BID:  begin bid_qty <= bid_valid ? lvl_q : '0; state <= S_BEST_ASK; end
      S_BEST_ASK:  begin ask_qty <= ask_valid ? lvl_q : '0; upd_valid <= 1'b1; state <= S_IDLE; end
      default: state <= S_IDLE;
    endcase

    if (rst) begin
      state <= S_INIT; ready <= 1'b0; ord_addr <= '0; lvl_addr <= '0; ord_we <= 1'b0; lvl_we <= 1'b0;
      occ_bid <= '0; occ_ask <= '0; drop_count <= '0; overrun <= 1'b0; upd_valid <= 1'b0;
      bid_valid <= 1'b0; ask_valid <= 1'b0; bid_idx <= '0; ask_idx <= '0; bid_qty <= '0; ask_qty <= '0;
    end
  end
endmodule
`default_nettype wire
