`timescale 1ns/1ps

// Self checking test of the gap and stall controls of the AXIS BFMs and of
// the passive monitor
//
//   1. Master BFM to slave BFM with every mix of gaps and stalls: every beat
//      arrives once, in order, and the monitor finds nothing wrong
//   2. stall_for() and stall_hold() keep tready low for as long as asked,
//      pause_for() keeps tvalid low, and no beat moves meanwhile
//   3. A reset with a beat on offer: tvalid falls at once, with or without a
//      clock, and stays low in reset. No beat is lost or comes twice
//   4. The widths of the smallest interface, where a tool that takes the
//      default parameters of axis_if goes wrong
//   5. A driver that breaks the rules on purpose: the monitor reports each
//      kind of violation
//
// Run with +seed=<n> for another random sequence.
module axis_stall_tb;
   logic clk  = 1'b0;
   logic rstn = 1'b0;

   always #5 clk = ~clk;

   int	 errors = 0;
   int unsigned seed;
   int unsigned seeded;

   task automatic check(input bit ok, input string msg);
      if (!ok) begin
	 errors++;
	 $display("%t: ERROR - %s", $time, msg);
      end
   endtask // check

   //////////////////////////////////////////////////////////////////////////
   // 1 and 2: the BFMs
   //////////////////////////////////////////////////////////////////////////
   axis_if #(.TDATA_BYTES(4), .TUSER_BITS(8)) link (.aclk(clk), .aresetn(rstn));

   axis_master_bfm #(.BFM_NAME("m")) m (link);
   axis_slave_bfm  #(.BFM_NAME("s")) s (link);
   axis_monitor    #(.BFM_NAME("mon"), .CHECK_KEEP(1), .CHECK_USER(1)) mon (link);

   int unsigned sent = 0;

   // Packets of 1 to 6 beats. The data counts up, tuser is the packet number
   task automatic send_packets(input int count);
      int len;
      for (int p = 0; p < count; p++) begin
	 len = $urandom_range(6, 1);
	 for (int i = 0; i < len; i++) begin
	    m.write(.tdata(sent), .tstrb('1), .tkeep((i == len - 1) ? 4'b0011 : 4'b1111),
		    .tlast(i == len - 1), .tuser(8'(p)));
	    sent++;
	 end
      end
   endtask // send_packets

   // What arrived, through the slave BFM and through the monitor
   int unsigned got = 0;

   task automatic drain(input string what);
      logic [31:0] d, md;
      logic [3:0]  strb, keep, mstrb, mkeep;
      logic	   last, mlast;
      logic [0:0]  id, dest, mid, mdest;
      logic [7:0]  user, muser;
      while (got < sent) begin
	 s.read(d, strb, keep, last, id, dest, user);
	 mon.get_beat(md, mstrb, mkeep, mlast, mid, mdest, muser);
	 check(d == got, $sformatf("%s: beat %0d arrived as %0d", what, got, d));
	 check(md == d && mkeep == keep && mlast == last && muser == user,
	       $sformatf("%s: the monitor saw beat %0d differently", what, got));
	 got++;
      end
      check(mon.num_beats() == 0, {what, ": the monitor saw more beats than arrived"});
      check(mon.errors == 0, {what, ": the monitor found protocol violations"});
   endtask // drain

   task automatic test_bfms();
      int unsigned stalls;
      int unsigned packets;

      for (int gap = 0; gap <= 80; gap += 40) begin
	 for (int stall = 0; stall <= 80; stall += 40) begin
	    m.set_gap(gap);
	    s.set_stall(stall);
	    stalls  = mon.stalls;
	    packets = mon.packets;
	    send_packets(40);
	    drain($sformatf("gap %0d %%, stall %0d %%", gap, stall));
	    check(mon.packets == packets + 40, "packet count of the monitor");
	    if (stall > 0) check(mon.stalls > stalls, "no beat ever waited although the slave stalls");
	    if (stall == 0 && gap == 0) check(mon.stalls == stalls, "a beat waited although nobody stalls");
	 end
      end
      m.set_gap(0);
      s.set_stall(0);

      // Stall for 50 cycles: the beat on offer waits that long
      repeat (4) @(negedge clk);
      s.stall_for(50);
      @(negedge clk);
      send_packets(1);
      repeat (40) @(negedge clk);
      check(link.tvalid === 1'b1 && link.tready === 1'b0 && mon.num_beats() == 0, "stall_for: a beat moved, or was not offered");
      drain("after stall_for");

      // Hold: nothing moves until released
      s.stall_hold(1'b1);
      send_packets(3);
      repeat (200) @(negedge clk);
      check(link.tready === 1'b0 && mon.num_beats() == 0, "stall_hold: a beat moved");
      s.stall_hold(1'b0);
      drain("after stall_hold");

      // Pause the master for 30 cycles: tvalid stays low
      repeat (4) @(negedge clk);
      m.pause_for(30);
      @(negedge clk);
      send_packets(1);
      repeat (25) @(negedge clk);
      check(link.tvalid === 1'b0 && mon.num_beats() == 0, "pause_for: the master offered a beat");
      drain("after pause_for");
   endtask // test_bfms

   //////////////////////////////////////////////////////////////////////////
   // 3: reset
   //////////////////////////////////////////////////////////////////////////
   task automatic test_reset();
      // offset: where in the clock cycle the reset starts and ends
      for (int offset = 1; offset < 10; offset += 2) begin
	 for (int gap = 0; gap <= 50; gap += 50) begin
	    m.set_gap(gap);
	    s.stall_hold(1'b1);
	    send_packets(3);
	    while (link.tvalid !== 1'b1) @(negedge clk);
	    @(posedge clk);
	    #(offset);
	    rstn = 1'b0;
	    // Even a ready slave gets nothing now
	    s.stall_hold(1'b0);
	    #0.1;
	    check(link.tvalid === 1'b0, "reset: tvalid does not fall with aresetn");
	    repeat (5) begin
	       @(negedge clk);
	       check(link.tvalid === 1'b0, "reset: tvalid high");
	    end
	    @(posedge clk);
	    #(offset);
	    rstn = 1'b1;
	    #0.1;
	    check(link.tvalid === 1'b0, "reset: tvalid rose without a clock edge");
	    drain($sformatf("after a reset, offset %0d, gap %0d %%", offset, gap));
	 end
      end
      m.set_gap(0);
   endtask // test_reset

   //////////////////////////////////////////////////////////////////////////
   // 4: one byte, one bit of everything else
   //////////////////////////////////////////////////////////////////////////
   axis_if #(.TDATA_BYTES(1)) tiny (.aclk(clk), .aresetn(rstn));

   axis_master_bfm #(.BFM_NAME("tiny_m")) tiny_m (tiny);
   axis_slave_bfm  #(.BFM_NAME("tiny_s")) tiny_s (tiny);
   axis_monitor    #(.BFM_NAME("tiny_mon"), .CHECK_KEEP(1)) tiny_mon (tiny);

   task automatic test_tiny();
      logic [7:0] d;
      logic	  strb, keep, last, id, dest, user;
      tiny_s.set_stall(30);
      // Every byte, with each of the other fields on its own
      for (int i = 0; i < 256; i++)
	tiny_m.write(.tdata(8'(i)), .tstrb(i[0]), .tkeep(1'b1), .tlast(i[1]), .tid(i[2]), .tdest(i[3]), .tuser(i[4]));
      for (int i = 0; i < 256; i++) begin
	 tiny_s.read(d, strb, keep, last, id, dest, user);
	 check(d == 8'(i) && {user, dest, id, last, strb} == 5'(i) && keep, $sformatf("tiny: beat %0d arrived as %0d", i, d));
	 tiny_mon.get_beat(d, strb, keep, last, id, dest, user);
	 check(d == 8'(i) && {user, dest, id, last, strb} == 5'(i) && keep, $sformatf("tiny: the monitor saw beat %0d as %0d", i, d));
      end
      check(tiny_mon.errors == 0, "tiny: protocol violations");
   endtask // test_tiny

   //////////////////////////////////////////////////////////////////////////
   // 5: a driver that breaks the rules
   //////////////////////////////////////////////////////////////////////////
   axis_if #(.TDATA_BYTES(2), .TUSER_BITS(4)) bad (.aclk(clk), .aresetn(rstn));

   axis_monitor #(.BFM_NAME("bad_mon"), .CHECK_KEEP(1), .CHECK_USER(1)) bad_mon (bad);

   logic	bad_tvalid = 1'b0;
   logic	bad_tready = 1'b0;
   logic [15:0]	bad_tdata  = '0;
   logic [1:0]	bad_tkeep  = '1;
   logic	bad_tlast  = 1'b0;
   logic [3:0]	bad_tuser  = '0;

   assign bad.tvalid = bad_tvalid;
   assign bad.tready = bad_tready;
   assign bad.tdata  = bad_tdata;
   assign bad.tkeep  = bad_tkeep;
   assign bad.tstrb  = '1;
   assign bad.tlast  = bad_tlast;
   assign bad.tuser  = bad_tuser;
   assign bad.tid    = '0;
   assign bad.tdest  = '0;

   // One clock cycle with the given signals
   task automatic cycle(input logic valid, input logic ready, input logic [15:0] data = '0,
			input logic [1:0] keep = '1, input logic last = 1'b0, input logic [3:0] user = '0);
      @(negedge clk);
      bad_tvalid = valid; bad_tready = ready; bad_tdata = data;
      bad_tkeep  = keep;  bad_tlast  = last;  bad_tuser = user;
   endtask // cycle

   task automatic expect_violation(input string what);
      static int unsigned seen = 0;
      @(negedge clk);
      check(bad_mon.errors == seen + 1, $sformatf("%s: %0d violations reported, expected 1", what, bad_mon.errors - seen));
      seen = bad_mon.errors;
   endtask // expect_violation

   task automatic test_monitor();
      $display("%t: the ERROR lines from 'bad_mon' that follow are meant to be there", $time);

      // A clean packet first: nothing to report
      cycle(1, 0, 16'h1111);
      cycle(1, 1, 16'h1111);
      cycle(1, 1, 16'h2222, 2'b01, 1);
      cycle(0, 0);
      @(negedge clk);
      check(bad_mon.errors == 0 && bad_mon.beats == 2 && bad_mon.packets == 1 && bad_mon.stalls == 1,
	    "the monitor miscounted a clean packet");

      // tvalid dropped before the beat was taken
      cycle(1, 0, 16'hAAAA, 2'b11, 1);
      cycle(0, 0, 16'hAAAA, 2'b11, 1);
      expect_violation("tvalid dropped");

      // Data changed while the beat waited
      cycle(1, 0, 16'hAAAA, 2'b11, 1);
      cycle(1, 0, 16'hAAAB, 2'b11, 1);
      cycle(1, 1, 16'hAAAB, 2'b11, 1);
      cycle(0, 0);
      expect_violation("data changed");

      // tlast changed while the beat waited
      cycle(1, 0, 16'hBBBB, 2'b11, 0);
      cycle(1, 0, 16'hBBBB, 2'b11, 1);
      cycle(1, 1, 16'hBBBB, 2'b11, 1);
      cycle(0, 0);
      expect_violation("tlast changed");

      // tkeep with a hole
      cycle(1, 1, 16'hCCCC, 2'b10, 1);
      cycle(0, 0);
      expect_violation("tkeep not contiguous");

      // A beat that is not the last with a lane missing
      cycle(1, 1, 16'hDDDD, 2'b01, 0);
      cycle(1, 1, 16'hDDDD, 2'b11, 1);
      cycle(0, 0);
      expect_violation("partial beat in the middle of a packet");

      // tuser changed within a packet
      cycle(1, 1, 16'hEEEE, 2'b11, 0, 4'h1);
      cycle(1, 1, 16'hEEEE, 2'b11, 1, 4'h2);
      cycle(0, 0);
      expect_violation("tuser changed");
   endtask // test_monitor

   //////////////////////////////////////////////////////////////////////////
   // Main
   //////////////////////////////////////////////////////////////////////////
   initial begin
      if ($test$plusargs("waves")) begin
	 $dumpfile("waves.fst");
	 $dumpvars(0, axis_stall_tb);
      end
   end

   initial begin
      if (!$value$plusargs("seed=%d", seed)) seed = 1;
      seeded = $urandom(seed);

      repeat (5) @(negedge clk);
      rstn = 1'b1;
      repeat (5) @(negedge clk);

      test_bfms();
      test_reset();
      test_tiny();
      test_monitor();

      $display("%0d beats in %0d packets, %0d clock cycles stalled", mon.beats, mon.packets, mon.stalls);
      if (errors == 0) begin
	 $display("TEST PASSED");
	 $finish;
      end else begin
	 $display("TEST FAILED: %0d errors", errors);
	 $fatal(1, "TEST FAILED");
      end
   end

   initial begin
      #20ms;
      $display("TEST FAILED: timeout");
      $fatal(1, "timeout");
   end

endmodule // axis_stall_tb
