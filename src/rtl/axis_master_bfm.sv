module axis_master_bfm #(parameter
			 BFM_NAME="m_axis"
			 ) (conn);
   axis_if conn;

   // NOTE: This needs to be consistent with the offset ordering in the
   // interface assignments in the bottom section.
   typedef struct packed {
      logic [$bits(conn.tdata)-1:0] tdata;
      logic [$bits(conn.tstrb)-1:0] tstrb;
      logic [$bits(conn.tkeep)-1:0] tkeep;
      logic                          tlast;
      logic [$bits(conn.tid)-1:0  ] tid;
      logic [$bits(conn.tdest)-1:0] tdest;
      logic [$bits(conn.tuser)-1:0] tuser;
   } axis_beat_t;

   typedef mailbox		    #(axis_beat_t) axis_inbox_t;

   axis_inbox_t axis_inbox  = new();
   // axis_inbox_t axis_expect = new();

   // Log every beat queued. Clear it for long tests
   logic verbose = 1'b1;

   /**************************************************************************
    * Gaps
    *
    * While the BFM pauses, tvalid is low and the next beat waits. A beat that
    * has been offered stays offered until it is taken, as the protocol
    * demands. Off by default: without a call to the tasks below nothing
    * changes.
    *
    *   set_gap(pct)     pause in pct percent of the clock cycles, at random
    *   pause_for(n)     pause for the next n clock cycles a pause may start in
    **************************************************************************/
   int	 gap_pct   = 0;
   int	 gap_cnt   = 0;
   logic gap       = 1'b0;
   logic offered   = 1'b0;   // A beat was on offer at the last clock edge and was not taken

   task set_gap(input int pct);
      gap_pct = pct;
   endtask // set_gap

   task pause_for(input int cycles);
      gap_cnt = cycles;
   endtask // pause_for

   always @(posedge conn.aclk) offered = conn.tvalid && !conn.tready;

   /**************************************************************************
    * Add a beat to the queue of AXIS beats to be written
    **************************************************************************/
   task write (
		input logic [$bits(conn.tdata)-1:0] tdata = 0,
		input logic [$bits(conn.tstrb)-1:0] tstrb = 0,
		input logic [$bits(conn.tkeep)-1:0] tkeep = 0,
		input logic                          tlast = 0,
		input logic [$bits(conn.tid)-1:0  ] tid = 0,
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
	    $display("%t: %s - Write Data - Data: %X, Keep: %x, Last: %x, User: %x", $time, BFM_NAME, temp.tdata, temp.tkeep, temp.tlast, temp.tuser);
	    $display("%t: %s - Write Data - Data: %X", $time, BFM_NAME, temp);
	 end
	 m_axis.put_simple_beat(temp);

      end
   endtask // write


   ////////////////////////////////////////////////////////////////////////////
   ////////////////////////////////////////////////////////////////////////////
   // Interface connections
   ////////////////////////////////////////////////////////////////////////////
   ////////////////////////////////////////////////////////////////////////////
   // Widths, from a variable of the beat type: $bits() of an interface signal
   // is a hierarchical reference, which Verilator does not take in a parameter
   axis_beat_t width_probe;

   localparam TUSER_WIDTH = $bits(width_probe.tuser) > 0 ? $bits(width_probe.tuser) : 1;
   localparam TDEST_WIDTH = $bits(width_probe.tdest) > 0 ? $bits(width_probe.tdest) : 1;
   localparam TID_WIDTH   = $bits(width_probe.tid)   > 0 ? $bits(width_probe.tid)   : 1;
   localparam TLAST_WIDTH = $bits(width_probe.tlast) > 0 ? $bits(width_probe.tlast) : 1;
   localparam TKEEP_WIDTH = $bits(width_probe.tkeep) > 0 ? $bits(width_probe.tkeep) : 1;
   localparam TSTRB_WIDTH = $bits(width_probe.tstrb) > 0 ? $bits(width_probe.tstrb) : 1;
   localparam TDATA_WIDTH = $bits(width_probe.tdata) > 0 ? $bits(width_probe.tdata) : 1;

   localparam TUSER_BASE = 0;
   localparam TDEST_BASE = TUSER_BASE + TUSER_WIDTH;
   localparam TID_BASE   = TDEST_BASE + TDEST_WIDTH;
   localparam TLAST_BASE = TID_BASE   + TID_WIDTH;
   localparam TKEEP_BASE = TLAST_BASE + TLAST_WIDTH;
   localparam TSTRB_BASE = TKEEP_BASE + TKEEP_WIDTH;
   localparam TDATA_BASE = TSTRB_BASE + TSTRB_WIDTH;

   localparam HS_BUS_WIDTH = TUSER_WIDTH + TDEST_WIDTH + TID_WIDTH + TLAST_WIDTH + TKEEP_WIDTH + TSTRB_WIDTH + TDATA_WIDTH;

   // Write address channel
   handshake_if     #(.DATA_BITS(HS_BUS_WIDTH)) axis_conn(.clk(conn.aclk), .arstn(conn.aresetn));
   handshake_master #(.IFACE_NAME(BFM_NAME), .VERBOSE("FALSE")) m_axis (axis_conn);

   // The handshake master changes its outputs at the active clock edge. Seen
   // from a clocked receiver that is a race, and under Verilator (which runs
   // the non-blocking assignments of the master as blocking ones) a lost
   // beat whenever the receiver is not ready at once. So the bus is driven
   // from the inactive edge: it holds what the master decided half a clock
   // earlier, and is stable around every active edge.
   logic		    out_valid = 1'b0;
   logic [HS_BUS_WIDTH-1:0] out_data  = '0;

   always @(negedge conn.aclk) begin
      if (offered) begin
	 gap = 1'b0;
      end else if (gap_cnt > 0) begin
	 gap     = 1'b1;
	 gap_cnt = gap_cnt - 1;
      end else begin
	 gap = ($urandom_range(99) < gap_pct);
      end

      out_valid = axis_conn.valid & ~gap;
      out_data  = axis_conn.data;
   end

   assign conn.tvalid     = out_valid;
   assign axis_conn.ready = conn.tready & ~gap;
   assign conn.tdata      = out_data[TDATA_WIDTH+TDATA_BASE-1:TDATA_BASE];
   assign conn.tstrb      = out_data[TSTRB_WIDTH+TSTRB_BASE-1:TSTRB_BASE];
   assign conn.tkeep      = out_data[TKEEP_WIDTH+TKEEP_BASE-1:TKEEP_BASE];
   assign conn.tlast      = out_data[TLAST_WIDTH+TLAST_BASE-1:TLAST_BASE];
   assign conn.tid        = out_data[TID_WIDTH  +TID_BASE  -1:TID_BASE  ];
   assign conn.tdest      = out_data[TDEST_WIDTH+TDEST_BASE-1:TDEST_BASE];
   assign conn.tuser      = out_data[TUSER_WIDTH+TUSER_BASE-1:TUSER_BASE];

endmodule // axis_master_bfm
