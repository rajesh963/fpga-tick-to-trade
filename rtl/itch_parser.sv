// Byte-serial Ethernet / IPv4 / UDP / MoldUDP64 / ITCH 5.0 parser.
// Assumes: no VLAN tag, IHL = 5, FCS stripped, checksums handled upstream.
// Decodes order messages A, F, E, C, X, D, U; all others are skipped.
`default_nettype none
module itch_parser #(
  parameter logic [15:0] UDP_PORT = 16'd26400
)(
  input  wire         clk,
  input  wire         rst,
  input  wire  [7:0]  s_data,
  input  wire         s_valid,
  input  wire         s_last,
  output logic        ev_valid,
  output logic [2:0]  ev_type,    // 0 add, 1 execute, 2 cancel, 3 delete, 4 replace
  output logic [15:0] ev_locate,
  output logic [63:0] ev_ref,
  output logic [63:0] ev_new_ref,
  output logic        ev_is_buy,
  output logic [31:0] ev_shares,
  output logic [31:0] ev_price
);
  localparam int HDR_LEN = 62;    // 14 eth + 20 ip + 8 udp + 20 mold

  typedef enum logic [2:0] {S_HDR, S_LEN_HI, S_LEN_LO, S_BODY, S_DRAIN} state_t;
  state_t      state;
  logic [5:0]  hcnt;
  logic        hdr_ok;
  logic [15:0] msg_left, msg_len, bcnt;
  logic [7:0]  b [0:39];

  // The byte arriving this cycle completes the message, so merge it in.
  function automatic logic [7:0] byte_at(input int i);
    byte_at = (bcnt == 16'(i)) ? s_data : b[i];
  endfunction
  function automatic logic [31:0] be32(input int i);
    be32 = {byte_at(i), byte_at(i+1), byte_at(i+2), byte_at(i+3)};
  endfunction
  function automatic logic [63:0] be64(input int i);
    be64 = {be32(i), be32(i+4)};
  endfunction

  wire body_end = s_valid && state == S_BODY && bcnt == msg_len - 16'd1;

  always_ff @(posedge clk) begin
    ev_valid <= 1'b0;
    if (s_valid && state == S_BODY && bcnt < 16'd40) b[bcnt[5:0]] <= s_data;

    if (body_end) begin
      ev_locate  <= {byte_at(1), byte_at(2)};
      ev_ref     <= be64(11);
      ev_new_ref <= be64(19);
      ev_is_buy  <= byte_at(19) == "B";
      case (byte_at(0))
        "A", "F": if (msg_len == (byte_at(0) == "A" ? 16'd36 : 16'd40)) begin
          ev_valid <= 1'b1; ev_type <= 3'd0; ev_shares <= be32(20); ev_price <= be32(32);
        end
        "E", "C": if (msg_len == (byte_at(0) == "E" ? 16'd31 : 16'd36)) begin
          ev_valid <= 1'b1; ev_type <= 3'd1; ev_shares <= be32(19); ev_price <= '0;
        end
        "X": if (msg_len == 16'd23) begin
          ev_valid <= 1'b1; ev_type <= 3'd2; ev_shares <= be32(19); ev_price <= '0;
        end
        "D": if (msg_len == 16'd19) begin
          ev_valid <= 1'b1; ev_type <= 3'd3; ev_shares <= '0; ev_price <= '0;
        end
        "U": if (msg_len == 16'd35) begin
          ev_valid <= 1'b1; ev_type <= 3'd4; ev_shares <= be32(27); ev_price <= be32(31);
        end
        default: ;
      endcase
    end

    if (s_valid) begin
      case (state)
        S_HDR: begin
          hcnt <= hcnt + 6'd1;
          case (hcnt)
            6'd12: if (s_data != 8'h08) hdr_ok <= 1'b0;
            6'd13: if (s_data != 8'h00) hdr_ok <= 1'b0;
            6'd14: if (s_data != 8'h45) hdr_ok <= 1'b0;
            6'd23: if (s_data != 8'd17) hdr_ok <= 1'b0;
            6'd36: if (s_data != UDP_PORT[15:8]) hdr_ok <= 1'b0;
            6'd37: if (s_data != UDP_PORT[7:0])  hdr_ok <= 1'b0;
            6'd60: msg_left[15:8] <= s_data;
            default: ;
          endcase
          if (hcnt == 6'(HDR_LEN-1)) begin
            msg_left[7:0] <= s_data;
            // 0xFFFF is MoldUDP64 end-of-session; 0 is a heartbeat.
            state <= (hdr_ok && {msg_left[15:8], s_data} != 16'd0 &&
                      {msg_left[15:8], s_data} != 16'hFFFF) ? S_LEN_HI : S_DRAIN;
          end
        end
        S_LEN_HI: begin msg_len[15:8] <= s_data; state <= S_LEN_LO; end
        S_LEN_LO: begin
          msg_len[7:0] <= s_data;
          bcnt <= '0;
          state <= ({msg_len[15:8], s_data} == 16'd0) ? S_DRAIN : S_BODY;
        end
        S_BODY: begin
          bcnt <= bcnt + 16'd1;
          if (body_end) begin
            msg_left <= msg_left - 16'd1;
            state <= (msg_left == 16'd1) ? S_DRAIN : S_LEN_HI;
          end
        end
        default: ;
      endcase
      if (s_last) begin state <= S_HDR; hcnt <= '0; hdr_ok <= 1'b1; end
    end

    if (rst) begin state <= S_HDR; hcnt <= '0; hdr_ok <= 1'b1; ev_valid <= 1'b0; end
  end
endmodule
`default_nettype wire
