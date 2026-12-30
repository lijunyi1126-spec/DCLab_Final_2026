---
marp: true
theme: default
paginate: true
size: 16:9
style: |
  section {
    background-color: #0d1f18;
    color: #ffffff;
    font-family: "Segoe UI", "Microsoft JhengHei", sans-serif;
    padding: 32px 44px;
    font-size: 20px;
    line-height: 1.45;
  }
  h1, h2 {
    color: #6ee7b7;
    margin-top: 0;
  }
  h1 { font-size: 40px; margin-bottom: 10px; }
  h2 { font-size: 28px; border-bottom: 2px solid #34d399; padding-bottom: 6px; margin-bottom: 14px; }
  h3 { font-size: 21px; color: #fde047; margin-top: 0; margin-bottom: 8px; }
  p, li { color: #ffffff; margin-top: 4px; margin-bottom: 4px; }
  strong { color: #fde047; }
  code {
    background-color: #1e3a2f;
    color: #93c5fd;
    padding: 2px 6px;
    border-radius: 4px;
    font-size: 0.9em;
  }
  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 17px;
    margin-top: 6px;
    background-color: #112920;
  }
  th {
    background-color: #1b4332;
    color: #fde047;
    padding: 8px 10px;
    text-align: left;
    border: 1px solid #2d6a4f;
    font-weight: 700;
  }
  td {
    color: #ffffff;
    background-color: #132c22;
    padding: 7px 10px;
    border: 1px solid #2d6a4f;
  }
  tr:nth-child(even) td {
    background-color: #173529;
  }
  .grid2 {
    display: grid;
    grid-template-columns: 1fr 1fr;
    gap: 20px;
    align-items: start;
  }
  .grid3 {
    display: grid;
    grid-template-columns: 1fr 1fr 1fr;
    gap: 14px;
    align-items: start;
  }
  .card {
    background-color: #132a20;
    border: 1px solid #34d399;
    border-radius: 8px;
    padding: 14px 16px;
  }
  .badge {
    display: inline-block;
    background-color: #065f46;
    color: #ffffff;
    padding: 4px 12px;
    border-radius: 999px;
    font-size: 15px;
    font-weight: 700;
    margin-bottom: 10px;
  }
  .good {
    background-color: #0f3325;
    border-left: 5px solid #34d399;
    color: #ffffff;
    padding: 10px 14px;
    border-radius: 6px;
    margin-top: 10px;
  }
  .warn {
    background-color: #33250f;
    border-left: 5px solid #fbbf24;
    color: #ffffff;
    padding: 10px 14px;
    border-radius: 6px;
    margin-top: 10px;
  }
  img {
    border-radius: 8px;
    border: 2px solid #34d399;
    max-height: 320px;
    object-fit: contain;
    background-color: #000000;
  }
  .caption {
    font-size: 15px;
    color: #d1fae5;
    text-align: center;
    margin-top: 4px;
  }
---

<!-- _paginate: false -->
<div class="badge">NTUEE DCLab 2026 Final Project</div>

# FPGA 1080p60 雙人斯諾克實感機台
### 從 92% 塞爆到 48.6% Slice 的系統架構演進、畫質突破與 PPA 優化

<br>

- **硬體平台**：Nexys A7-100T FPGA + 自製雙通道紅外線光閘 + 轉盤瞄準器 + 雙五向控制盒
- **最終規格**：**1920×1080 @ 60 Hz** · **完整 22 球（15 紅＋6 彩＋母球）** · **雙人斯諾克賽制＋無限回放**
- **核心設計哲學**：**無外部記憶體、無 CPU 軟核**，全系統以純數位邏輯（RTL）與晶片內建 BRAM/DSP 實現
- **報告結構**：系統架構拆解 → 畫質與解析度突破故事 → PPA 逆勢優化 → 驗證與實機 Demo

<!--
各位助教、同學大家好。我們這組做的是跑在 Nexys A7-100T FPGA 上的 1080p60 雙人斯諾克實感機台。
整個系統沒有掛載外部 DDR 記憶體，也沒有用軟核處理器，從物理碰撞、規則裁判、3D 透視投影到 1080p60 即時渲染與共鳴音效，全部用純數位邏輯寫成。
今天報告會先詳細介紹系統架構與無 Framebuffer 的即時渲染管線，接著分享我們在解析度與畫質上「多次失敗後突破」的演進故事，最後說明我們如何讓畫素量增加 6.75 倍的同時，把 FPGA 的 Slice 使用率從初版 92% 壓低到 48.6%。
-->

---

## 一、 專案目標與核心成果：為什麼做這台機台？

<div class="grid2">
<div class="card">

### 我們解決了什麼問題？
1. **真實體感輸入取代鍵盤滑鼠**：
   - 用實體球桿推真球通過**雙通道光閘**測出真實初速
   - 轉動**實體轉盤**控制瞄準方向、五向鍵控制**加塞打點**
2. **純 FPGA 挑戰 1080p60 無 Framebuffer 渲染**：
   - Nexys A7 只有約 600 KB 內建記憶體，連一張 1080p 畫面（約 6.2 MB）都存不下
   - 必須用 **On-the-fly 掃描線即時管線**，每個像素週期只有 **6.7 ns**
3. **完整的 22 球斯諾克物理與雙人賽制**：
   - 含自旋（推/拉/側塞）、庫邊反彈、犯規重打、自由球與每桿自動回放

</div>
<div class="card">

### 逆勢優化的最終成績單

| 指標 | 640×480 初版 | 1080p60 最終優化版 | 變化 |
| :--- | :---: | :---: | :---: |
| **畫面解析度** | 640×480 | **1920×1080 @ 60Hz** | **畫素 6.75×** |
| **場上球數** | 少球初版 | **完整 22 球（15 紅）** | **規則完整** |
| **Slice 使用率** | 14,590 (**92.0%**) | **7,698 (48.57%)** | **↓ 47.2%** |
| **LUT 邏輯單元** | 46,010 (72.6%) | **25,320 (39.94%)** | **↓ 45.0%** |
| **暫存器 (FF)** | 24,814 (19.6%) | **12,649 (9.98%)** | **↓ 49.0%** |
| **時序餘裕 (WNS)** | 40 MHz 單時脈 | **74.25 / 148.5 MHz 全過** | **0 違規** |

</div>
</div>

<!--
先看我們要解決的挑戰與最終成績。
一方面我們把傳統電腦桌球改成「實體推球過光閘＋轉盤瞄準」的體感機台；另一方面在純硬體上，Nexys A7 內建記憶體連一張 1080p 的圖都放不下，所以全部畫面必須在掃描線送出的當下即時算出來。
最反直覺的結果在右邊這張表：從 640×480 升級到 1080p60、球數升到完整 22 球，但我們透過架構重構，讓 Slice 使用率反而從 92% 降到 48.57%。接下來我們先看清楚整套系統的架構是怎麼運作的。
-->

---

## 二、 系統硬體總架構：三大時脈與功能分區

<svg viewBox="0 0 960 350" style="width:100%; height:auto; background-color:#091410; border-radius:8px; border:1px solid #2d6a4f;">
  <defs>
    <marker id="arr" markerWidth="8" markerHeight="8" refX="7" refY="3" orient="auto">
      <path d="M0,0 L0,6 L8,3 z" fill="#6ee7b7"/>
    </marker>
    <marker id="arrY" markerWidth="8" markerHeight="8" refX="7" refY="3" orient="auto">
      <path d="M0,0 L0,6 L8,3 z" fill="#fde047"/>
    </marker>
  </defs>
  <!-- Zones -->
  <rect x="12" y="12" width="215" height="326" rx="8" fill="#0f2338" stroke="#60a5fa" stroke-width="1.5"/>
  <text x="120" y="36" fill="#93c5fd" font-size="16" font-weight="bold" text-anchor="middle">1. 實體感測與控制輸入</text>

  <rect x="242" y="12" width="446" height="326" rx="8" fill="#0f2a1f" stroke="#34d399" stroke-width="1.5"/>
  <text x="465" y="36" fill="#6ee7b7" font-size="16" font-weight="bold" text-anchor="middle">2. 74.25 MHz 運算與雙像素渲染核心</text>

  <rect x="703" y="12" width="245" height="326" rx="8" fill="#2e210a" stroke="#fbbf24" stroke-width="1.5"/>
  <text x="825" y="36" fill="#fde047" font-size="16" font-weight="bold" text-anchor="middle">3. 148.5 MHz 輸出域</text>

  <!-- Inputs -->
  <rect x="25" y="55" width="190" height="54" rx="6" fill="#1e3a5f" stroke="#60a5fa"/>
  <text x="120" y="77" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">雙通道紅外線光閘</text>
  <text x="120" y="97" fill="#dbeafe" font-size="12" text-anchor="middle">兩道光遮斷時間差 → 球速×1.5</text>

  <rect x="25" y="123" width="190" height="54" rx="6" fill="#1e3a5f" stroke="#60a5fa"/>
  <text x="120" y="145" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">PS/2 光學轉盤</text>
  <text x="120" y="165" fill="#dbeafe" font-size="12" text-anchor="middle">離合按住時累積旋轉角度 (×2)</text>

  <rect x="25" y="191" width="190" height="54" rx="6" fill="#1e3a5f" stroke="#60a5fa"/>
  <text x="120" y="213" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">兩組五向鍵控制盒</text>
  <text x="120" y="233" fill="#dbeafe" font-size="12" text-anchor="middle">加塞打點 / 45° 轉向 / 犯規裁決</text>

  <rect x="25" y="259" width="190" height="54" rx="6" fill="#1e3a5f" stroke="#60a5fa"/>
  <text x="120" y="281" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">USB-UART PC 介面</text>
  <text x="120" y="301" fill="#dbeafe" font-size="12" text-anchor="middle">即時調校摩擦參數 / 紀錄擊球</text>

  <!-- Core Left -->
  <rect x="258" y="55" width="195" height="72" rx="6" fill="#14532d" stroke="#34d399"/>
  <text x="355" y="79" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">22 球剛體物理引擎</text>
  <text x="355" y="98" fill="#d1fae5" font-size="12" text-anchor="middle">定點數碰撞 / 滾動滑動摩擦 / 自旋</text>
  <text x="355" y="116" fill="#fde047" font-size="11" text-anchor="middle">雙 Bank 狀態記憶支援無記憶體回放</text>

  <rect x="258" y="143" width="195" height="72" rx="6" fill="#14532d" stroke="#34d399"/>
  <text x="355" y="167" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">斯諾克裁判與流程控制</text>
  <text x="355" y="186" fill="#d1fae5" font-size="12" text-anchor="middle">進袋計分 / 犯規 / 自由球 / 重打</text>
  <text x="355" y="204" fill="#d1fae5" font-size="12" text-anchor="middle">依序掃描 22 球完成狀態裁決</text>

  <rect x="258" y="231" width="195" height="90" rx="6" fill="#14532d" stroke="#34d399"/>
  <text x="355" y="255" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">3D 投影與自動運鏡單元</text>
  <text x="355" y="274" fill="#d1fae5" font-size="12" text-anchor="middle">第一人稱 3D / 上帝俯視雙視角</text>
  <text x="355" y="292" fill="#d1fae5" font-size="12" text-anchor="middle">60Hz 真實幾何射線預測</text>
  <text x="355" y="310" fill="#fde047" font-size="11" text-anchor="middle">共用 CORDIC 三角函數與除法器</text>

  <!-- Core Right -->
  <rect x="475" y="55" width="198" height="80" rx="6" fill="#065f46" stroke="#6ee7b7"/>
  <text x="574" y="79" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">掃描線球體預處理緩衝</text>
  <text x="574" y="98" fill="#d1fae5" font-size="12" text-anchor="middle">趁水平消隱 (HBlank) 篩選該行球體</text>
  <text x="574" y="116" fill="#fde047" font-size="11" text-anchor="middle">預先算好球面光影 → 寫入偶/奇 Bank</text>

  <rect x="475" y="150" width="198" height="92" rx="6" fill="#065f46" stroke="#6ee7b7"/>
  <text x="574" y="174" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">雙像素即時著色與混色器</text>
  <text x="574" y="193" fill="#d1fae5" font-size="12" text-anchor="middle">每拍產出 2 像素 (偶/奇)</text>
  <text x="574" y="211" fill="#d1fae5" font-size="12" text-anchor="middle">共享球桌背景 + 逐像素球體/準線</text>
  <text x="574" y="229" fill="#d1fae5" font-size="12" text-anchor="middle">7 階接觸陰影 + 9 階木框遮擋</text>

  <rect x="475" y="257" width="198" height="64" rx="6" fill="#065f46" stroke="#6ee7b7"/>
  <text x="574" y="281" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">物理共鳴音效合成器</text>
  <text x="574" y="300" fill="#d1fae5" font-size="12" text-anchor="middle">15 組共鳴濾波器分時共用 → PWM</text>

  <!-- Output -->
  <rect x="720" y="75" width="210" height="82" rx="6" fill="#78350f" stroke="#fbbf24"/>
  <text x="825" y="100" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">雙掃描線跨時脈橋接</text>
  <text x="825" y="120" fill="#fef3c7" font-size="12" text-anchor="middle">2 條 24-bit×960 BRAM 乒乓緩衝</text>
  <text x="825" y="139" fill="#fef3c7" font-size="12" text-anchor="middle">74.25 MHz 寫入 → 148.5 MHz 讀出</text>

  <rect x="720" y="177" width="210" height="72" rx="6" fill="#78350f" stroke="#fbbf24"/>
  <text x="825" y="202" fill="#ffffff" font-size="14" font-weight="bold" text-anchor="middle">3 級管線 HUD 疊加層</text>
  <text x="825" y="222" fill="#fef3c7" font-size="12" text-anchor="middle">比分板 / 15 紅狀態 / 小地圖 / 桿點</text>
  <text x="825" y="240" fill="#fef3c7" font-size="12" text-anchor="middle">單份邏輯省下雙倍面積</text>

  <rect x="720" y="268" width="210" height="50" rx="6" fill="#451a03" stroke="#fbbf24"/>
  <text x="825" y="298" fill="#fde047" font-size="15" font-weight="bold" text-anchor="middle">1080p60 VGA ＋ 音訊輸出</text>

  <!-- Arrows -->
  <line x1="215" y1="82" x2="254" y2="82" stroke="#6ee7b7" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="215" y1="150" x2="254" y2="265" stroke="#6ee7b7" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="215" y1="218" x2="254" y2="178" stroke="#6ee7b7" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="453" y1="91" x2="471" y2="91" stroke="#6ee7b7" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="453" y1="275" x2="471" y2="108" stroke="#6ee7b7" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="574" y1="135" x2="574" y2="147" stroke="#6ee7b7" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="673" y1="196" x2="716" y2="116" stroke="#fde047" stroke-width="2" marker-end="url(#arrY)"/>
  <line x1="825" y1="157" x2="825" y2="174" stroke="#fde047" stroke-width="2" marker-end="url(#arrY)"/>
  <line x1="825" y1="249" x2="825" y2="265" stroke="#fde047" stroke-width="2" marker-end="url(#arrY)"/>
</svg>

<div class="caption">單一鎖相迴路 (MMCM, VCO 742.5 MHz) 產生嚴格 1:2 同步雙時脈，完全避免非同步 CDC 的不確定延遲</div>

<!--
這張圖完整呈現三個時脈與功能分區：
最左邊是光閘、轉盤、五向鍵與 UART 輸入；中間是 74.25 MHz 核心運算區，包含物理引擎、裁判機、3D 投影，以及一次處理兩個像素的渲染管線；最右邊是 148.5 MHz 輸出區，透過兩條掃描線 BRAM 把像素接出來，疊加三級管線的 HUD 後送給 1080p60 螢幕。
值得注意的是：74.25 MHz 與 148.5 MHz 是由同一顆 MMCM 產生的嚴格 1:2 同步時脈，所以跨時脈橋接非常穩健。
-->

---

## 三、 系統架構細節（一）：無 Framebuffer 怎麼畫出 1080p60？

一般顯示系統會把整張畫面存進記憶體再讀出來；但我們只有晶片內建 BRAM，因此設計了 **「逐線預處理 ＋ 雙像素即時混色」** 管線：

<div class="grid3">
<div class="card">

### 階段 A：每幀消隱期 (VBlank)
1. 依目前攝影機位置（3D 或俯視），把 **22 顆球投影到螢幕座標** `(u, v, 半徑, 深度)`。
2. 同時透過 **60 Hz 幾何射線**，計算白球撞向庫邊與其他 21 顆球的預測瞄準線段。
3. 算出 6 個球袋與 4 條木框在螢幕上的投影邊界。

</div>
<div class="card">

### 階段 B：每條線消隱期 (HBlank)
1. 掃描線還沒開始輸出前（每行共有 `1100` 個時脈，畫面外有 `140` 個空檔），預先篩選出 **「會出現在下一條水平線上的球」**。
2. **先算好球面光影與顏色**（預著色），依水平座標拆成偶數像素與奇數像素，存入雙緩衝 **Bank A / Bank B**。

</div>
<div class="card">

### 階段 C：畫素輸出期 (Active)
1. 每拍 (`74.25 MHz`) **同時輸出偶、奇 2 個像素**。
2. 背景管線算出該座標屬於「綠絨布 / 木框 / 袋口 / 地面陰影」，並套用燈光衰減。
3. 依深度優先序疊合：**背景 → 球底接觸陰影 → 球體 → 預測準線 → 球桿 → 9 階木框遮擋 → 4×4 抖動**，寫入橋接 BRAM。

</div>
</div>

<div class="good">
<strong>關鍵優勢：</strong> 整套渲染只需 <strong>2 條掃描線 BRAM（不到 1% 整張畫面大小）</strong>，且將複雜的球面著色移到 HBlank 預先計算，有效控制畫素輸出階段的邏輯深度。
</div>

<!--
很多同學會好奇：沒有外部記憶體怎麼畫出 1080p60 的 3D 畫面？這頁就是核心原理，分成三個時間尺度：
第一，在垂直消隱期（VBlank）做 3D 投影，算出 22 顆球與 60 Hz 預測線在螢幕上的位置；
第二，在每一條掃描線開始前的水平空檔（HBlank），提前篩選出這一橫列會經過哪些球，把球體的立體光影算好寫進線緩衝；
第三，正式掃描時，74.25 MHz 每拍同時吐出兩個像素，依序疊加背景、球底陰影、球體、瞄準線與近處木框遮擋。這樣只要極小的 BRAM 就能跑滿 1080p60。
-->

---

## 四、 系統架構細節（二）：22 球物理引擎與雙人規則

<div class="grid2">
<div class="card">

### 定點數剛體物理引擎
- **時間步進**：每次擊球以 **Q16.16 定點數**進行高頻物理步進，不依賴浮點運算 IP，精準重現真實斯諾克物理。
- **完整力學模型**：
  - **球與球彈性碰撞**：拆解法向（速度交換）與切向（摩擦與側塞效應）。
  - **滾動與滑動分離**：母球剛出桿時處於滑動狀態，依滑動摩擦衰減自旋並轉為純滾動，實現**推桿（Follow）、拉桿（Draw）與左/右塞**。
  - **庫邊與袋口幾何**：含袋口圓角反彈（Corner Mouth），角度不對會彈出袋口。
- **雙 Bank 狀態記憶**：物理核心維護兩份獨立的 22 球狀態記憶體——一份跑正常比賽，另一份保存擊球前快照，用來做**零錄影記憶體回放**。

</div>
<div class="card">

### 雙人斯諾克規則狀態機
- **完整賽制流程**：支援「練習模式」與「雙人正式賽 (`SW6`)」。
- **自動裁判 (`22 球循序掃描`)**：
  1. 追蹤母球第一撞擊球種（該打紅球或指定彩球）。
  2. 判定進袋合法性、計算得分並自動將彩球復位。
  3. 判定犯規（母球進袋、未擊中目標球、打錯球種）並計算罰分（4–7 分）。
- **互動式犯規處置**：
  - 犯規後對手可選 **自行接手** 或 **要求犯規方重打 (`OK PLAY DOWN AGAIN`)**。
  - 支援 **自由球 (`FREE`)** 指定彩球，以及 **母球在手** 五向鍵擺球。

</div>
</div>

<!--
再來講物理與規則架構。我們的物理引擎全部用 Q16.16 定點數實作，包含球球碰撞的法向與切向摩擦、滑動轉滾動的桿法物理，還有真實的袋口圓角反彈。
而且因為物理核心搭配了雙 Bank 狀態記憶，每次打球前會先備份球局，這不僅讓正常比賽跟回放可以共用同一套物理引擎，也省下龐大的錄影記憶體。右邊則是完整的雙人斯諾克裁判狀態機，連犯規重打與自由球都做進硬體裡。
-->

---

## 五、 突破故事（一）：從 1280 失敗到 1080p60 雙像素＋零誤差時脈

<div class="grid2">
<div class="card">

### 遭遇的失敗與瓶頸
1. **11/18 嘗試直上 1280 解析度失敗**
   - 原本採「1 個時脈算 1 個像素」，但背景取樣與混色管線長達 **29 層組合邏輯（約 18.3 ns）**。
   - 1280 / 1080p 需要 `108–148.5 MHz`（每拍僅 6.7–9.2 ns），硬拉頻率導致時序大面積崩潰，畫面破圖。
2. **類比 VGA 螢幕的滾動水波紋**
   - 早期鎖相迴路除頻比例不精確，產生微小時脈誤差，與 Dell P2319H 螢幕內部的類比 ADC 取樣相位拍頻，造成畫面出現滾動橫紋。
3. **球堆密集區掃描線超時撕裂**
   - 1080p 每行只有 `1100` 個時脈，鏡頭靠近球堆時，舊版算一行的時間超過 `1100` 拍，導致畫面中段連續漏線破損。

</div>
<div class="card">

### 我們的架構突破
1. **改為 74.25 MHz 雙像素管線 (2 px/clk)**
   - 核心維持較寬鬆的 `74.25 MHz`（13.4 ns），但每拍同時產出偶、奇兩個像素，再用 **雙掃描線 BRAM** 橋接到 `148.5 MHz` VGA 輸出。
   - 同時把最長的 29 層組合路徑對半切管線，輕鬆通過時序。
2. **0.000% 誤差 MMCM ＋ 高速輸出腳位鎖定**
   - 設定 `VCO = 742.5 MHz (×37.125 ÷ 5)` 產生精準 148.500 MHz，並將 14 根 VGA 腳位鎖在 I/O 暫存器 (`IOB TRUE`) 與 `SLEW FAST`，徹底消除水波紋。
3. **掃描線週期預算壓縮**
   - 優化預處理週期分配，即使在 22 球最密集視角下，單線最忙僅需 **799 / 1100 clks**，達成 **0 超時**。

</div>
</div>

<!--
接下來講我們最精彩的幾個「失敗後突破」的故事。
第一個是解析度卡關：11 月中我們嘗試直接把單像素系統拉到 1280，結果時序完全崩潰，因為當時渲染有 29 層邏輯，跑不到 100 多 MHz；而且類比 VGA 還出現滾動水波紋。
後來我們徹底改變策略：把主系統留在 74.25 MHz，但改成「一拍同時算兩個像素」，再用掃描線 BRAM 橋接到 148.5 MHz 輸出；同時用 MMCM 算出 0.000% 誤差的精準時脈，水波紋與時序問題一次根治。
-->

---

## 六、 突破故事（二）：畫質的四階段演進與除錯（圖文對照）

<div class="grid2">
<div>
  <img src="assets/fp_early.png" style="width:100%; max-height:245px;"/>
  <div class="caption">早期版本：1D 背景水平色帶、平面感重、缺乏接觸陰影</div>
  <img src="assets/rail_occ.png" style="width:100%; max-height:200px; margin-top:8px;"/>
  <div class="caption">修復遠端邊界溢位與 9 階木框遮擋貼邊球實測圖</div>
</div>
<div>

### 四個階段的嘗試、失敗與突破
1. **階段一（色帶問題）**：早期 1D 背景在 4-bit VGA 輸出下產生明顯水平色帶；球面高光在赤道出現藍綠色階。
   - **突破**：改為 2D 聚光燈背景＋ **4×4 Bayer 空間抖動 (Dithering)**，並移除多餘色階近似，消除肉眼色帶。
2. **階段二（材質嘗試失敗）**：曾加入 XOR 雜訊模擬絨布，結果在俯視角與像素網格干涉產生**摩爾紋方格**。
   - **突破**：改為隨距離衰減的 **1 mm 羊毛絨微紋理**，近看有質感、遠看零干涉。
3. **階段三（幾何邊界 Bug 連環修）**：
   - 遠端袋口出現**棕色咬痕破洞** → 改用**解析幾何交線公式**消除穿幫。
   - 球靠近右緣**拉成長線**、超過 4.1 公尺**遠台球消失** → 擴增投影座標位寬並修正邊界裁切。
   - 前後球**影子重疊出現白圈** → 修正混色優先權，重疊區一律取最深黑。
4. **階段四（立體光影完成）**：加入 **7 階球底接觸陰影**、**9 階木框遮擋**與 **24-bit 斜面木紋＋黃銅高光**。

</div>
</div>

<!--
第二個故事是畫質的多階段演進，這張左右對比可以很清楚看到變化。
我們在畫質上踩過不少坑：一開始 1D 背景在 4-bit VGA 上出現明顯的水平色帶；後來加了雜訊模擬球檯絨布，結果俯視圖卻冒出摩爾紋方格；進入 1080p 後又陸續遇到遠端袋口穿幫破洞、球靠近螢幕右緣拉成長線、超過 4.1 公尺的球突然消失、還有兩顆球影子重疊時出現白圈。
我們一一把這些問題修掉：用 4×4 Bayer 抖動去色帶、距離衰減羊毛絨去摩爾紋、解析幾何公式修袋口破洞、擴充座標位寬救回遠端球，最後才呈現出右邊這種有接觸陰影與木框遮擋的實體質感。
-->

---

## 七、 突破故事（二延續）：終版 1080p60 雙視角與細節展示

<div class="grid2">
<div>
  <img src="assets/fp_1080p.png" style="width:100%; max-height:280px;"/>
  <div class="caption">終版第一人稱 3D 視角：2D 聚光燈、木紋斜角、球面立體高光與 Contact AO</div>
</div>
<div>
  <img src="assets/top_1080p.png" style="width:100%; max-height:280px;"/>
  <div class="caption">終版上帝俯視角：無摩爾紋絨布、7 階接觸陰影、22 球與 60Hz 預測線</div>
</div>
</div>

<div class="grid2" style="margin-top:10px;">
<div>
  <img src="assets/pockets_1080p.png" style="width:100%; max-height:155px;"/>
</div>
<div class="card" style="font-size:18px;">
  <h3>細節驗證亮點（左下為袋口特寫）</h3>
  <ul>
    <li><strong>遠端角袋與中袋</strong>：無棕色咬痕穿幫，具黃銅邊框金屬高光</li>
    <li><strong>1080p HUD</strong>：右上角即時小地圖＋左下角球桿打點位置</li>
  </ul>
</div>
</div>

<!--
這三張是我們最終版 1080p60 的實測模擬輸出圖：左上角是第一人稱 3D 視角，右上角是上帝俯視角，底下則是遠端袋口的局部放大特寫。可以看到木紋斜角、黃銅袋口高光、球體底部的接觸陰影，以及右上角的即時小地圖都非常清晰乾淨。
-->

---

## 八、 突破故事（三）：PPA 架構大瘦身 — 渲染器如何減肥 75%？

為什麼升級成「一次算 2 個像素」的 1080p60，渲染器邏輯反而從 **17,109 LUT 降到 4,291 LUT**？

<div class="grid3">
<div class="card">

### 1. 從 4 路取樣變 1 路共享
- **初版痛點**：640×480 版為了抗鋸齒與多區域判斷，放了 **4 套背景取樣單元**，光這一塊就吃掉全晶片 **31% LUT (14,098)**。
- **突破**：改為單路背景取樣，並且在雙像素管線中，讓**偶/奇兩個相鄰像素共用低頻背景、燈光與木紋**（直接省下 19 顆 BRAM 與 1,760 LUT）。
- **品質不打折**：球體邊緣、陰影、準線與 HUD 仍保持全 1080p 逐像素精度。

</div>
<div class="card">

### 2. 球面著色往前提一級 (Pre-shading)
- **原本痛點**：若在雙像素輸出階段做球面查表與乘法，必須複製 2 套昂貴的著色器與雙埠記憶體。
- **突破**：把球體著色查表與光影乘法**提前 1× 放進 HBlank 預處理階段**，算好 `{覆蓋率, R, G, B}` 再寫入雙緩衝 Bank。
- **結果**：正式掃描輸出時只做單純混色，拔除雙份乘法器。

</div>
<div class="card">

### 3. 球檯四象限對稱折疊
- **原本痛點**：6 個袋口周圍拆成 17 種區域硬背進 32,768 筆 ROM，吃掉 **19 顆大型 BRAM**。
- **突破**：利用斯諾克球檯**上下、左右完全對稱**的幾何特性，透過座標折疊與幾何公式動態映射，只存一份基礎形狀。
- **結果**：背景取樣所需 BRAM 從 **19 顆驟降為 5.5 顆**！

</div>
</div>

<!--
接著回答最關鍵的問題：為什麼畫素量變 6.75 倍，邏輯面積卻能大幅縮小？我們先看佔比最大的渲染器，怎麼從 17,109 顆 LUT 減肥 75% 降到 4,291 顆：
第一，初版放了 4 套背景取樣器吃掉全晶片三成面積；我們把它整併成 1 套，而且讓相鄰的偶數與奇數像素共用低頻背景與木紋，只有球體邊緣、陰影跟準線維持全 1080p 逐像素。
第二，把球面光影乘法往前提一級到 HBlank 預處理階段算完，輸出階段就不用複製兩套著色器。
第三，利用球檯上下左右對稱的幾何特性，把原本硬背 6 個袋口的超大 ROM 折疊起來，BRAM 直接從 19 顆砍到 5.5 顆。
-->

---

## 九、 突破故事（四）：物理、裁判與音效的面積優化哲學

除了渲染器，我們也徹底重構了「物理、裁判、音效」三大模組，消滅大量浪費面積的平行多工器與暫存器：

<div class="grid3">
<div class="card">

### 1. 物理引擎「CPU 化」
- **原本**：每次碰撞把兩顆球的數十個 32-bit 變數全攤開在獨立暫存器 (FF)，乘法器前接了超寬 **28 選 1 多工器**；球狀態拆成 **14 塊小記憶體**。
- **優化**：改為像迷你 CPU 一樣的 **64 格高速 Register File**，需要哪個欄位才讀取送進乘法器；球狀態整併成 **單一顆 BRAM**。
- **成效**：LUT `19,523 → 7,662` (**↓ 61%**)，FF 砍半！

</div>
<div class="card">

### 2. 裁判機「迴圈收斂」
- **原本**：模組內本來就有依序掃描 22 顆球的迴圈，但外面又額外鋪了 **5 棵超寬平行比較樹**，同時抓 22 顆球做表決與找最大值。
- **優化**：把找最大值、合法性判定與裁決全部**塞進原本就在跑的 22 球循序迴圈**裡逐顆累加比較，拔除外部 5 棵龐大邏輯樹。
- **成效**：大幅降低佈線擁塞與組合邏輯延遲。

</div>
<div class="card">

### 3. 音效與延遲鏈「記憶體化」
- **原本**：音效合成器為了模擬球桌共鳴，用了 **15 組獨立濾波器暫存器**；渲染管線用大量 FF 延遲寬度 24-bit 的顏色資料。
- **優化**：
  - 音訊取樣率遠低於 74.25 MHz，將 15 組濾波器收進一塊 **`16×24` 分散式記憶體**輪流更新。
  - 管線改延遲 **10-bit 查表位址**而非 24-bit 顏色資料，自動壓縮進 LUT 移位暫存器 (SRL)。

</div>
</div>

<!--
另一半的面積節省來自物理、裁判與音效三大模組：
原本的設計為了即時性，習慣把所有資料同時攤開在桌面上：物理引擎用了幾十個獨立 32-bit 暫存器配 28 選 1 多工器；裁判機在外面鋪了 5 棵平行比較樹；音效器放了 15 組獨立濾波器。
我們用三個方法重構：物理引擎改成像迷你 CPU 的 64 格 Register File 配單一 BRAM；裁判機把比較樹收進原本的 22 球掃描迴圈；音效器 15 組濾波器收進一小塊分散式記憶體分時輪詢。這就是為什麼最後 Slice 能壓到 48.6% 的核心原因。
-->

---

## 十、 PPA 量化演進總表與模組級拆解

<div class="grid2">
<div>

### 全晶片資源演進（Vivado Routed 實測）

| 指標 (Nexys A7-100T) | 初版 640×480 | 720p 過渡版 | 1080p60 初版 | **終版優化** |
| :--- | :---: | :---: | :---: | :---: |
| **Slice LUTs** *(63,400)* | 46,010 (72.6%) | 26,530 (41.9%) | 26,558 (41.9%) | **25,320 (39.94%)** |
| **Slices** *(15,850)* | 14,590 (**92.0%**) | 9,989 (63.0%) | 8,453 (53.3%) | **7,698 (48.57%)** |
| **Flip-Flops** *(126,800)* | 24,814 (19.6%) | 19,428 (15.3%) | 15,633 (12.3%) | **12,649 (9.98%)** |
| **Block RAM** *(135)* | 23.5 (17.4%) | 35.5 (26.3%) | 81.5 (60.4%) | **68.5 (50.74%)** |
| **DSP48E1** *(240)* | 47 (19.6%) | 68 (28.3%) | 69 (28.8%) | **69 (28.75%)** |
| **WNS (`clk` / `pix`)** | +3.01 ns @40M | +0.61 / +8.04 ns | +0.005 / +0.068 ns | **+0.021 / +0.448 ns** |
| **晶片總功耗** | 0.558 W | 0.678 W | 0.661 W | **0.663 W** |

</div>
<div>

### 主要模組 LUT 變化對比

| 功能模組 | 初版 640×480 | 終版 1080p60 | 變化原因 |
| :--- | :---: | :---: | :--- |
| **物理引擎** | 19,523 (42%) | **7,662 (30%)** | **↓ 60.8%** (Regfile+單 BRAM) |
| **渲染＋背景** | 17,109 (37%) | **4,291 (17%)** | **↓ 74.9%** (預著色+共享+對稱) |
| **3D 投影單元** | 2,436 (5%) | **3,785 (15%)** | 新增 60Hz 射線＋自動運鏡 |
| **線段預處理** | 2,175 (5%) | **1,293 (5%)** | **↓ 40.6%** (精簡緩衝與管線) |
| **規則裁判機** | 2,012 (4%) | **1,891 (7%)** | 升級 22 球完整賽制反更省 |
| **其餘介面/音效** | ~2,755 (6%) | **~6,398 (25%)** | 含雙人控制、HUD 與共鳴音效 |

</div>
</div>

<div class="good">
<strong>PPA 設計總結：</strong> 善用 FPGA 內建的 <strong>BRAM 與 DSP 換取大量 LUT/FF</strong>，並用<strong>分時共用與 HBlank 預處理</strong>取代平行展開，在 6.75 倍畫素率下達成更寬鬆的時序餘裕 (+0.448 ns) 與僅 +0.1 W 的功耗代價。
</div>

<!--
這張總表把整個演進數字完整攤開：從初版 92% Slice 快塞爆，到 720p 過渡版、1080p 初版 53.3%，再到最終版 48.57% Slice、39.94% LUT 與不到 10% 的 Flip-Flop，同時把 148.5 MHz 的時序餘裕從原本貼邊的 0.068 ns 拉開到穩健的 0.448 ns。
右邊模組拆解更清楚看到，省下來的資源全部投資在 60 Hz 射線預測、自動運鏡與雙人完整賽制上。
-->

---

## 十一、 體驗創新：60Hz 射線、自動運鏡與無記憶體回放

<div class="grid3">
<div class="card">

### 1. 真實瞄準與轉盤操控
- **60 Hz 幾何射線**：每幀即時對 4 條庫邊與 21 顆目標球做碰撞預判，取代早期 400 mm 短預覽線。
- **轉盤靈敏度 ×2**：按住離合鍵旋轉轉盤，畫面與瞄準角度即時跟隨；支援 **±45° 快速切角**。
- **極座標自動對準**：每桿結束回到瞄準時，自動計算最近可打球角度並平滑轉過去（約 0.75 s，動轉盤立刻交還控制）。

</div>
<div class="card">

### 2. 擊球追蹤與直覺出桿
- **無確認鍵出桿**：瞄準與加塞完成後，直接推球通過雙通道光閘即出桿（擺球時按住離合防誤觸）。
- **擊球追球鏡頭**：母球撞擊目標球後，鏡頭平滑轉向目標球看它進袋（最多跟 2.5 s），再自動切回母球，臨場感極強。

</div>
<div class="card">

### 3. 零錄影記憶體回放
- **確定性物理重演**：利用硬體定點數引擎「同輸入必得同結果」的特性，擊球前備份至 Bank 1，球停後自動重算一次同一桿並重播音效。
- **自由切換視角**：完全不吃錄影記憶體、時長無上限，且回放中可切換 **上帝俯視 / 母球追蹤視角** 或一鍵跳過。

</div>
</div>

<!--
除了效能優化，我們在操作體驗上也做了很多貼心設計：
第一是 60 Hz 即時射線預判，加上每桿結束後自動平滑對準下一顆目標球；
第二是出桿不需要按確認鍵，直接推球過光閘就會擊球，撞到目標球後鏡頭還會自動轉去看目標球進袋；
第三是零錄影記憶體回放，回放中還能自由切換上帝視角或母球追蹤視角。
-->

---

## 十二、 自動化驗證與實戰除錯故事

<div class="grid2">
<div class="card">

### 雙層嚴謹驗證流程
1. **物理 Golden Model 比對**
   - 用 Python 寫了一套與硬體完全對齊的參考物理模型。
   - 針對 13 個極端碰撞場景（包含高自旋、庫邊夾角、連環撞擊）跑出 **74,360 行逐幀比對 trace，達成 0 誤差**（最忙一幀 34,893 cycles）。
2. **1080p 渲染逐像素模擬**
   - 在模擬器直接將 RTL 輸出的 VGA 訊號轉存成 PNG，逐一檢查遠端球、袋口接縫、影子重疊與掃描線週期（確認無溢出）。

</div>
<div class="card">

### 實戰開發的三個經典 Debug
1. **UART 即時熱調手感參數**
   - 原本調一次滑動/滾動摩擦要等 Vivado 編譯 20 分鐘；後來改用 UART 線上改寫參數，邊打邊調出 **滑動 0.16、滾動 0.0055** 的最佳手感再寫死進硬體。
2. **Windows 滑鼠右鍵事件被吃掉**
   - 電腦端軟體在 Windows Tk 下右鍵常被回報成左鍵，導致無法鎖定瞄準；改為「移動 ≥12px 或長按 ≥300ms 才算拖曳瞄準，短按送鎖定脈衝」根治。
3. **硬體接線對調快速定位**
   - 用板載撥桿開關切換 LED 偵錯頁，不拆外殼即定位控制盒腳位對調並完成修正。

</div>
</div>

<!--
驗證方面，我們不是直接燒上板子碰運氣：物理核心與 Python 參考模型做了 74,360 行的逐幀比對零誤差，渲染器也用模擬直接吐出 PNG 圖片做像素級檢查。
右邊分享一個很實用的 Debug 技巧：為了調出最像真實斯諾克的球檯摩擦手感，原本改一次參數要重編 20 分鐘，後來我們直接用 UART 在不重燒的情況下即時修改硬體暫存器，邊試打邊調出滑動 0.16、滾動 0.0055 的手感。
-->

---

## 十三、 實機 Live Demo 流程（約 5–7 分鐘）

<div class="grid2">
<div class="card">

### 現場演示四部曲
1. **開球與光閘出桿**
   - 展示 1080p60 第一人稱 / 上帝雙視角與 60 Hz 預測線，實測推球過光閘開球。
2. **轉盤瞄準 ＋ 加塞與追球鏡頭**
   - 按住離合轉動轉盤、五向鍵調整下塞/側塞（左下角即時顯示打點），擊球後展示目標球追蹤鏡頭。
3. **確定性自動回放**
   - 球停後自動進入 `REPLAY`，示範切換母球追蹤視角與一鍵跳過。
4. **雙人正式賽制 (`SW6`)**
   - 切入比賽模式，示範犯規後選擇對手重打 (`OK PLAY DOWN AGAIN`) 與自由球擺位。

</div>
<div class="card">

### 現場配置與應變備案
- **上板版本**：最終優化版（48.57% Slice、74.25/148.5 MHz 全過）
- **顯示設備**：支援 1920×1080 @ 60 Hz VGA 輸入（Dell P2319H）
- **PC 輔助監視**：連線顯示每次擊球的實際初速、角度與加塞百分比 log
- **應變備案**：已預錄精華實機操作影片，並保留 720p 備援 bitstream，確保現場展示萬無一失

</div>
</div>

<!--
以上就是我們的技術報告。接下來我們直接進入現場實機 Demo，依序展示光閘開球、轉盤加塞與目標球追蹤鏡頭、自動回放切換視角，以及雙人正式賽制的犯規處理。請大家看大螢幕！
-->
