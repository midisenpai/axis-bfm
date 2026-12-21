// Passive AXI-Stream monitor and protocol checker
//
// Watches an axis_if without driving anything. It checks the handshake rules
// of the protocol on every clock edge and collects what goes by.
//
// Checks (each one counts in `errors` and is reported once per occurrence):
//
//   - tvalid, once high, stays high until tready takes the beat
//   - tdata, tstrb, tkeep, tlast, tid, tdest and tuser do not change while a
//     beat waits for tready
//   - tvalid is low while aresetn is low (from the second clock edge of the
//     reset on: a synchronous reset needs the first one)
//   - CHECK_KEEP=1: tkeep is contiguous from lane 0, and all ones on every
//     beat of a packet but the last
//   - CHECK_USER=1: tuser, tid and tdest are the same on every beat of a
//     packet
//
// What goes by:
//
//   beats, packets        counts since reset (of the simulation, not aresetn)
//   stalls                clock cycles a beat waited for tready
//   get_beat(...)         next beat taken, in order. Blocks
//   num_beats()           beats collected and not fetched yet
//   beat_ev, packet_ev    a beat was taken; it was the last of a packet
//
// The monitor keeps every beat until it is fetched: set `collect` to 0 if
// only the checks and the counts are wanted.
module axis_monitor #(parameter
		      BFM_NAME="axis_mon",
		      CHECK_KEEP=0,
		      CHECK_USER=0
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

   axis_beat_t	beat_q[$];

   logic	collect = 1'b1;
   int unsigned	errors  = 0;
   int unsigned	beats   = 0;
   int unsigned	packets = 0;
   int unsigned	stalls  = 0;

   event	beat_ev;
   event	packet_ev;

   // The beat that was on offer and not taken at the last clock edge
   logic	waiting  = 1'b0;
   axis_beat_t	held;

   // ($bits() of the interface signal itself would be a hierarchical
   // reference, which Verilator does not take in a parameter)
   localparam	KEEP_BITS = $bits(held.tkeep);

   // aresetn was low at the last clock edge
   logic	in_reset  = 1'b0;

   // The first beat of the packet in progress
   logic	in_packet = 1'b0;
   axis_beat_t	first;

   function automatic axis_beat_t now();
      axis_beat_t b;
      b.tdata = conn.tdata;
      b.tstrb = conn.tstrb;
      b.tkeep = conn.tkeep;
      b.tlast = conn.tlast;
      b.tid   = conn.tid;
      b.tdest = conn.tdest;
      b.tuser = conn.tuser;
      return b;
   endfunction // now

   function automatic void fail(input string msg);
      errors++;
      $timeformat(-9, 2, " ns", 20);
      $display("%t: %s - ERROR %s", $time, BFM_NAME, msg);
   endfunction // fail

   // tkeep is a run of ones from lane 0
   function automatic logic contiguous(input logic [KEEP_BITS-1:0] keep);
      logic seen_zero;
      seen_zero = 1'b0;
      for (int i = 0; i < KEEP_BITS; i++) begin
	 if (!keep[i]) seen_zero = 1'b1;
	 else if (seen_zero) return 1'b0;
      end
      return 1'b1;
   endfunction // contiguous

   /**************************************************************************
    * Next beat taken [BLOCKING]
    **************************************************************************/
   task get_beat (
		  output logic [$bits(conn.tdata)-1:0] tdata,
		  output logic [$bits(conn.tstrb)-1:0] tstrb,
		  output logic [$bits(conn.tkeep)-1:0] tkeep,
		  output logic			       tlast,
		  output logic [$bits(conn.tid)-1:0  ] tid,
		  output logic [$bits(conn.tdest)-1:0] tdest,
		  output logic [$bits(conn.tuser)-1:0] tuser
		  );
      axis_beat_t b;
      begin
	 while (beat_q.size() == 0) @(beat_ev);
	 b     = beat_q.pop_front();
	 tdata = b.tdata;
	 tstrb = b.tstrb;
	 tkeep = b.tkeep;
	 tlast = b.tlast;
	 tid   = b.tid;
	 tdest = b.tdest;
	 tuser = b.tuser;
      end
   endtask // get_beat

   function automatic int num_beats();
      return beat_q.size();
   endfunction // num_beats

   always @(posedge conn.aclk) begin
      axis_beat_t b;
      b = now();

      if (conn.aresetn !== 1'b1) begin
	 // A design with a synchronous reset drops tvalid with the first clock
	 // edge of the reset: it is checked from the second one on
	 if (in_reset && conn.tvalid === 1'b1) fail("tvalid high in reset");
	 in_reset  = 1'b1;
	 waiting   = 1'b0;
	 in_packet = 1'b0;

      end else begin
	 in_reset = 1'b0;

	 // A beat that was waiting is still there, unchanged
	 if (waiting) begin
	    if (conn.tvalid !== 1'b1) fail("tvalid dropped before tready took the beat");
	    else if (b !== held)      fail("beat changed while it waited for tready");
	 end

	 if (conn.tvalid === 1'b1) begin
	    if (CHECK_KEEP != 0) begin
	       if (!contiguous(b.tkeep))       fail("tkeep is not contiguous from lane 0");
	       else if (!b.tlast && !(&b.tkeep)) fail("tkeep not all ones on a beat that is not the last");
	    end

	    if (CHECK_USER != 0 && in_packet && !waiting &&
		(b.tuser !== first.tuser || b.tid !== first.tid || b.tdest !== first.tdest))
	      fail("tuser, tid or tdest changed within a packet");

	    if (conn.tready === 1'b1) begin
	       // Taken
	       beats++;
	       if (collect) beat_q.push_back(b);
	       if (!in_packet) first = b;
	       in_packet = !b.tlast;
	       -> beat_ev;
	       if (b.tlast) begin
		  packets++;
		  -> packet_ev;
	       end
	       waiting = 1'b0;

	    end else begin
	       stalls++;
	       if (!in_packet && !waiting) first = b;
	       waiting = 1'b1;
	       held    = b;
	    end
	 end else begin
	    waiting = 1'b0;
	 end
      end
   end

endmodule // axis_monitor
