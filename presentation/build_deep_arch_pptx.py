"""Generate deep computational architecture & PPA slides (Slide 4 onward) in native editable PPTX."""

import os
from pptx import Presentation
from pptx.util import Inches, Pt
from pptx.dml.color import RGBColor
from pptx.enum.text import PP_ALIGN, MSO_ANCHOR
from pptx.enum.shapes import MSO_SHAPE

BG_DARK = RGBColor(0x0D, 0x1F, 0x18)
CARD_BG = RGBColor(0x13, 0x2A, 0x20)
CARD_BORDER = RGBColor(0x34, 0xD3, 0x99)
HEADER_BG = RGBColor(0x1B, 0x43, 0x32)
ROW_ODD = RGBColor(0x13, 0x2C, 0x22)
ROW_EVEN = RGBColor(0x17, 0x35, 0x29)
MINT = RGBColor(0x6E, 0xE7, 0xB7)
YELLOW = RGBColor(0xFD, 0xE0, 0x47)
WHITE = RGBColor(0xFF, 0xFF, 0xFF)
SOFT_GREEN = RGBColor(0xD1, 0xFA, 0xE5)
AMBER_BG = RGBColor(0x78, 0x35, 0x0F)
AMBER_BORDER = RGBColor(0xFB, 0xBF, 0x24)
GOOD_BG = RGBColor(0x0F, 0x33, 0x25)

FONT_NAME = "Microsoft JhengHei"
ASSETS_DIR = os.path.join(os.path.dirname(__file__), "assets")


def new_prs():
    prs = Presentation()
    prs.slide_width = Inches(13.333)
    prs.slide_height = Inches(7.5)
    return prs


def add_slide(prs, title_text=None, notes_text=None):
    slide = prs.slides.add_slide(prs.slide_layouts[6])
    fill = slide.background.fill
    fill.solid()
    fill.fore_color.rgb = BG_DARK

    if title_text:
        tb = slide.shapes.add_textbox(Inches(0.55), Inches(0.28), Inches(12.2), Inches(0.55))
        tf = tb.text_frame
        tf.word_wrap = True
        p = tf.paragraphs[0]
        p.text = title_text
        p.font.name = FONT_NAME
        p.font.size = Pt(24)
        p.font.bold = True
        p.font.color.rgb = MINT

        line = slide.shapes.add_shape(
            MSO_SHAPE.RECTANGLE, Inches(0.55), Inches(0.86), Inches(12.2), Pt(2)
        )
        line.fill.solid()
        line.fill.fore_color.rgb = CARD_BORDER
        line.line.fill.background()

    if notes_text:
        slide.notes_slide.notes_text_frame.text = notes_text.strip()
    return slide


def add_card(slide, x, y, w, h, title=None, bullets=None, bg_color=CARD_BG, border_color=CARD_BORDER, font_size=14):
    shape = slide.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(x), Inches(y), Inches(w), Inches(h))
    shape.adjustments[0] = 0.03
    shape.fill.solid()
    shape.fill.fore_color.rgb = bg_color
    shape.line.color.rgb = border_color
    shape.line.width = Pt(1.2)

    tf = shape.text_frame
    tf.word_wrap = True
    tf.vertical_anchor = MSO_ANCHOR.TOP
    tf.margin_left = Inches(0.18)
    tf.margin_right = Inches(0.18)
    tf.margin_top = Inches(0.14)
    tf.margin_bottom = Inches(0.12)

    first = True
    if title:
        p = tf.paragraphs[0]
        first = False
        p.text = title
        p.font.name = FONT_NAME
        p.font.size = Pt(font_size + 3)
        p.font.bold = True
        p.font.color.rgb = YELLOW
        p.space_after = Pt(6)

    if bullets:
        for item in bullets:
            p = tf.paragraphs[0] if first else tf.add_paragraph()
            first = False
            p.space_after = Pt(5)
            if isinstance(item, tuple):
                lead, rest = item
                r1 = p.add_run()
                r1.text = "• " + lead
                r1.font.name = FONT_NAME
                r1.font.size = Pt(font_size)
                r1.font.bold = True
                r1.font.color.rgb = YELLOW
                r2 = p.add_run()
                r2.text = rest
                r2.font.name = FONT_NAME
                r2.font.size = Pt(font_size)
                r2.font.color.rgb = WHITE
            else:
                p.text = "• " + item
                p.font.name = FONT_NAME
                p.font.size = Pt(font_size)
                p.font.color.rgb = WHITE
    return shape


def add_textbox(slide, x, y, w, h, text, font_size=14, color=WHITE, bold=False, align=PP_ALIGN.LEFT):
    tb = slide.shapes.add_textbox(Inches(x), Inches(y), Inches(w), Inches(h))
    tf = tb.text_frame
    tf.word_wrap = True
    p = tf.paragraphs[0]
    p.alignment = align
    p.text = text
    p.font.name = FONT_NAME
    p.font.size = Pt(font_size)
    p.font.bold = bold
    p.font.color.rgb = color
    return tb


def add_table(slide, x, y, w, h, headers, rows, col_widths=None, font_size=13):
    n_rows = len(rows) + 1
    n_cols = len(headers)
    table_shape = slide.shapes.add_table(n_rows, n_cols, Inches(x), Inches(y), Inches(w), Inches(h))
    table = table_shape.table

    if col_widths:
        for idx, cw in enumerate(col_widths):
            table.columns[idx].width = Inches(cw)

    for c, h_text in enumerate(headers):
        cell = table.cell(0, c)
        cell.fill.solid()
        cell.fill.fore_color.rgb = HEADER_BG
        cell.vertical_anchor = MSO_ANCHOR.MIDDLE
        p = cell.text_frame.paragraphs[0]
        p.text = h_text.strip("*")
        p.font.name = FONT_NAME
        p.font.size = Pt(font_size)
        p.font.bold = True
        p.font.color.rgb = YELLOW

    for r, row in enumerate(rows):
        bg = ROW_ODD if r % 2 == 0 else ROW_EVEN
        for c, val in enumerate(row):
            cell = table.cell(r + 1, c)
            cell.fill.solid()
            cell.fill.fore_color.rgb = bg
            cell.vertical_anchor = MSO_ANCHOR.MIDDLE
            p = cell.text_frame.paragraphs[0]
            is_bold = val.startswith("**") and val.endswith("**")
            p.text = val.strip("*") if is_bold else val
            p.font.name = FONT_NAME
            p.font.size = Pt(font_size)
            p.font.bold = is_bold or (c == 0)
            p.font.color.rgb = YELLOW if is_bold else WHITE
    return table_shape


def add_banner(slide, x, y, w, h, lead, body, font_size=14):
    shape = slide.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(x), Inches(y), Inches(w), Inches(h))
    shape.adjustments[0] = 0.05
    shape.fill.solid()
    shape.fill.fore_color.rgb = GOOD_BG
    shape.line.color.rgb = CARD_BORDER
    shape.line.width = Pt(1.5)
    tf = shape.text_frame
    tf.word_wrap = True
    tf.vertical_anchor = MSO_ANCHOR.MIDDLE
    tf.margin_left = Inches(0.2)
    tf.margin_right = Inches(0.2)
    p = tf.paragraphs[0]
    r1 = p.add_run()
    r1.text = lead + " "
    r1.font.name = FONT_NAME
    r1.font.size = Pt(font_size)
    r1.font.bold = True
    r1.font.color.rgb = YELLOW
    r2 = p.add_run()
    r2.text = body
    r2.font.name = FONT_NAME
    r2.font.size = Pt(font_size)
    r2.font.color.rgb = WHITE


def add_box(slide, x, y, w, h, title, sub, fill_c, border_c):
    s = slide.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(x), Inches(y), Inches(w), Inches(h))
    s.adjustments[0] = 0.08
    s.fill.solid()
    s.fill.fore_color.rgb = fill_c
    s.line.color.rgb = border_c
    s.line.width = Pt(1.2)
    tf = s.text_frame
    tf.word_wrap = True
    tf.vertical_anchor = MSO_ANCHOR.MIDDLE
    p1 = tf.paragraphs[0]
    p1.alignment = PP_ALIGN.CENTER
    p1.text = title
    p1.font.name = FONT_NAME
    p1.font.size = Pt(13)
    p1.font.bold = True
    p1.font.color.rgb = WHITE
    if sub:
        p2 = tf.add_paragraph()
        p2.alignment = PP_ALIGN.CENTER
        p2.text = sub
        p2.font.name = FONT_NAME
        p2.font.size = Pt(11)
        p2.font.color.rgb = SOFT_GREEN
    return s


def build():
    prs = new_prs()

    # Slide 4: Compute Core & Dual-Clock Dataflow (Zero fluff)
    s4 = add_slide(
        prs,
        "三、 系統運算核心與雙時脈資料流（74.25 ↔ 148.5 MHz）",
        "這頁聚焦在運算與顯示核心的資料流。全系統由單一 MMCM 產生嚴格 1:2 同步的 74.25 MHz 與 148.5 MHz 時脈。主運算核心在 74.25 MHz 運行，渲染端採 Dual-Pixel（每拍同時產出偶、奇 2 像素），再透過兩條掃描線 BRAM 橋接到 148.5 MHz 輸出，完全避免非同步 CDC 的不確定性。",
    )
    add_card(s4, 0.55, 1.05, 8.65, 5.55, "74.25 MHz 主運算與雙像素渲染域（每拍 2 px）", bg_color=RGBColor(0x0F, 0x2A, 0x1F), border_color=CARD_BORDER, font_size=15)
    add_card(s4, 9.45, 1.05, 3.30, 5.55, "148.5 MHz 輸出域", bg_color=RGBColor(0x2E, 0x21, 0x0A), border_color=AMBER_BORDER, font_size=15)

    add_box(s4, 0.80, 1.65, 2.55, 1.40, "22 球物理微架構引擎", "64×32 Regfile + 1 顆 BRAM\n共用 1 乘法器 + CORDIC", HEADER_BG, CARD_BORDER)
    add_box(s4, 0.80, 3.25, 2.55, 1.40, "22 球循序裁判狀態機", "5 棵比較樹收斂進掃描迴圈\n雙 Bank 狀態同步控制", HEADER_BG, CARD_BORDER)
    add_box(s4, 0.80, 4.85, 2.55, 1.45, "3D 投影與 60Hz 射線", "VBlank 投影 + 氣泡排序 RAM\n共用 CORDIC (atan2/旋轉)", HEADER_BG, CARD_BORDER)

    add_box(s4, 3.60, 1.65, 2.55, 1.40, "HBlank 球體預著色器", "6× DSP48E1 預算出光影\n寫入偶/奇 Ping-Pong Bank", CARD_BG, MINT)
    add_box(s4, 3.60, 3.25, 2.55, 1.40, "9 平面混合光線背景引擎", "5→9 點插值 + 解析交線\n四象限對稱折疊 (5.5 BRAM)", CARD_BG, MINT)
    add_box(s4, 3.60, 4.85, 2.55, 1.45, "音效 TDM DSP 微引擎", "29 乘法排程於 1 顆 DSP\n16×24 DistRAM + 序列 LFSR", CARD_BG, MINT)

    add_box(s4, 6.40, 1.65, 2.55, 3.00, "10 級雙像素混色管線", "1× 共享背景 + 逐像素球/影\n6× DSP48E1 零 LUT Alpha 混色\nSRL16E 位址延遲壓縮\n4×4 Bayer 空間抖動", RGBColor(0x06, 0x5F, 0x46), MINT)
    add_box(s4, 6.40, 4.85, 2.55, 1.45, "VGA / 48kHz PDM 介面", "14-bit VGA 鎖定 IOB TRUE\n一階 Sigma-Delta DAC", RGBColor(0x06, 0x5F, 0x46), MINT)

    add_box(s4, 9.70, 1.75, 2.80, 1.45, "雙掃描線跨時脈橋接", "2 條 24b×960 BRAM 乒乓緩衝\n74.25M 寫入 → 148.5M 讀出", AMBER_BG, AMBER_BORDER)
    add_box(s4, 9.70, 3.45, 2.80, 1.45, "3 級管線 HUD 疊加", "單份邏輯運行於 148.5 MHz\n省去雙像素複製成本", AMBER_BG, AMBER_BORDER)
    add_box(s4, 9.70, 5.15, 2.80, 1.15, "1080p60 零誤差輸出", "WNS: +0.021 / +0.448 ns", RGBColor(0x45, 0x1A, 0x03), AMBER_BORDER)

    add_banner(s4, 0.55, 6.75, 12.2, 0.52, "核心設計原則：", "高頻像素輸出交給「雙像素 + 掃描線 CDC」，所有複雜運算則透過「HBlank 預處理、CPU 式 Datapath 與 TDM 微引擎」極致壓縮面積。", 13)

    # Slide 5: Sophisticated Arch 1 - Physics Microarchitecture
    s5 = add_slide(
        prs,
        "四、 運算架構突破（一）：22 球物理引擎「CPU 式 Datapath 重構」",
        "初版物理引擎吃掉 19,523 顆 LUT（42%），因為它把兩顆球的數十個 32-bit 變數全攤在獨立 FF 並接上超寬多工器，還用了 14 顆平行 BRAM。我們將它重構成類似迷你 CPU 的 Datapath：64×32 Distributed RAM 當 Register File、單一 32-bit BRAM 存雙 Bank 球局、共用 1 個乘法器與 CORDIC，光多工與暫存器就從 3,173 LUT 砍到 44 LUT！",
    )
    add_card(
        s5, 0.55, 1.10, 5.95, 4.65,
        "初版物理引擎的結構性浪費",
        [
            ("工作暫存器全面攤平：", "每次算兩球碰撞，將球 i、球 j 的 28 個 32-bit 欄位（位置/速度/角速度/參數）全部複製到獨立 FF（`work_i[224:0]`, `work_j[224:0]`）。"),
            ("超寬多工器樹：", "單一乘法器前端必須接上 **28 選 1 + 22 選 1** 的 32-bit 選擇開關，造成嚴重 LUT 膨脹與繞線擁塞。"),
            ("14 顆平行狀態記憶體：", "22 顆球的狀態拆散在 14 塊獨立小記憶體平行存取，額外耗用 ~950 LUT 控制與選擇邏輯。"),
        ],
        font_size=14,
    )
    add_card(
        s5, 6.80, 1.10, 5.95, 4.65,
        "重構為 CPU 式微碼資料路徑 (Datapath)",
        [
            ("64×32-bit Dual-Port Register File：", "用僅佔 **11 個 SLICEM** 的 Distributed RAM 取代所有 28 個工作暫存器與超寬 MUX，**~3,173 LUTs → ~44 LUTs（省 ~1,640 FFs）**。"),
            ("單一 512×32 Block RAM：", "將 14 塊記憶體整併為 **1 顆 `RAMB18E1`**，以統一位址空間同時服務 Bank 0（正式賽局）與 Bank 1（回放/模擬）。"),
            ("共用運算單元：", "Q16.16 碰撞、庫邊圓角反彈與滑動→滾動物理，全部排程進單一 `32×18` 管線乘法器與共用 CORDIC（開根號/單位向量）。"),
        ],
        font_size=14,
    )
    add_banner(s5, 0.55, 6.00, 12.2, 0.90, "量化成果：", "即使球數從少球升級為完整 22 球並支援雙 Bank 回放，物理核心仍從 19,523 LUT (42%) 大幅降至 7,662 LUT (↓ 60.8%)，狀態記憶體從 14 顆降為 1 顆！", 14)

    # Slide 6: Sophisticated Arch 2 - 9-Plane Analytical-Hybrid Ray Engine
    s6 = add_slide(
        prs,
        "五、 運算架構突破（二）：9 平面解析混合光線引擎（球檯 3D 幾何）",
        "球檯木框與膠邊高出檯面 37 mm，會有真實的立體遮擋與袋口深淺。我們沒有用昂貴的 3D 三角網格光線追蹤，而是設計了「四象限對稱折疊 ＋ 9 平面階層插值 ＋ 零乘法器解析交線」引擎，把原本 19 顆 RAMB36 的超大袋口查表壓縮到只剩 5.5 顆 BRAM！",
    )
    add_card(
        s6, 0.55, 1.10, 3.9, 4.65,
        "1. 9 平面階層插值 (Ray Marching)",
        [
            ("幾何問題：", "木框與膠邊高出綠絨布 37 mm，斜視光線會穿過上緣 `(x1, y1)` 到桌面 `(x0, y0)`。"),
            ("兩級插值管線：", "Stage 1a 先做 **5 點粗插值**，Stage 1b 展開為 **9 個高度平面 (`k = 0..8`)**，無乘法器直接用移位平均 `avg()` 算出各高度交點。"),
            ("成果：", "精準算出 0~8 階遮擋深度 (`occ`)，且將原本 29 層組合路徑對半切開，輕鬆跑上 74.25 MHz。"),
        ],
        font_size=14,
    )
    add_card(
        s6, 4.70, 1.10, 3.9, 4.65,
        "2. 零乘法器解析袋口交線",
        [
            ("痛點：", "早期離散查表在遠端袋口顎縫 (`ux=78 / uy=78`) 會漏出綠色破洞（「棕色咬痕」）。"),
            ("解析幾何公式：", "改用純**移位加減 (`shift-add`) 解析計算**光線是否精確穿越袋口顎縫平面（`den_x300, den_x47, den_x1768`），**0 顆乘法器、0 顆額外 BRAM**。"),
            ("成果：", "徹底消除遠端角袋與中袋穿幫，同時將插值與解碼 Slice 砍半。"),
        ],
        font_size=14,
    )
    add_card(
        s6, 8.85, 1.10, 3.9, 4.65,
        "3. 四象限折疊與中袋對稱",
        [
            ("原本痛點：", "6 個袋口周圍拆成 17 種區域硬背進 **32,768 筆 ROM**，吃掉 **19 顆 `RAMB36`**。"),
            ("雙重對稱折疊：", "先以球桌中心 `(1784, 889)` 做四象限折疊；再對中袋 X 軸對稱折疊，並排除純絨布象限。"),
            ("成果：", "整個 2 mm 精度袋口查表壓縮進 **16,384 筆**，BRAM 從 **19 顆 `RAMB36` → 5 顆 `RAMB36` + 1 顆 `RAMB18`**！"),
        ],
        font_size=14,
    )
    add_banner(s6, 0.55, 6.00, 12.2, 0.90, "總結：", "用「幾何對稱折疊 ＋ 解析交線公式 ＋ 移位插值」取代暴力查表，讓背景取樣模組從初版 14,098 LUT (31%) 降至僅 1,565 LUT (6%)！", 14)

    # Slide 7: Sophisticated Arch 3 - 10-Stage Dual-Pixel Pipeline
    s7 = add_slide(
        prs,
        "六、 運算架構突破（三）：10 級雙像素渲染管線與零 LUT DSP 混色",
        "升上 1080p60 雙像素時，若直接複製兩份渲染邏輯會讓面積翻倍。我們做了三個關鍵架構優化：第一，把球面光影預著色移進 HBlank；第二，偶奇像素共享低頻背景；第三，把 Alpha 混色公式塞進 6 顆 DSP48E1 的預加乘加器裡，達成 0 LUT 混色！",
    )
    add_card(
        s7, 0.55, 1.10, 3.9, 4.65,
        "1. HBlank 預著色與排序解耦",
        [
            ("Sort RAM 解耦：", "讀取投影模組的 `RAM64X1D` 排序記憶體與同步 BRAM，消除 **252 LUTRAM、220 sort FF 與雙 22:1 mux**。"),
            ("6× DSP 球面預著色：", "趁 HBlank 把 `BALL_RGB × diff + spec` 算完，將 36-bit `{valid, occ, cov8, r9, g9, b9}` 寫入偶/奇 Ping-Pong Bank，掃描時不需重複計算。"),
        ],
        font_size=14,
    )
    add_card(
        s7, 4.70, 1.10, 3.9, 4.65,
        "2. 共享低頻背景 & SRL 壓縮",
        [
            ("1× 共享背景：", "偶/奇兩相鄰像素共用單一 `bg_sample`、頂燈照明 (`rom_lx × rom_ly`) 與木紋查表，省 **19 RAMB36 + ~1,760 LUT**；球體/陰影/準線維持全 1080p 逐像素。"),
            ("SRL16E 位址延遲：", "管線延遲 **10-bit 查表位址** 而非 24-bit RGB 資料，自動打包進 LUT 移位暫存器（74 SRLs）。"),
        ],
        font_size=14,
    )
    add_card(
        s7, 8.85, 1.10, 3.9, 4.65,
        "3. 零 LUT 原生 DSP48E1 混色器",
        [
            ("數學重寫：", "將球體透明邊緣混色改寫為單一乘加式：\n`(fg - bg) * cov_eff + (bg << 8)`"),
            ("狀態旁路融合：", "當球被遮擋設 `cov_eff = 0`，全覆蓋設 `cov_eff = 256`；把可見度 MUX、旁路判斷、減法、乘法與後加法**全部映射進 6 顆 DSP48E1（0 LUT！）**。"),
        ],
        font_size=14,
    )
    add_banner(s7, 0.55, 6.00, 12.2, 0.90, "關鍵指標：", "在最密集 22 球畫面下，每條掃描線 HBlank + Active 僅需最多 799 / 1100 clks（零超時），渲染器總 LUT 從 17,109 降至 4,291 (↓ 74.9%)！", 14)

    # Slide 8: Sophisticated Arch 4 - TDM Micro-Engines
    s8 = add_slide(
        prs,
        "七、 運算架構突破（四）：TDM 分時微引擎與比較樹收斂",
        "除了物理與渲染，我們對 3D 投影、裁判機與音效也做了同等級的微架構重構：投影端共用單一 CORDIC 與乘法管線；裁判機拔除 5 棵寬比較樹；音效引擎則是把 29 次乘法與 15 個濾波狀態塞進 1 顆 DSP 與 6 個 SLICEM。",
    )
    add_card(
        s8, 0.55, 1.10, 3.9, 5.75,
        "1. 共用 CORDIC 與 60Hz 射線管線",
        [
            ("CORDIC 仲裁器共用：", "單一 CORDIC 核心分時服務「3D 視角旋轉」、「物理碰撞向量」與「`atan2` 極座標平滑自動對準」。"),
            ("60Hz 幾何射線：", "VBlank 期間對 4 條庫邊與 21 顆目標球即時做射線交點運算，共用管線乘法器不額外展開。"),
            ("關鍵路徑切級：", "在線段寬度運算前插入 1 拍暫存器，將高扇出關鍵路徑切短。"),
        ],
        font_size=14,
    )
    add_card(
        s8, 4.70, 1.10, 3.9, 5.75,
        "2. 裁判機 5 棵平行樹收斂",
        [
            ("原本結構：", "裁判模組內已有 22 球循序掃描迴圈，但外面另鋪了 **5 棵超寬平行組合邏輯樹** 同時抓 22 顆球做最大值與合法性表決。"),
            ("架構重構：", "將找最大值、最小分值、進袋合法性裁決**直接折疊進既有的 22 球循序迴圈**中逐顆累加比較。"),
            ("成效：", "拔除 5 棵寬邏輯樹，大幅改善佈線擁塞且升級至 22 球完整賽制。"),
        ],
        font_size=14,
    )
    add_card(
        s8, 8.85, 1.10, 3.9, 5.75,
        "3. 音效 TDM DSP 微引擎",
        [
            ("1 顆 DSP 跑 29 次乘法：", "48 kHz 每樣本間隔 >1,500 clks，將 5 組二階共鳴濾波與包絡/混音共 29 次乘法排程於 **30 clks**，共用 1 顆 `25×18 DSP48E1 + 45-bit 累加器`。"),
            ("16×24 DistRAM (6 SLICEMs)：", "15 個 24-bit 狀態收進一塊小 RAM（搭配 16-bit 遮罩 1-cycle reset），**省 342 顆 FF 與 29:1 MUX**。"),
            ("序列 LFSR & 移位濾波：", "閒置時脈每拍推進 1-bit（跑 32 拍）省去 32 層 XOR 樹；低通悶響/滾網僅用 `>>>2, >>>3` 零 DSP 完成。"),
        ],
        font_size=13.5,
    )

    # Slide 9: Resolution & Visual Evolution (1280 failure -> 1080p60 + 4-stage visual)
    s9 = add_slide(
        prs,
        "八、 顯示與畫質工程突破：從 1280 失敗到 1080p60 實體質感",
        "這頁展示我們在顯示與畫質上克服的真實硬體坑：11/18 單像素 1280 時序崩潰改走 74.25 MHz 雙像素；精準 0.000% MMCM + IOB TRUE 消除類比 VGA 水波紋；畫質上移除造成摩爾紋與 ADC 拍頻的絨布雜湊，改用 2D 聚光燈＋4×4 Bayer 抖動，並修掉遠端袋口破洞、右緣長線、>4.1m 球消失與影子白圈。",
    )
    s9.shapes.add_picture(os.path.join(ASSETS_DIR, "fp_early.png"), Inches(0.55), Inches(1.10), width=Inches(5.25))
    add_textbox(s9, 0.55, 3.82, 5.25, 0.35, "早期版：1D 水平色帶、平面感、無接觸陰影", 13, SOFT_GREEN, False, PP_ALIGN.CENTER)
    s9.shapes.add_picture(os.path.join(ASSETS_DIR, "rail_occ.png"), Inches(0.55), Inches(4.22), width=Inches(5.25))
    add_textbox(s9, 0.55, 6.75, 5.25, 0.35, "終版 1080p：遠端袋口解析交線 + 9 階木框遮擋", 13, SOFT_GREEN, False, PP_ALIGN.CENTER)

    add_card(
        s9, 6.05, 1.10, 6.70, 5.95,
        "顯示時脈與四階段畫質除錯突破",
        [
            ("1. 1280 失敗 → 1080p60 雙像素 + 0.000% MMCM：", "單像素 148.5MHz (6.7ns) 無法容納 29 層邏輯；改 74.25MHz 雙像素 + `VCO 742.5MHz (×37.125÷5)` 零誤差鎖相，14 根 VGA 腳位加 `IOB TRUE` 與 `SLEW FAST` 消除 ADC 水波紋。"),
            ("2. 絨布雜湊失敗 → 2D 聚光燈 + 4×4 Bayer 抖動：", "XOR 雜湊在俯視產生摩爾紋方格、1-pixel 微顆粒在 148.5MHz 類比 VGA 產生 ADC 拍頻閃爍；關閉雜湊後改以 `rom_lx × rom_ly` + Bayer 抖動把 8-bit 漸層平滑量化至 4-bit VGA。"),
            ("3. 幾何邊界連環除錯：", "修正右緣 16-bit 溢位拉成長線、>4.1m 遠台球消失、遠端袋口棕色破洞，以及前後球影子重疊白圈。"),
            ("4. 實體立體光影：", "補齊 7 階球底接觸陰影、9 階木框遮擋與 24-bit 斜面木紋。"),
        ],
        font_size=13.5,
    )

    # Slide 10: Visual Showcase
    s10 = add_slide(
        prs,
        "九、 終版 1080p60 雙視角與袋口細節實測驗證",
        "這三張是最終版 1080p60 模擬輸出實測圖，全畫面檢查 x_cnt=0、overflow=0，單線最忙僅 799 / 1100 clks。可清楚看到木紋斜角、黃銅金屬高光、無摩爾紋球桌與 7 階接觸陰影。",
    )
    s10.shapes.add_picture(os.path.join(ASSETS_DIR, "fp_1080p.png"), Inches(0.55), Inches(1.10), width=Inches(5.9))
    add_textbox(s10, 0.55, 4.48, 5.9, 0.35, "第一人稱 3D 視角：2D 聚光燈、木紋斜角與 Contact AO", 13, SOFT_GREEN, False, PP_ALIGN.CENTER)

    s10.shapes.add_picture(os.path.join(ASSETS_DIR, "top_1080p.png"), Inches(6.85), Inches(1.10), width=Inches(5.9))
    add_textbox(s10, 6.85, 4.48, 5.9, 0.35, "上帝俯視角：四象限對稱球檯、22 球與 60Hz 射線", 13, SOFT_GREEN, False, PP_ALIGN.CENTER)

    s10.shapes.add_picture(os.path.join(ASSETS_DIR, "pockets_1080p.png"), Inches(0.55), Inches(4.95), height=Inches(2.1))
    add_card(
        s10, 5.20, 4.95, 7.55, 2.1,
        "自動化模擬與黃金模型驗證指標",
        [
            ("1080p 掃描線驗證：", "最密集球堆單線 799 / 1100 clks，`x_cnt=0, overflow=0`（0 超時）。"),
            ("物理黃金模型 0 誤差：", "13 個極端碰撞場景、74,360 行 trace 與 Python 參考模型逐幀 bit-exact。"),
            ("音效 bit-exact：", "48 kHz TDM 引擎與 Python 物理模型逐樣本 100% 一致。"),
        ],
        font_size=14,
    )

    # Slide 11: PPA Quantitative Evolution Table
    s11 = add_slide(
        prs,
        "十、 PPA 量化演進總表與模組級資源拆解",
        "這張表完整呈現四個版本的 Vivado Routed 實測數據：Slice 從 92% 降到 48.57%，LUT 從 46,010 降到 25,320，FF 從 24,814 降到 12,649，148.5 MHz WNS 拉開到 +0.448 ns。右表拆解各運算核心的資源節省。",
    )
    add_textbox(s11, 0.55, 1.05, 6.4, 0.35, "全晶片資源演進（Vivado Routed 實測）", 16, YELLOW, True)
    add_table(
        s11, 0.55, 1.45, 6.55, 4.2,
        ["指標 (A7-100T)", "640×480 初版", "720p 過渡", "1080p 初版", "終版優化"],
        [
            ["LUTs (63.4k)", "46,010 (72.6%)", "26,530 (41.9%)", "26,558 (41.9%)", "**25,320 (39.94%)**"],
            ["Slices (15.8k)", "14,590 (92.0%)", "9,989 (63.0%)", "8,453 (53.3%)", "**7,698 (48.57%)**"],
            ["FF (126.8k)", "24,814 (19.6%)", "19,428 (15.3%)", "15,633 (12.3%)", "**12,649 (9.98%)**"],
            ["BRAM (135)", "23.5 (17.4%)", "35.5 (26.3%)", "81.5 (60.4%)", "**68.5 (50.74%)**"],
            ["DSP (240)", "47 (19.6%)", "68 (28.3%)", "69 (28.8%)", "**69 (28.75%)**"],
            ["WNS (clk/pix)", "+3.01ns @40M", "+0.61/+8.04", "+0.005/+0.068", "**+0.021/+0.448**"],
            ["晶片總功耗", "0.558 W", "0.678 W", "0.661 W", "**0.663 W**"],
        ],
        col_widths=[1.45, 1.3, 1.25, 1.25, 1.3],
        font_size=12,
    )

    add_textbox(s11, 7.30, 1.05, 5.45, 0.35, "核心運算模組 LUT 變化對比", 16, YELLOW, True)
    add_table(
        s11, 7.30, 1.45, 5.45, 4.2,
        ["運算核心模組", "640 初版", "1080 終版", "架構優化關鍵"],
        [
            ["物理引擎", "19,523 (42%)", "**7,662 (30%)**", "↓ 60.8% (64-reg + 1 BRAM)"],
            ["渲染＋背景", "17,109 (37%)", "**4,291 (17%)**", "↓ 74.9% (預著色+對稱)"],
            ["3D 投影單元", "2,436 (5%)", "**3,785 (15%)**", "含 60Hz 射線+極座標追蹤"],
            ["線段預處理", "2,175 (5%)", "**1,293 (5%)**", "↓ 40.6% (管線切級)"],
            ["規則裁判機", "2,012 (4%)", "**1,891 (7%)**", "5 棵比較樹收斂進迴圈"],
            ["音效微引擎", "獨立濾波", "**1,154 (4.5%)**", "1 DSP + 16×24 DistRAM"],
        ],
        col_widths=[1.35, 1.25, 1.25, 1.6],
        font_size=12,
    )
    add_banner(s11, 0.55, 5.95, 12.2, 0.95, "PPA 設計總結：", "善用 BRAM / DSP / DistRAM 與 TDM 分時共用取代平行邏輯展開，在 6.75 倍畫素率下達成更寬鬆的時序餘裕 (+0.448 ns) 與全資源 51% 以下的高餘裕。", 14)

    # Slide 12: Power & P-P-A 3D Analysis
    s12 = add_slide(
        prs,
        "十一、 耗能拆解與 P-P-A 三維度深度總結",
        "最後看 Power 與 P-P-A 三維度分析：從 720p 升到 1080p60 總功耗反而從 0.678W 降到 0.663W（因為兩顆 MMCM 併成一顆省 0.086W）；每像素能耗從 30.3 nJ 降到 5.3 nJ，能效提升 5.7 倍，結溫僅 28.0°C。",
    )
    add_textbox(s12, 0.55, 1.05, 6.2, 0.35, "終版 0.663 W 功耗結構（動態 0.560W ＋ 靜態 0.102W）", 15, YELLOW, True)
    add_table(
        s12, 0.55, 1.45, 6.35, 4.25,
        ["功耗組成", "功耗 (W)", "佔比", "架構優化貢獻"],
        [
            ["訊號繞線 (Signals)", "0.133 W", "20.1%", "消滅平行樹後 ↓ 9.5%"],
            ["內建記憶體 (BRAM)", "0.109 W", "16.4%", "對稱折疊後省下 13 顆"],
            ["時脈產生器 (MMCM)", "0.104 W", "15.7%", "**2 顆併 1 顆省 0.086 W**"],
            ["邏輯單元 (Slice Logic)", "0.099 W", "14.9%", "LUT+FF 僅佔不到 15%"],
            ["乘法器 (DSP)", "0.048 W", "7.2%", "69 顆分攤定點數乘加"],
            ["時脈樹 (Clocks) + I/O", "0.067 W", "10.1%", "FF 減半使時脈功耗 ↓ 19%"],
            ["靜態功耗 (Static)", "0.102 W", "15.4%", "晶片基礎漏電 (結溫 28°C)"],
        ],
        col_widths=[1.85, 1.0, 0.85, 2.65],
        font_size=12,
    )
    add_card(
        s12, 7.15, 1.05, 5.6, 4.65,
        "P-P-A 三維度亮點總結",
        [
            ("Power (每像素能耗 ↓ 5.7×)：", "640×480 @ 0.558W ≈ 30.3 nJ/px；1080p60 @ 0.663W ≈ 5.3 nJ/px；720p→1080p 總功耗反降 0.015W，結溫僅 28.0°C (免風扇)。"),
            ("Performance (餘裕拉開 6.6×)：", "148.5 MHz WNS 從 +0.068 ns 拉開至 +0.448 ns；單線最忙僅 799/1100 clks (72.6% 負載)。"),
            ("Area (全資源壓在 51% 以下)：", "Slice 92% → 48.57%、LUT 72.6% → 39.94%、BRAM 60.4% → 50.74%，保留極佳擴充餘裕。"),
        ],
        font_size=14,
    )
    add_banner(s12, 0.55, 5.95, 12.2, 0.95, "架構核心結論：", "好的硬體架構不是用資源換效能，而是透過「CPU 式 Datapath、9 平面混合光線、DSP 融合混色與 TDM 微引擎」，同時達成更高畫質、更低單位能耗與更小面積。", 14)

    out_path = os.path.join(os.path.dirname(__file__), "slides_deep_arch.pptx")
    prs.save(out_path)
    print("Saved:", out_path)


if __name__ == "__main__":
    build()
