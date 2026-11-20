module fsm_task(input logic clk, rst, go, done, output logic busy);
  typedef enum logic [2:0] {IDLE, A, WAIT, B, C} st_t;
  st_t st, ret;
  task automatic launch(input st_t nxt);
    ret <= nxt;
    st <= WAIT;
  endtask
  always_ff @(posedge clk) begin
    case (st)
      IDLE: if (go) st <= A;
      A: launch(B);
      WAIT: if (done) st <= ret;
      B: launch(C);
      C: st <= IDLE;
      default: st <= IDLE;
    endcase
    if (rst) st <= IDLE;
  end
  assign busy = st != IDLE;
endmodule

module fsm_direct(input logic clk, rst, go, done, output logic busy);
  typedef enum logic [2:0] {IDLE, A, WAIT, B, C} st_t;
  st_t st, ret;
  always_ff @(posedge clk) begin
    case (st)
      IDLE: if (go) st <= A;
      A: begin ret <= B; st <= WAIT; end
      WAIT: if (done) st <= ret;
      B: begin ret <= C; st <= WAIT; end
      C: st <= IDLE;
      default: st <= IDLE;
    endcase
    if (rst) st <= IDLE;
  end
  assign busy = st != IDLE;
endmodule

module fsm_stall(input logic clk, rst, go, done, output logic busy);
  typedef enum logic [2:0] {IDLE, A, B, C} st_t;
  st_t st;
  logic waiting;
  always_ff @(posedge clk) begin
    if (waiting) begin
      if (done) waiting <= 1'b0;
    end else begin
      case (st)
        IDLE: if (go) st <= A;
        A: begin waiting <= 1'b1; st <= B; end
        B: begin waiting <= 1'b1; st <= C; end
        C: st <= IDLE;
        default: st <= IDLE;
      endcase
    end
    if (rst) begin st <= IDLE; waiting <= 1'b0; end
  end
  assign busy = st != IDLE || waiting;
endmodule

module fsm_stall_task(input logic clk, rst, go, done, output logic busy);
  typedef enum logic [2:0] {IDLE, A, B, C} st_t;
  st_t st;
  logic waiting;
  task automatic launch(input st_t nxt);
    waiting <= 1'b1;
    st <= nxt;
  endtask
  always_ff @(posedge clk) begin
    if (waiting) begin
      if (done) waiting <= 1'b0;
    end else begin
      case (st)
        IDLE: if (go) st <= A;
        A: launch(B);
        B: launch(C);
        C: st <= IDLE;
        default: st <= IDLE;
      endcase
    end
    if (rst) begin st <= IDLE; waiting <= 1'b0; end
  end
  assign busy = st != IDLE || waiting;
endmodule

module research_fsm_top(input logic clk, rst, go, done, output logic [3:0] busy);
  fsm_task u_task(.clk, .rst, .go, .done, .busy(busy[0]));
  fsm_direct u_direct(.clk, .rst, .go, .done, .busy(busy[1]));
  fsm_stall u_stall(.clk, .rst, .go, .done, .busy(busy[2]));
  fsm_stall_task u_stall_task(.clk, .rst, .go, .done, .busy(busy[3]));
endmodule
