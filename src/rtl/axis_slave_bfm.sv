module axis_slave_bfm #(parameter
			ALWAYS_READY=1,
			FAIL_ON_MISMATCH=0,
			BFM_NAME="s_axis"
			) (conn);
   axis_if conn;

   typedef struct packed {
      logic [$bits(conn.tdata)-1:0] tdata;
      logic [$bits(conn.tstrb)-1:0] tstrb;
      logic [$bits(conn.tkeep)-1:0] tkeep;
      logic			     tlast;
      logic [$bits(conn.tid)-1:0  ] tid;
      logic [$bits(conn.tdest)-1:0] tdest;
      logic [$bits(conn.tuser)-1:0] tuser;
   } axis_beat_t;

   typedef mailbox		    #(axis_beat_t) axis_inbox_t;

   axis_inbox_t axis_inbox  = new();
   axis_inbox_t axis_expect = new();

   // Log every beat read and expected. Clear it for long tests
   logic verbose = 1'b1;

   /**************************************************************************
    * Backpressure
    *
    * While the BFM stalls, the master sees tready low and the BFM takes no
    * beat. Off by default: without a call to the tasks below nothing changes.
    *
    *   set_stall(pct)   stall in pct percent of the clock cycles, at random
    *   stall_for(n)     stall for the next n clock cycles
    *   stall_hold(1/0)  stall until told otherwise
    **************************************************************************/
   int	 stall_pct  = 0;
   int	 stall_cnt  = 0;
   logic stall_held = 1'b0;
   logic stall      = 1'b0;

   task set_stall(input int pct);
      stall_pct = pct;
   endtask // set_stall

   task stall_for(input int cycles);
      stall_cnt = cycles;
   endtask // stall_for

   task stall_hold(input logic hold);
      stall_held = hold;
   endtask // stall_hold

   // Changes on the inactive clock edge, so both sides see the same thing at
   // the active one
   always @(negedge conn.aclk) begin
      if (stall_cnt > 0) begin
	 stall     = 1'b1;
	 stall_cnt = stall_cnt - 1;
      end else begin
	 stall = stall_held || ($urandom_range(99) < stall_pct);
      end
   end

   /**************************************************************************
    * Read a valid AXIS beat [BLOCKING]
    *
    * Output a validly read AXIS beat the output lines as soon as one is
    * available.
    **************************************************************************/
   task read (
	       output logic [$bits(conn.tdata)-1:0] tdata,
	       output logic [$bits(conn.tstrb)-1:0] tstrb,
	       output logic [$bits(conn.tkeep)-1:0] tkeep,
	       output logic			     tlast,
	       output logic [$bits(conn.tid)-1:0  ] tid,
	       output logic [$bits(conn.tdest)-1:0] tdest,
	       output logic [$bits(conn.tuser)-1:0] tuser
	       );

      axis_beat_t temp;

      begin
	 // Get beat from mailbox
	 s_axis.get_beat(temp);

	 // Output that a beat was received
	 if (verbose) begin
	    $timeformat(-9, 2, " ns", 20);
	    $display("%t: %s - Received Data - Data: %X, Keep: %x, Last: %x, User: %x", $time, BFM_NAME, temp.tdata, temp.tkeep, temp.tlast, temp.tuser);
	 end

	 // Output the beat information to data lines
	 tdata = temp.tdata;
	 tstrb = temp.tstrb;
	 tkeep = temp.tkeep;
	 tlast = temp.tlast;
	 tid   = temp.tid;
	 tdest = temp.tdest;
	 tuser = temp.tuser;
      end
   endtask // write


   /**************************************************************************
    * Add a beat to the queue of AXIS beats to be expected
    **************************************************************************/
   task expect_beat (
		input logic [$bits(conn.tdata)-1:0] tdata = 0,
		input logic [$bits(conn.tstrb)-1:0] tstrb = 0,
		input logic [$bits(conn.tkeep)-1:0] tkeep = 0,
		input logic			     tlast = 0,
		input logic [$bits(conn.tid)-1:0]   tid = 0,
		input logic [$bits(conn.tdest)-1:0] tdest = 0,
		input logic [$bits(conn.tuser)-1:0] tuser = 0
	       );

      axis_beat_t temp;

      begin
	 temp.tdata  = tdata;
	 temp.tstrb  = tstrb;
	 temp.tkeep  = tkeep;
	 temp.tlast  = tlast;
	 temp.tid    = tid;
	 temp.tdest  = tdest;
	 temp.tuser  = tuser;

	 // Add output beat to mailbox
	 if (verbose) begin
	    $timeformat(-9, 2, " ns", 20);
	    $display("%t: %s - Expecting Data - Data: %X, Keep: %x, Last: %x, User: %x", $time, BFM_NAME, temp.tdata, temp.tkeep, temp.tlast, temp.tuser);
	 end
	 s_axis.expect_beat(temp);

      end
   endtask // expect_beat

   ////////////////////////////////////////////////////////////////////////////
   ////////////////////////////////////////////////////////////////////////////
   // Interface connections
   ////////////////////////////////////////////////////////////////////////////
   ////////////////////////////////////////////////////////////////////////////
   // Widths, from the parameters of the interface. Not $bits() of a variable
   // of the beat type: xsim 2024.2 works that out with the default parameters
   // of axis_if, and not with those of the one that is connected. Nor $bits()
   // of an interface signal, which Verilator does not take in a parameter.
   // (A width of 0 makes the signal [-1:0], two bits)
   localparam TUSER_WIDTH = conn.TUSER_BITS  > 0 ? conn.TUSER_BITS  : 2;
   localparam TDEST_WIDTH = conn.TDEST_BITS  > 0 ? conn.TDEST_BITS  : 2;
   localparam TID_WIDTH   = conn.TID_BITS    > 0 ? conn.TID_BITS    : 2;
   localparam TLAST_WIDTH = 1;
   localparam TKEEP_WIDTH = conn.TDATA_BYTES > 0 ? conn.TDATA_BYTES : 2;
   localparam TSTRB_WIDTH = conn.TDATA_BYTES > 0 ? conn.TDATA_BYTES : 2;
   localparam TDATA_WIDTH = conn.TDATA_BYTES > 0 ? conn.TDATA_BYTES * 8 : 2;

   localparam TUSER_BASE = 0;
   localparam TDEST_BASE = TUSER_BASE + TUSER_WIDTH;
   localparam TID_BASE   = TDEST_BASE + TDEST_WIDTH;
   localparam TLAST_BASE = TID_BASE   + TID_WIDTH;
   localparam TKEEP_BASE = TLAST_BASE + TLAST_WIDTH;
   localparam TSTRB_BASE = TKEEP_BASE + TKEEP_WIDTH;
   localparam TDATA_BASE = TSTRB_BASE + TSTRB_WIDTH;

   localparam HS_BUS_WIDTH = TUSER_WIDTH + TDEST_WIDTH + TID_WIDTH + TLAST_WIDTH + TKEEP_WIDTH + TSTRB_WIDTH + TDATA_WIDTH;

   // Write address channel
   handshake_if    #(.DATA_BITS(HS_BUS_WIDTH)) axis_conn(.clk(conn.aclk), .arstn(conn.aresetn));
   handshake_slave #(.IFACE_NAME({BFM_NAME, "_", "hs"}), .ALWAYS_READY('1), .FAIL_ON_MISMATCH(FAIL_ON_MISMATCH), .VERBOSE("FALSE")) s_axis (axis_conn);

   assign axis_conn.valid                                     = conn.tvalid & ~stall;
   assign conn.tready                                         = axis_conn.ready & ~stall;
   assign axis_conn.data[TDATA_WIDTH+TDATA_BASE-1:TDATA_BASE] = conn.tdata;
   assign axis_conn.data[TSTRB_WIDTH+TSTRB_BASE-1:TSTRB_BASE] = conn.tstrb;
   assign axis_conn.data[TKEEP_WIDTH+TKEEP_BASE-1:TKEEP_BASE] = conn.tkeep;
   assign axis_conn.data[TLAST_WIDTH+TLAST_BASE-1:TLAST_BASE] = conn.tlast;
   assign axis_conn.data[TID_WIDTH  +TID_BASE  -1:TID_BASE  ] = conn.tid;
   assign axis_conn.data[TDEST_WIDTH+TDEST_BASE-1:TDEST_BASE] = conn.tdest;
   assign axis_conn.data[TUSER_WIDTH+TUSER_BASE-1:TUSER_BASE] = conn.tuser;


endmodule // axis_slave_bfm
