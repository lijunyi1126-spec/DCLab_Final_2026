"""Control the board with the PC mouse: a small window turns mouse input into the doc's UART packets.

Usage: python pc_mouse.py COM5

  Hold right button + move   move the tip; pushing past the tip limit turns the aim (doc 4.2)
  Left click                 lock the aim and start measuring power (about 250 ms later)
  Left double click          replay request (the replay itself is not in the test version)
  Wheel                      choose the shot speed (finer steps below 0.5 m/s)
  M                          cycle the base mode: tip and aim, aim only, tip only
  Space                      fire at the chosen speed (only acts after the lock)
  V / R                      toggle the camera / restart the game in the current mode
  P                          switch between practice and match mode (restarts the game)
  Y / N                      match, after a foul: play it yourself / make the opponent play again
  F                          match, with a free ball: nominate the next ball
  T                          practice mode: reset and play the reference test shot (expected score 4)
  + / -                      mouse sensitivity
  Esc                        quit

Windows only: the pointer is held at the window centre with SetCursorPos so the movement never runs out.
"""
import ctypes
import logging
import os
import sys
import tkinter as tk
import tkinter.messagebox as messagebox
from pathlib import Path

import serial
from serial.tools import list_ports

from pc_cue import Link

POLL_MS = 10
CLUTCH_HOLD_MS = 300
DRAG_START_PX = 12
VK_RBUTTON = 0x02
V_MIN, V_MAX = 10, 7000
logging.basicConfig(
    filename=Path(__file__).resolve().parents[1] / "control_720p_events.log",
    level=logging.INFO,
    format="%(asctime)s %(message)s",
)
MODES = ["擊點＋瞄準", "只調瞄準", "只調擊點（加塞）"]
MODE_NOTES = ["移動滑鼠：改擊點；左右推到底後改瞄準角", "移動滑鼠左右：只改瞄準角，擊點不動",
              "移動滑鼠：只改擊點，推到底也不會轉瞄準角"]
TEST_TURN, TEST_SPEED = -333, 2500


class _Point(ctypes.Structure):
    _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]


def take_counts(acc):
    """Split an accumulated movement into a whole packet value in -127..127 and the remainder."""
    whole = int(acc)
    whole = max(-127, min(127, whole))
    return whole, acc - whole


def next_speed(speed, up):
    """One wheel step: 0.01 m/s below 0.5 m/s, 0.1 m/s above."""
    step = 10 if speed < 500 or (speed == 500 and not up) else 100
    return max(V_MIN, min(V_MAX, speed + (step if up else -step)))


def turn_packets(n):
    """Same motion as the pc_cue turn command: tip to its limit, turn, tip back to centre."""
    sign = -1 if n > 0 else 1
    left = abs(n)
    packets = [sign * 20] * 7
    while left > 0:
        step = min(20 if len(packets) == 7 else 100, left)
        packets.append(sign * step)
        left -= step
    return packets + [-sign * 20] * 7


class Pad:
    def __init__(self, root, link):
        self.root = root
        self.link = link
        self.left = self.right = self.view = False
        self.primary_down = self.primary_clutch = False
        self.acc_x = self.acc_y = 0.0
        self.sens = 1.0
        self.speed = 2500
        # Aim responds immediately to horizontal mouse movement. The combined
        # tip/aim mode remains available by cycling M twice.
        self.mode = 1
        self.match = False
        self.sent = 0
        self.last_raw_right = False
        self.note = "按住右鍵移動滑鼠開始瞄準"
        self.queue = []
        # Cue box (board SW1 on): the turntable mouse aims without holding a button.
        self.box = False
        self.rx_buf = b""
        self.last_shot = "（尚未收到）"

        root.title("FPGA 斯諾克球桿")
        self.label = tk.Label(root, width=60, height=18, bg="#143c28", fg="#f0f0f0",
                              font=("Microsoft JhengHei", 12), justify="left", anchor="nw", padx=14, pady=12)
        self.label.pack(fill="both", expand=True)
        # Bind at the application level and also poll the physical button below.
        # Tk labels may receive the mouse event before the root widget does.
        root.bind_all("<ButtonPress-3>", lambda e: self.set_right(True))
        root.bind_all("<ButtonRelease-3>", lambda e: self.set_right(False))
        root.bind_all("<ButtonPress-1>", self.primary_press)
        root.bind_all("<ButtonRelease-1>", lambda e: self.primary_release())
        root.bind_all("<B1-Motion>", self.primary_motion)
        root.bind_all("<Return>", lambda e: self.lock_click())
        root.bind("<MouseWheel>", self.on_wheel)
        root.bind("<space>", lambda e: self.fire())
        root.bind("<Key-v>", lambda e: self.toggle_view())
        root.bind("<Key-r>", lambda e: self.reset())
        root.bind("<Key-m>", lambda e: self.next_mode())
        root.bind("<Key-b>", lambda e: self.toggle_box())
        root.bind("<Key-p>", lambda e: self.toggle_game())
        root.bind("<Key-y>", lambda e: self.decide(1, "選擇自己打"))
        root.bind("<Key-n>", lambda e: self.decide(2, "要求對手重打"))
        root.bind("<Key-f>", lambda e: self.decide(3, "指定下一顆自由球（看螢幕的色塊）"))
        root.bind("<Key-t>", lambda e: self.test_shot())
        root.bind("<Key-plus>", lambda e: self.set_sens(self.sens * 1.25))
        root.bind("<Key-equal>", lambda e: self.set_sens(self.sens * 1.25))
        root.bind("<Key-minus>", lambda e: self.set_sens(self.sens / 1.25))
        root.bind("<Escape>", lambda e: root.destroy())
        root.bind("<FocusOut>", lambda e: self.lose_focus())
        self.refresh()
        root.after(POLL_MS, self.poll)

    # ---------------- packets ----------------
    def buttons(self):
        return (self.left * 0b001) | (self.right * 0b010) | (self.view * 0b100) | (self.mode << 3)

    def send_mouse(self, dx=0, dy=0):
        self.link.mouse(dx, dy, self.buttons())
        self.sent += 1
        logging.info("UART mouse dx=%d dy=%d buttons=%d sent=%d", dx, dy, self.buttons(), self.sent)

    # ---------------- actions ----------------
    def centre(self):
        return (self.root.winfo_rootx() + self.root.winfo_width() // 2,
                self.root.winfo_rooty() + self.root.winfo_height() // 2)

    def set_right(self, on):
        if on == self.right:
            return
        logging.info("right transition %s -> %s", self.right, on)
        self.right = on
        self.acc_x = self.acc_y = 0.0
        if on:
            self.root.configure(cursor="none")
            self.label.configure(cursor="none")
            ctypes.windll.user32.SetCursorPos(*self.centre())
            self.note = MODE_NOTES[self.mode]
        else:
            self.root.configure(cursor="")
            self.label.configure(cursor="")
            self.note = "擊點已保持；左鍵單擊鎖定"
        self.send_mouse()
        self.refresh()

    def set_left(self, on):
        self.left = on
        self.send_mouse()
        if not on:
            self.note = "已送出點擊；單擊約 250 ms 後鎖定，再按空白鍵出桿"
        self.refresh()

    def lose_focus(self):
        self.primary_down = False
        self.primary_clutch = False
        self.set_right(False)

    def lock_click(self):
        logging.info("lock click requested")
        self.set_left(True)
        self.root.after(30, lambda: self.set_left(False))

    def primary_press(self, event):
        if self.primary_down:
            return
        self.primary_down = True
        self.primary_clutch = False
        self.primary_origin = (event.x_root, event.y_root)
        logging.info("Tk Button 1 pressed")
        self.root.after(CLUTCH_HOLD_MS, self.promote_primary_clutch)

    def primary_motion(self, event):
        if not self.primary_down or self.primary_clutch:
            return
        dx = event.x_root - self.primary_origin[0]
        dy = event.y_root - self.primary_origin[1]
        if dx * dx + dy * dy >= DRAG_START_PX * DRAG_START_PX:
            self.promote_primary_clutch()

    def promote_primary_clutch(self):
        if self.primary_down and not self.primary_clutch:
            self.primary_clutch = True
            logging.info("Tk Button 1 held; aiming")
            self.set_right(True)

    def primary_release(self):
        if not self.primary_down:
            return
        self.primary_down = False
        logging.info("Tk Button 1 released; aiming=%s", self.primary_clutch)
        if self.primary_clutch:
            self.primary_clutch = False
            self.set_right(False)
        else:
            self.lock_click()

    def on_wheel(self, event):
        self.speed = next_speed(self.speed, event.delta > 0)
        self.refresh()

    def fire(self):
        self.link.send(1, [self.speed & 0xFF, self.speed >> 8])
        self.sent += 1
        self.note = f"已送出 {self.speed} mm/s（要先鎖定才會出桿，看 LED 2）"
        self.refresh()

    def next_mode(self):
        self.mode = (self.mode + 1) % len(MODES)
        self.acc_x = self.acc_y = 0.0
        self.send_mouse()
        self.note = MODE_NOTES[self.mode]
        self.refresh()

    def toggle_view(self):
        self.view = True
        self.send_mouse()
        self.view = False
        self.root.after(30, self.send_mouse)
        self.note = "已切換視角"
        self.refresh()

    def reset(self):
        self.link.send(3, [2 if self.match else 1])
        self.sent += 1
        self.note = "比賽開局：按住右鍵把母球放進 D 區，左鍵確認" if self.match else "已重新開局（分數歸零）"
        self.refresh()

    def toggle_game(self):
        self.match = not self.match
        self.reset()

    def decide(self, code, note):
        self.link.send(4, [code])
        self.sent += 1
        self.note = note
        self.refresh()

    def set_sens(self, value):
        self.sens = max(0.1, min(5.0, value))
        self.refresh()

    def test_shot(self):
        """Queue the reference shot; each entry is (delay in ms, action)."""
        self.match = False
        self.note = "測試桿進行中（練習模式），預期分數 004、棕球進袋、紅球堆不動"
        self.refresh()
        steps = [(0, lambda: self.link.send(3, [1])), (500, None)]
        for dx in turn_packets(TEST_TURN):
            steps.append((10, lambda d=dx: self.link.mouse(d, 0, 0b010)))
        steps.append((10, lambda: self.link.mouse(0, 0, 0)))
        steps.append((500, lambda: self.link.mouse(0, 0, 0b001)))
        steps.append((20, lambda: self.link.mouse(0, 0, 0)))
        steps.append((500, lambda: self.link.send(1, [TEST_SPEED & 0xFF, TEST_SPEED >> 8])))
        self.queue = steps
        self.run_queue()

    def run_queue(self):
        if not self.queue:
            return
        delay, action = self.queue.pop(0)

        def go():
            if action:
                action()
            self.run_queue()

        self.root.after(delay, go)

    def toggle_box(self):
        self.box = not self.box
        logging.info("box mode %s", self.box)
        self.note = ("運桿盒模式：滑鼠直接轉瞄準（板子 SW1 要撥上）；Esc 或切換視窗可放開游標"
                     if self.box else "按住右鍵移動滑鼠開始瞄準")
        self.refresh()

    def read_fpga(self):
        """FPGA TX: one 'SHOT v=... ang=... sx=... sy=... view=...' line per shot."""
        try:
            data = self.link.ser.read(256)
        except serial.SerialException:
            return
        if not data:
            return
        self.rx_buf += data
        while b"\n" in self.rx_buf:
            raw, self.rx_buf = self.rx_buf.split(b"\n", 1)
            line = raw.decode("ascii", "replace").strip()
            if line:
                logging.info("FPGA %s", line)
                print(line, flush=True)
                if line.startswith("SHOT"):
                    self.last_shot = line
                    self.refresh()
        self.rx_buf = self.rx_buf[-512:]

    # ---------------- mouse polling ----------------
    def foreground(self):
        user32 = ctypes.windll.user32
        user32.GetForegroundWindow.restype = ctypes.c_void_p
        user32.GetWindowThreadProcessId.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_ulong)]
        pid = ctypes.c_ulong()
        user32.GetWindowThreadProcessId(user32.GetForegroundWindow(), ctypes.byref(pid))
        return pid.value == os.getpid()

    def poll(self):
        # Recover right-button transitions even if a widget swallowed Tk's event.
        active = self.foreground()
        raw_pressed = bool(ctypes.windll.user32.GetAsyncKeyState(VK_RBUTTON) & 0x8000)
        pressed = active and (raw_pressed or self.primary_clutch)
        if raw_pressed != self.last_raw_right:
            logging.info("physical right=%s foreground_control=%s", raw_pressed, active)
            self.last_raw_right = raw_pressed
        if pressed != self.right:
            self.set_right(pressed)
        self.read_fpga()
        if self.right or (self.box and active):
            pt = _Point()
            ctypes.windll.user32.GetCursorPos(ctypes.byref(pt))
            cx, cy = self.centre()
            self.acc_x += (pt.x - cx) * self.sens
            self.acc_y += (pt.y - cy) * self.sens
            if pt.x != cx or pt.y != cy:
                ctypes.windll.user32.SetCursorPos(cx, cy)
            dx, self.acc_x = take_counts(self.acc_x)
            dy, self.acc_y = take_counts(self.acc_y)
            if dx or dy:
                self.send_mouse(dx, dy)
        self.root.after(POLL_MS, self.poll)

    def refresh(self):
        self.label.configure(text=(
            f"{self.note}\n\n"
            f"遊戲模式：{'比賽' if self.match else '練習'}（P 切換，會重新開局）\n"
            f"調整模式：{MODES[self.mode]}（M 切換）\n"
            f"出桿速度：{self.speed / 1000:.2f} m/s（滾輪調整）\n"
            f"滑鼠靈敏度：{self.sens:.2f}（+ / -）\n"
            f"已送出封包：{self.sent}\n"
            f"運桿盒模式：{'開' if self.box else '關'}（B 切換）\n"
            f"最後一桿：{self.last_shot}\n\n"
            "按住滑鼠鍵移動：瞄準　　左鍵單擊／Enter：鎖定\n"
            "空白鍵：出桿　　V：視角　　R：重新開局\n"
            "比賽：Y 自己打　N 要求對手重打　F 指定自由球\n"
            "T：練習模式重打測試桿（預期 004）　　Esc：離開\n\n"
            "FPGA 不回傳狀態，實際狀態請看 LED 0（瞄準）、1（量測）、2（移動）"
        ))


def main():
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(1)   # keep pointer and window coordinates in step
    except OSError:
        pass

    port = sys.argv[1] if len(sys.argv) == 2 else None
    if port is None:
        ports = list(list_ports.comports())
        preferred = next((p.device for p in ports if p.device.upper() == "COM5"), None)
        if preferred:
            port = preferred
        elif len(ports) == 1:
            port = ports[0].device
        else:
            choices = ", ".join(p.device for p in ports) or "none"
            print(f"No COM port selected and found ports: {choices}")
            print("Usage: python tools/pc_mouse.py COM5")
            return 1

    root = tk.Tk()
    try:
        link = Link(port)
    except serial.SerialException as exc:
        root.withdraw()
        messagebox.showerror("UART 連線失敗", f"無法開啟 {port}\n\n{exc}\n\n請確認板卡已接上且沒有其他程式佔用序列埠。")
        root.destroy()
        logging.error("UART open failed port=%s error=%s", port, exc)
        return 1
    Pad(root, link)
    root.title("FPGA 斯諾克球桿")
    root.mainloop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
