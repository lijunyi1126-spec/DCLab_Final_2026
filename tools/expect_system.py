"""Final cue ball positions of the two shots in sim/tb_system.sv, from the reference model.

The testbench checks the RTL against these numbers exactly. Run again whenever the physics changes.
"""
from constants import *
from snooker_ref import *

V_SCALE = 2185


def settle(ph):
    while ph.moving():
        ph.frame()


params = dict(PARAMS)
params[PARAM_NAMES[1]] = 8920      # the testbench raises this parameter over the UART
ph = Physics(params)
ph.b[0].x, ph.b[0].y = 3100 << 16, 1309 << 16
ph.b[1].x, ph.b[1].y = 3300 << 16, 1509 << 16
PSI = 0x20000000
ph.shot(PSI, 0, 0, 2500 * V_SCALE)
settle(ph)
pots = [e[1] for e in ph.events if e[0] == "pocket"]
print(f"pot shot: potted {pots}, cue x={ph.b[0].x} y={ph.b[0].y}")
ph.events.clear()
ph.shot(PSI, 6560, 0, 21850)
settle(ph)
print(f"light shot: cue x={ph.b[0].x} y={ph.b[0].y}")
