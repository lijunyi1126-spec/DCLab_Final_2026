# FPGA Snooker (Nexys A7-100T)

NTUEE DCLab final project: a two-player snooker machine in SystemVerilog on a Nexys A7-100T (xc7a100tcsg324-1). The player pushes a real ball through two light gates to shoot and turns a turntable to aim. The FPGA computes the physics of 22 balls, the rules, the 3D picture and the sound in real time, and outputs 1920×1080 at 60 Hz over VGA. There is no soft processor, external memory or frame buffer.

| Player view | Top view |
|---|---|
| ![Player view](report/img/view_aim.png) | ![Top view](report/img/view_top.png) |

(Simulated VGA output of the RTL.)

## Features

- 15 reds, 6 colours and the cue ball, with sliding and rolling friction, follow, draw and side spin
- Practice mode, and match mode for two players with snooker rules: fouls, free ball, ball in hand, end of the frame, re-spotted black
- Shot speed from two light gates; aim from a turntable mouse; tip position from a five-way key
- First-person and top views, aim lines, minimap and score overlay
- Every shot is replayed once by computing it again, so no video is stored
- Ball-ball and pocket sounds on the audio jack
- The whole game can also be controlled from a PC over USB-UART

## How it works

| Stage | Modules (`rtl/`) | Job |
|---|---|---|
| Input | `shot_gate`, `ps2_mouse`, `aim_accum`, `btn_debounce`, `spin_select`, `uart_rx`, `uart_packet` | gate speed, turntable angle, keys, tip position, PC packets |
| Game | `cue_controller`, `game_ctrl`, `referee` | shot flow, per-frame schedule and replay, rules |
| Physics | `physics_core`, `physics_state_ram`, `cordic_core`, `cordic_arb`, `mul_pipe` | motion and collisions, 8 substeps per frame (1/480 s each) |
| Rendering | `camera_proj`, `line_setup`, `ball_slots`, `bg_sample`, `renderer`, `hud` | projection per frame, set-up per line, two pixels per clock |
| Output | `vga_timing`, `video_720p_out`, `snooker_sfx`, `board_status`, `shot_report`, `aim_report`, `uart_tx` | video, sound, LEDs / 7-segment, UART text |

- The game, physics and renderer run at 74.25 MHz. Two line buffers carry the picture to the 148.5 MHz VGA clock. (`video_720p_out` kept its old name; its output is 1080p.)
- Physics, rules and projection run in the vertical blank; the aim lines are computed in the time left over.
- Balls are drawn into a line buffer from far to near while the previous line is on the screen, so the pixel pipeline does not grow with the number of balls.

### Results (routed, build of 2026-12-29, `scripts/build_lines.tcl`)

| Resource | Used | Available | |
|---|---|---|---|
| Slice LUTs | 26,488 | 63,400 | 41.8% |
| Slice registers | 13,524 | 126,800 | 10.7% |
| Block RAM tiles | 68 | 135 | 50.4% |
| DSP48E1 | 69 | 240 | 28.8% |

Timing is met: WNS 0.027 ns, WHS 0.018 ns. The setup margin is small, so check the timing report after every change.

## Directory layout

| Path | Contents |
|---|---|
| `rtl/` | RTL source (top module is `top_nexys`) |
| `rtl/gen/` | generated ROM `.mem` files, constants package and sound constants; do not edit by hand |
| `constraints/` | XDC pin and timing constraints |
| `scripts/` | Vivado build / programming scripts and simulation scripts |
| `sim/` | testbenches (`tb_*`) and test vectors (`sim/vec/`) |
| `tools/` | Python reference models, ROM generators, PC control programs |
| `report/` | figures and text of the final report |

## Requirements

- Vivado 2026.1. `scripts/sim.sh` and `scripts/sim_sfx.sh` expect it in `C:/AMDDesignTools/2026.1`; edit the `V=` line if yours is elsewhere.
- Git Bash for the `.sh` scripts
- Python 3 with `numpy`, `pillow` and `pyserial`. `pc_mouse.py` also uses tkinter and runs on Windows only.

## Build and program

Run everything from the project root. Bitstreams are not in the repo.

```sh
# Synthesis, implementation, reports and bitstream -> build_lines/snooker_lines.bit
# (no bitstream is written if timing fails)
vivado -mode batch -source scripts/build_lines.tcl

# Program the board over USB
vivado -mode batch -source scripts/program_lines.tcl
```

The other `build_*.tcl` / `program_*.tcl` files belong to earlier versions and experiments.

`rtl/gen/` is already in the repo. Regenerate it only after changing the constants or a model:

```sh
python tools/gen_roms.py          # constants package and most ROMs
python tools/gen_pocket_rom.py    # pocket ROMs; reads the package, so run it second
(cd rtl/gen && python ../../tools/sfx_model.py consts)   # sound constants
```

## Simulation

```sh
# General form; XSIM_ARGS picks a part of a testbench
scripts/sim.sh <tb_top> "<rtl and tb files>"

# Example: match rules, part 1 (about 2 minutes)
XSIM_ARGS="-testplusarg p1" scripts/sim.sh tb_match_rules "$(cat scripts/rtl_files.txt) sim/tb_match_rules.sv"

# Physics against the Python model, bit for bit (about 1.5 minutes); must end with TRACE MATCH
scripts/sim.sh tb_physics "$(cat scripts/rtl_files.txt) sim/tb_physics.sv"
python tools/compare_trace.py

# Sound against the Python model, bit for bit
scripts/sim_sfx.sh

# Cue box and turntable testbenches
scripts/sim_cue_box.sh
```

| Testbench | Checks | Parts |
|---|---|---|
| `tb_physics` | 13 scenes with all 22 balls, compared with `sim/vec/expected_trace.txt` | – |
| `tb_cam_track` | camera while a shot runs and when aiming starts again (in `sim_cue_box.sh`) | – |
| `tb_match_rules` | end of the frame, fouls, balls back, free ball, aim line modes | `p1` … `p5` (one is required) |
| `tb_match_keys` | match flow from the board keys | `part1` … `part3` (none = all) |
| `tb_replay` | the replay repeats the shot exactly; view keys and skip | `part1`, `part2` |
| `tb_pocket_sound` | speed sent to the sound engine | `g20000`, `g8000`, `g2286` |
| `tb_far_balls`, `tb_shadow`, `tb_hud_text` | pictures written to `sim/out/` | – |

- Run one `sim.sh` at a time per checkout: it uses temporary files in the project root.
- After changing the physics or its constants, regenerate the vectors with `python tools/gen_physics_vectors.py`.

## Playing

1. Set `SW6`: off = practice, on = match. Changing it restarts the game.
2. Hold the clutch and turn the turntable to aim. The second five-way key turns the aim in 30° steps.
3. Release the clutch and set the tip position with the direction keys.
4. Push the ball through the light gates. The shot starts at once; there is no confirm key.
5. Watch the replay or skip it, then play the next shot.

### Switches and board buttons

| Control | Function |
|---|---|
| `SW0` | cue-box page on the LEDs / 7-segment |
| `SW1` | the PC mouse acts as the turntable mouse |
| `SW2`, `SW3` | turntable mouse axis, invert direction |
| `SW4` | aim calibration page |
| `SW5` | with `SW0`: LEDs show the second five-way key |
| `SW6` | match mode |
| `BTNC`, `BTNU` | change the view, restart the game (other functions while `SW4` is on) |
| `CPU_RESETN` | reset the design |

The LED and 7-segment legend is at the top of `rtl/board_status.sv`.

### PC control

`python tools/pc_mouse.py [COM5]` opens a control window; without a port it looks for the board. Wheel = shot speed, Space = shoot, `V` = view, `R` = restart, `P` = practice / match. The full key list is at the top of the file. `python tools/pc_cue.py COM5` does the same from typed commands.

## Light gates (Pmod JA)

`JA[0]` (JA1, C17) is gate A, passed first; `JA[1]` (JA2, D18) is gate B, 40 mm behind it. 1 = beam received, 0 = blocked.

- Speed = 40 mm ÷ the time between the two beams being blocked. The cue ball in the game starts at 1.5 times this speed.
- Both beams must be clear for 0.5 s before a shot. A shot that does not reach gate B within 2 s is ignored.
- First LED page (`SW0` off): LED0 / LED1 beams received, LED2 gates armed, LED3 ready to shoot. The right four digits show the last speed in mm/s.

## Cue box (Pmod JB)

Eight active-low buttons (external pull-ups) on JB1–4 / JB7–10, checked against Digilent's `Nexys-A7-100T-Master.xdc`:

| Port | Pmod | Pin | Button | Function |
|---|---|---|---|---|
| `JB[0]` | JB1 | D14 | UP | tip up (follow) |
| `JB[1]` | JB2 | F16 | DWN | tip down (draw) |
| `JB[2]` | JB3 | G16 | LET | tip left (left side) |
| `JB[3]` | JB4 | H14 | RHT | tip right (right side) |
| `JB[4]` | JB7 | E16 | MID | match mode only: place the ball in hand, play on after a foul (no confirm key before a shot) |
| `JB[5]` | JB8 | F13 | clutch | held: turning the box turns the aim; released: aim frozen, tip keys active |
| `JB[6]` | JB10 | H16 | SET | player view / top view |
| `JB[7]` | JB9 | G13 | RST | restart the game |

SET and RST are on JB10 / JB9 (swapped from the original plan) to match how the box is wired.

- Buttons are debounced for 20 ms.
- Holding a direction key moves the tip continuously (every 10 ms): 0.1 ball radius/s for the first 0.4 s (a tap nudges 0.001 radius), then 0.6 radius/s. Two keys move diagonally. The tip stays inside 0.8 ball radius (the existing tip limit) and slides along that edge. The position goes straight into `shot.a` / `shot.b` (Q16 ball radii; positive a = left of the ball).
- Flow: AIM → ball through the gates → shot with the current aim and tip → back to AIM when the balls stop. There is no confirm key. Gates are ignored while the clutch is held, so hold it when handling the ball near the gates.
- Clutch held: the turntable turns the aim (first-person view follows) and the tip keys are ignored. Released: the aim is frozen and the tip is set with the direction keys.
- `SW1` on: the PC UART mouse acts as the turntable mouse (aims while the clutch is held; press `B` in `pc_mouse.py` so it forwards motion continuously). `SW1` off: the original PC mouse controls.
- `SW0` on: LEDs / 7-segment show the cue-box page (see `rtl/board_status.sv`): LED5 ready to shoot, LED6 clutch, LED7 view, LED8–15 buttons; display `state  spin_x  spin_y`, the tip in percent of the ball radius (−80..80, right / up positive).
- Every shot sends `SHOT v=<mm/s> ang=<0..65535> sx=<±percent> sy=<±percent> view=<0|1>` on the board UART at 115200. `pc_mouse.py` shows and logs it (the COM port can only be opened by one program).
- Match mode (two players, snooker rules in `rtl/referee.sv`): `SW6` on. Flipping `SW6` restarts the game in the selected mode; RST / `BTNU` restart in the mode `SW6` selects. In match mode the cue box also does:
  - ball in hand (top view): direction keys move the cue ball (200 mm/s), MID places it;
  - after a foul (the other player decides): MID = play on from here, UP = the player who fouled plays again from here, DOWN = the balls go back to where they were before the shot (with the ball on) and the player who fouled plays again; the penalty stays (`OK PLAY  UP AGAIN  DOWN RESET`). UP and DOWN are not offered once the other player leads by more than the points left;
  - the frame ends when the lead is at least 10 more than the points left, or, from the pink on, more than the points left. Level after the black: the black is spotted again and decides;
  - free ball (`FREE BALL`, house rule): after choosing to play, the direction keys may also move the cue ball into the D; MID without moving plays it from where it lies;
  - free ball: MID of the second five-way key (Pmod JC) nominates the next colour.
- `rtl/btn_repeat.sv` (auto-repeat) is no longer used by the design since the tip became continuous; it is kept with its testbench.

## Turntable aim (mouse on the USB HOST port)

An upside-down wired USB mouse under the turntable, plugged into the board's USB HOST port; the PIC24 turns it into PS/2 (`PS2_CLK` F4, `PS2_DATA` B2). `rtl/ps2_mouse.sv` sends `0xF4` after power-up, retries on `FE` / no answer, and again after a re-plug (`AA 00`). `rtl/aim_accum.sv` turns the selected axis into aim steps `d × AIM_GAIN` (2^32 = one turn) for `cue_controller`'s aim.

| Switch / button | Function |
|---|---|
| `SW2` | mouse axis: off Y (default, matches the mounted turntable mouse), on X |
| `SW3` | invert the direction |
| `SW4` | aim calibration page: the turntable aims without the clutch; 7-segment shows the angle `0.00..359.99` (SW0 off) or `raw_count` (SW0 on) |
| `BTNC` (SW4 on) | zero `raw_count`, the aim angle and `aim_ovf` (otherwise: view toggle) |
| `BTNU` (SW4 on) | send `AIM raw=<n> ang16=<0..65535> deg=<0.00..359.99> gain=<AIM_GAIN> ovf=<0|1>` (otherwise: restart) |
| `LED10` (first page) | `aim_ovf`: a packet overflowed on the selected axis (sticky until BTNC) |
| `LED11` (first page) | the PS/2 mouse answered `0xF4` (enabled) |

- `raw_count`: selected axis after invert, overflow saturated to +255 / −256, no gain, never held.
- `AIM_GAIN`: reset value `AIM_GAIN_INIT` (`snooker_core` parameter, 97818 = 0.8 × the 1000 DPI estimate of 122272). Set it at run time with `python tools/pc_cue.py COM5` → `gain 122273` (UART parameter 12); this is lost at power-off, so write the measured value back into `AIM_GAIN_INIT`.
- Calibrate: SW4 on, SW0 on, align the marks, BTNC, turn exactly 5 turns clockwise (seen from above), CPR = raw_count / 5 (the number must grow when turning clockwise; otherwise SW2 / SW3). `AIM_GAIN = round(2^32 / CPR)`.
- Testbenches: `tb_ps2_mouse` (device model), `tb_aim` (one turn for CPR 3569 / 35126 / 56202, reverse, clutch hold, overflow, gain change, axis / invert, 30° steps, AIM line); both in `scripts/sim_cue_box.sh`.

## Second five-way key (Pmod JC)

Same wiring as the cue box (active low, external pull-ups, COM to GND), checked against the Master XDC.

| Port | Pmod | Pin | Button | Function |
|---|---|---|---|---|
| `JC[0]` | JC1 | K1 | UP | replay: view from above (the default); otherwise: aim lines at most half the table width (889 mm) each (the default) → off → full |
| `JC[1]` | JC2 | F6 | DWN | replay: cue-ball view (the camera follows the cue ball) |
| `JC[2]` | JC3 | J2 | LET | aim +30° (counter-clockwise) |
| `JC[3]` | JC4 | G6 | RHT | aim −30° (clockwise) |
| `JC[4]` | JC7 | E7 | MID | replay: skip; free ball: nominate the next colour |

The second key's SET / RST are not wired and not used (JC8–JC10 free).

- Every shot is replayed once when the balls stop (`REPLAY` on the screen, with sound). The next shot is possible after the replay or after skipping it. The replay runs the same shot again on physics bank 1 (`rtl/game_ctrl.sv`). Testbench `tb_replay`.
- The 30° steps work in AIM only (not while the balls move); the fine aim from the mouse is kept.
- `SW0` + `SW5` on: LED8–12 show the JC buttons UP, DWN, LET, RHT, MID (LED13–15 off) to check the wiring.
- First-person view while the shot runs: the camera stays where it was and turns toward the cue ball every frame; it keeps the last direction when the cue ball is within 50 mm of the camera or off the table.
