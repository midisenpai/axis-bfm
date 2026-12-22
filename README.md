# AXIS Bus Functional Model (BFM)

A simple AXIS BFM.

## Usage

### FuseSoC Testbench

```
asdf install                      # Install all tool versions specified in .tool-versions
python -m venv .pyenv             # Create a python virtual environment
source ./.pyenv/bin/activate      # Activate the python virtual environment
pip install -r requirements.txt   # Install the python requirements for this module
fusesoc --cores-root . run --target=sim midisenpai:bfm:axis:0.2.0  # Run the simulation
```

### Simulation

See the simulation file in `./src/tb/axis_tb.sv` for an example usage of the BFMs.

For each interface you'll need

1. An interface connector `axis_if connector(.aclk(clk), .aresetn(rstn));`
1. Instantiate the BFMs:
   - ```axis_master_bfm dut_master(connector);
	axis_slave_bfm  dut_slave(connector);```
1. Write to the master BFM `dut_master.write(.tdata(32'h1234ABCD), .tstrb(8'hFF), .tkeep(8'hFF));`

## Gaps, backpressure and the passive monitor (0.3.0)

Both BFMs behave as before unless one of these is used. `verbose` (a
variable of each BFM, 1 by default) can be cleared to stop the log line per
beat.

Master (`axis_master_bfm`):

| Task | |
| --- | --- |
| `set_gap(pct)` | Keep `tvalid` low in `pct` percent of the clock cycles, at random |
| `pause_for(n)` | Keep `tvalid` low for the next `n` clock cycles |

A beat that has been offered stays offered until it is taken. Since 0.3.0 the
master drives the bus from the inactive clock edge, so a clocked receiver sees
stable signals around every active edge (under Verilator the handshake
master's non-blocking assignments run as blocking ones, which lost a beat
whenever the receiver was not ready at once).

Since 0.3.1 the master keeps `tvalid` low in reset: from the moment `aresetn`
falls until after the first clock edge that finds it high. Beats are not lost.
One that was on offer when the reset came is offered again afterwards, and the
rest of its packet follows.

Slave (`axis_slave_bfm`):

| Task | |
| --- | --- |
| `set_stall(pct)` | Keep `tready` low in `pct` percent of the clock cycles, at random |
| `stall_for(n)` | Keep `tready` low for the next `n` clock cycles |
| `stall_hold(1)` / `stall_hold(0)` | Keep `tready` low until released |

Monitor (`axis_monitor`), passive, on any `axis_if`:

```systemverilog
axis_monitor #(.BFM_NAME("rx_mon"), .CHECK_KEEP(1), .CHECK_USER(1)) rx_mon (rx_if);
...
if (rx_mon.errors != 0) $fatal(1, "protocol violation");
```

It checks on every clock edge that `tvalid` holds until `tready`, that the
beat does not change while it waits, and that `tvalid` is low in reset. With
`CHECK_KEEP` also that `tkeep` is contiguous from lane 0 and all ones on
every beat but the last of a packet, with `CHECK_USER` that `tuser`, `tid`
and `tdest` are the same on every beat of a packet. It counts `beats`,
`packets` and `stalls`, and hands out every beat taken with `get_beat()`.

Verilator and xsim both work since 0.3.1. Before, xsim moved the fields of a
beat for every `axis_if` that does not have the default widths.

Self checking test (Verilator through the automata flow, SystemVerilog only):

```sh
python3 ~/src/automata/flow/automata_flow.py midisenpai:bfm:axis --cores-root . \
    --library-root ~/src/rtl-core-library --synth-target none --sim-target sim_stall
```
