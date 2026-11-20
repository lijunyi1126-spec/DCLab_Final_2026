# 斯諾克音效模組：交接說明（給 Claude Code）

把現有的音效換成這個模組，只保留兩種聲音：**球撞球**、**進袋**（不要桿頭聲、不要撞庫聲）。
聲音參數是從真實斯諾克錄音（GoPro 第一視角，12 桿）量出來再調的。

> **重要**：`snooker_sfx.v` 是照 Python 黃金模型逐行寫的，但**還沒有被模擬過**（產生它的環境沒有 iverilog）。
> 第 1 步一定要先跑模擬比對；不一致時，以 `sfx_model.py` 為準去修 RTL，不要反過來改模型。

## 檔案

| 檔案 | 用途 |
| --- | --- |
| `snooker_sfx.v` | 音效 RTL（48 kHz 合成 + 1 階 sigma-delta 輸出） |
| `sfx_consts.vh` | 常數，由 `sfx_model.py consts` 產生，**不要手改** |
| `sfx_model.py` | 黃金模型（逐位元與 RTL 相同）；調聲音只改這裡 |
| `tb_snooker_sfx.v` | testbench：讀 `tb_events.txt`，輸出 `rtl_out.txt` |
| `compare_rtl.py` | 比對 `rtl_out.txt` 與 `expected_out.txt`，並輸出 `rtl_out.wav` |
| `tb_events.txt`, `expected_out.txt` | 測試向量（1.4 s，67,200 個樣本） |
| `sfx_model_demo.wav` | 模型的示範聲音（單顆撞擊由輕到重、單獨進袋、一整桿） |

## 第 1 步：模擬，確認 RTL 與模型逐位元一致

```sh
python3 sfx_model.py consts      # 產生 sfx_consts.vh
python3 sfx_model.py vectors     # 產生 tb_events.txt / expected_out.txt
iverilog -g2005 -o tb_sfx tb_snooker_sfx.v snooker_sfx.v && vvp tb_sfx
python3 compare_rtl.py           # 必須印出 PASS
```

測試向量涵蓋：低於 `MIN_VEL` 的撞擊被忽略、同一個樣本兩次撞擊、撞擊與進袋同時發生、第一顆還在響時第二顆進袋、1.2 ms 內 20 次重擊（飽和）、0.5 s 後的第二聲「咚」。
`compare_rtl.py` 若顯示整體位移 N 個樣本，代表只是 testbench 事件對齊問題；其他不一致就是 RTL 錯了。

## 第 2 步：接進主設計

### 介面

```verilog
snooker_sfx #(.CLK_HZ(65_000_000)) u_sfx (
    .clk        (clk65),
    .rst        (rst),          // 同步、高有效
    .hit_stb    (sfx_hit_stb),  // 每次球對球碰撞一個 clock 的脈波
    .hit_vel    (sfx_hit_vel),  // 0..255，碰撞瞬間的法向相對速度
    .pocket_stb (sfx_pocket),   // 每顆球進袋一個 clock 的脈波（母球也算）
    .sample     (),             // 除錯用
    .sample_stb (),
    .pdm_out    (aud_pdm)
);

// Nexys A7 的 AUD_PWM 要用 open-drain：0 = 拉低，1 = 高阻抗
assign AUD_PWM = aud_pdm ? 1'bz : 1'b0;
assign AUD_SD  = 1'b1;          // 開啟板上音訊放大器
```

- 事件可以在**任何 clock**、**任何數量**送進來（物理在 vblank 一口氣算 8 個子步也沒問題）。模組會累加，在下一個 48 kHz 樣本開始播。多聲重疊不需要額外 voice，因為所有撞擊共用同一條線性濾波鏈。
- `CLK_HZ` 改成主設計實際的時脈（65 MHz）。單獨測試版用 100 MHz 就填 `100_000_000`。

### XDC

```tcl
set_property -dict { PACKAGE_PIN A11 IOSTANDARD LVCMOS33 } [get_ports { AUD_PWM }]
set_property -dict { PACKAGE_PIN D12 IOSTANDARD LVCMOS33 } [get_ports { AUD_SD }]
```

燒錄前先跟 Digilent 官方的 Nexys A7 Master XDC 對一次腳位，也到參考手冊的 Mono Audio Output 確認 AUD_PWM 是 open-drain 的用法。

### 從物理引擎產生事件

- **`hit_stb`**：在球對球碰撞**解算完成、套用衝量的那一刻**送一次（二分法回溯到接觸瞬間之後）。同一次接觸不要在連續子步重複送。
- **`hit_vel`**：用碰撞前兩球速度差在連心線方向的分量（法向相對速度）絕對值。速度單位是 mm／子步 × 2^20，每秒 480 個子步（8 子步 × 60 fps），建議：
  `hit_vel = min(255, v_n_raw >> 15)` → 255 約等於 3.8 m/s。開球的重擊會飽和到 255，輕碰則落在 10–60。
  `v_n_raw < 4 << 15`（約 0.06 m/s）會被 `MIN_VEL` 忽略，用來擋掉靜止接觸造成的「機關槍」聲。
- **`pocket_stb`**：球被判定進袋的那一個子步送一次。
- 撞庫、出桿都**不送事件**。

### 上板前先單獨聽

接物理之前，可以先暫時把按鈕接上去聽聲音，例如 `BTNU` → `hit_stb` 搭配 `hit_vel = 8'd255`，`BTND` → `pocket_stb`（按鈕要先去彈跳，並轉成單一脈波）。插耳機到板子的音訊孔。

## 資源與時序

- 約 29 個乘法器（DSP48），LUT 很少。Artix-7 100T 有 240 個 DSP。
- 每 1,354 個 clock 才算一個樣本：`ph0` 把所有乘積存進暫存器，`ph1` 再更新所有狀態。所以每條路徑最多只經過「暫存器 → 一次乘法 → 暫存器」或「暫存器 → 加法、飽和 → 暫存器」，在 65 MHz 下應該很輕鬆。
- 如果主設計的 WNS 因此變差，檢查 `res_q()` 那段（44-bit 三數相加 → 取負 → 位移 → 飽和）。必要時可以拆成兩個 phase。

## 想調聲音時

1. 改 `sfx_model.py` 最上面的 `C[...]` 參數（頻率、衰減、增益）。
2. `python3 sfx_model.py wav` 先在電腦上聽 `sfx_model_demo.wav`。
3. `consts` → `vectors` → 重跑第 1 步，確認 PASS 再上板。

常用旋鈕：`GC`（撞球音量）、`GT`／`GTL`／`GR`（進袋的低頻咚、悶聲、滾動聲）、`MIN_VEL`、`KNOCK_DELAY`（第二聲咚的延遲）、`AMP_FLOOR`／`AMP_SLOPE`（速度 → 音量的對應）。

## 參考：從真實錄音量到的數字（模型已對齊）

| | 真實錄音 | 模型 |
| --- | --- | --- |
| 撞球聲長度 | 1–2 ms 內掉 20 dB，沒有餘音 | 相同 |
| 撞球聲能量 <1k／1–5k／>5k Hz | 2–7／91–94／3–4 % | 5／92／2 % |
| 撞球聲頻譜重心 | 2,318–2,574 Hz | 2,551–2,589 Hz |
| 進袋峰值／前 20 ms | −9 到 −14／−16 到 −20 dBFS | −11／−18.5 dBFS |
| 進袋之後的滾動聲 | −25 到 −35 dBFS，持續 0.5–1 s | −25 到 −41 dBFS |
| 進袋能量 <300／300–1k／1–2.5k／2.5–5k／>5k | 約 49／14／23／10／3 % | 48／21／22／8／2 % |
