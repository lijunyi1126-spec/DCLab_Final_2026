"""Generate clean, diagram-first visual architecture slides matching the user's block-diagram style."""

import os
from pptx import Presentation
from pptx.util import Inches, Pt
from pptx.dml.color import RGBColor
from pptx.enum.text import PP_ALIGN, MSO_ANCHOR
from pptx.enum.shapes import MSO_SHAPE

# Clean light-academic palette matching the user's uploaded reference diagram!
BG_LIGHT = RGBColor(0xF8, 0xFA, 0xFC)
INK = RGBColor(0x0F, 0x17, 0x2A)
MUTED = RGBColor(0x47, 0x55, 0x69)

GREEN_DARK = RGBColor(0x06, 0x5F, 0x46)
GREEN_FILL = RGBColor(0xEC, 0xFD, 0xF5)
GREEN_BOX = RGBColor(0xD1, 0xFA, 0xE5)
GREEN_BORDER = RGBColor(0x10, 0xB9, 0x81)

AMBER_DARK = RGBColor(0x92, 0x40, 0x0E)
AMBER_FILL = RGBColor(0xFF, 0xFB, 0xEB)
AMBER_BOX = RGBColor(0xFE, 0xF3, 0xC7)
AMBER_BORDER = RGBColor(0xF5, 0x9E, 0x0B)

SLATE_FILL = RGBColor(0xF1, 0xF5, 0xF9)
SLATE_BORDER = RGBColor(0x94, 0xA3, 0xB8)

RED_FILL = RGBColor(0xFE, 0xF2, 0xF2)
RED_BORDER = RGBColor(0xEF, 0x44, 0x44)
RED_DARK = RGBColor(0x99, 0x1B, 0x1B)

BLUE_FILL = RGBColor(0xEF, 0xF6, 0xFF)
BLUE_BORDER = RGBColor(0x3B, 0x82, 0xF6)
BLUE_DARK = RGBColor(0x1E, 0x40, 0xAF)

WHITE = RGBColor(0xFF, 0xFF, 0xFF)
SOFT_GREEN = RGBColor(0xD1, 0xFA, 0xE5)
FONT = "Microsoft JhengHei"
ASSETS_DIR = os.path.join(os.path.dirname(__file__), "assets")


def new_prs():
    prs = Presentation()
    prs.slide_width = Inches(13.333)
    prs.slide_height = Inches(7.5)
    return prs


def add_slide(prs, title, subtitle=None, notes=None):
    s = prs.slides.add_slide(prs.slide_layouts[6])
    fill = s.background.fill
    fill.solid()
    fill.fore_color.rgb = BG_LIGHT

    tb = s.shapes.add_textbox(Inches(0.45), Inches(0.20), Inches(12.4), Inches(0.48))
    tf = tb.text_frame
    p = tf.paragraphs[0]
    p.text = title
    p.font.name = FONT
    p.font.size = Pt(22)
    p.font.bold = True
    p.font.color.rgb = GREEN_DARK

    if subtitle:
        sb = s.shapes.add_textbox(Inches(0.45), Inches(0.64), Inches(12.4), Inches(0.32))
        p2 = sb.text_frame.paragraphs[0]
        p2.text = subtitle
        p2.font.name = FONT
        p2.font.size = Pt(12.5)
        p2.font.color.rgb = MUTED

    if notes:
        s.notes_slide.notes_text_frame.text = notes.strip()
    return s


def add_group(s, x, y, w, h, title, fill_c, border_c, title_c):
    sh = s.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(x), Inches(y), Inches(w), Inches(h))
    sh.adjustments[0] = 0.02
    sh.fill.solid()
    sh.fill.fore_color.rgb = fill_c
    sh.line.color.rgb = border_c
    sh.line.width = Pt(1.5)
    tf = sh.text_frame
    tf.word_wrap = True
    tf.vertical_anchor = MSO_ANCHOR.TOP
    tf.margin_left = Inches(0.14)
    tf.margin_top = Inches(0.10)
    p = tf.paragraphs[0]
    p.text = title
    p.font.name = FONT
    p.font.size = Pt(13.5)
    p.font.bold = True
    p.font.color.rgb = title_c
    return sh


def add_node(s, x, y, w, h, title, sub="", fill_c=WHITE, border_c=SLATE_BORDER, title_c=INK, sub_c=MUTED, t_size=12, s_size=10):
    sh = s.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(x), Inches(y), Inches(w), Inches(h))
    sh.adjustments[0] = 0.06
    sh.fill.solid()
    sh.fill.fore_color.rgb = fill_c
    sh.line.color.rgb = border_c
    sh.line.width = Pt(1.2)
    tf = sh.text_frame
    tf.word_wrap = True
    tf.vertical_anchor = MSO_ANCHOR.MIDDLE
    tf.margin_left = Inches(0.08)
    tf.margin_right = Inches(0.08)
    tf.margin_top = Inches(0.04)
    tf.margin_bottom = Inches(0.04)
    p1 = tf.paragraphs[0]
    p1.alignment = PP_ALIGN.CENTER
    p1.text = title
    p1.font.name = FONT
    p1.font.size = Pt(t_size)
    p1.font.bold = True
    p1.font.color.rgb = title_c
    if sub:
        p2 = tf.add_paragraph()
        p2.alignment = PP_ALIGN.CENTER
        p2.text = sub
        p2.font.name = FONT
        p2.font.size = Pt(s_size)
        p2.font.color.rgb = sub_c
    return sh


def add_arrow_r(s, x, y, w=0.28, color=MUTED):
    arr = s.shapes.add_shape(MSO_SHAPE.RIGHT_ARROW, Inches(x), Inches(y), Inches(w), Inches(0.16))
    arr.fill.solid()
    arr.fill.fore_color.rgb = color
    arr.line.fill.background()
    return arr


def add_arrow_d(s, x, y, h=0.22, color=MUTED):
    arr = s.shapes.add_shape(MSO_SHAPE.DOWN_ARROW, Inches(x), Inches(y), Inches(0.16), Inches(h))
    arr.fill.solid()
    arr.fill.fore_color.rgb = color
    arr.line.fill.background()
    return arr


def add_arrow_l(s, x, y, w=0.28, color=MUTED):
    arr = s.shapes.add_shape(MSO_SHAPE.LEFT_ARROW, Inches(x), Inches(y), Inches(w), Inches(0.16))
    arr.fill.solid()
    arr.fill.fore_color.rgb = color
    arr.line.fill.background()
    return arr


def add_label(s, x, y, w, h, text, size=10.5, color=MUTED, bold=False, align=PP_ALIGN.LEFT):
    tb = s.shapes.add_textbox(Inches(x), Inches(y), Inches(w), Inches(h))
    tf = tb.text_frame
    tf.word_wrap = True
    p = tf.paragraphs[0]
    p.alignment = align
    p.text = text
    p.font.name = FONT
    p.font.size = Pt(size)
    p.font.bold = bold
    p.font.color.rgb = color
    return tb


def add_table(s, x, y, w, h, headers, rows, col_widths=None, font_size=12):
    ts = s.shapes.add_table(len(rows) + 1, len(headers), Inches(x), Inches(y), Inches(w), Inches(h))
    t = ts.table
    if col_widths:
        for i, cw in enumerate(col_widths):
            t.columns[i].width = Inches(cw)
    for c, ht in enumerate(headers):
        cell = t.cell(0, c)
        cell.fill.solid()
        cell.fill.fore_color.rgb = GREEN_DARK
        cell.vertical_anchor = MSO_ANCHOR.MIDDLE
        p = cell.text_frame.paragraphs[0]
        p.text = ht
        p.font.name = FONT
        p.font.size = Pt(font_size)
        p.font.bold = True
        p.font.color.rgb = WHITE
    for r, row in enumerate(rows):
        bg = WHITE if r % 2 == 0 else SLATE_FILL
        for c, val in enumerate(row):
            cell = t.cell(r + 1, c)
            cell.fill.solid()
            cell.fill.fore_color.rgb = bg
            cell.vertical_anchor = MSO_ANCHOR.MIDDLE
            p = cell.text_frame.paragraphs[0]
            bold = val.startswith("**") and val.endswith("**")
            p.text = val.strip("*") if bold else val
            p.font.name = FONT
            p.font.size = Pt(font_size)
            p.font.bold = bold or (c == 0)
            p.font.color.rgb = GREEN_DARK if bold else INK
    return ts


def build():
    prs = new_prs()

    # =========================================================================
    # SLIDE 1: 終版系統總架構圖 (直接對照用戶的 640x480 架構圖！)
    # =========================================================================
    s1 = add_slide(
        prs,
        "三、 FPGA 斯諾克終版系統架構（1080p60 雙像素＋22 球）",
        "Nexys A7-100T · 純 RTL · 單一 MMCM (74.25 / 148.5 MHz 嚴格 1:2 同步) · 無 Framebuffer",
        notes="這張架構圖直接對照我們初版的 640x480 架構，呈現終版 1080p60 的完整資料流與時間尺度：左邊是輸入與雙人規則控制；中間是物理引擎（vblank 期間每幀 8 子步，透過 64x32 Register File 與單一雙 Bank BRAM 運作）；右邊則是無 Framebuffer 的三階段渲染管線（每幀 vblank 投影排序 → 每行 hblank 預著色寫入偶/奇 Bank → 每拍 74.25MHz 同時算 2 像素，再經雙掃描線 BRAM 跨到 148.5MHz 疊加 HUD 輸出）。",
    )

    # Left Column: Input & Game FSM
    add_node(s1, 0.40, 1.15, 2.55, 1.10, "實體控制與感測輸入", "雙通道光閘 (球速×1.5)\nPS/2 轉盤 (×2) · 雙五向鍵 (加塞/45°)", SLATE_FILL, SLATE_BORDER)
    add_arrow_d(s1, 1.60, 2.28, 0.22)
    add_node(s1, 0.40, 2.53, 2.55, 1.65, "遊戲與裁判狀態機", "瞄準(3D/俯視) → 出桿 → 滾動 → 回放\n22 球循序掃描裁判 (取代 5 棵平行樹)\n紅彩交替 · 犯規重打 · 自由球 (SW6)", SLATE_FILL, SLATE_BORDER)
    add_arrow_d(s1, 1.60, 4.21, 0.22)
    add_node(s1, 0.40, 4.46, 2.55, 0.95, "USB-UART 參數介面", "執行中即時調整摩擦 (0.16 / 0.0055)\n回傳擊球速度、角度與加塞 log", SLATE_FILL, SLATE_BORDER)
    add_node(s1, 0.40, 5.65, 2.55, 1.30, "音效 TDM 微引擎", "29 乘法排程於 1 顆 DSP (30 clks)\n16×24 DistRAM 存 5 組共鳴頻率\n序列 LFSR + 移位低通 → PDM 輸出", BLUE_FILL, BLUE_BORDER, BLUE_DARK)

    # Arrows Left <-> Middle
    add_arrow_r(s1, 2.98, 2.85, 0.26, GREEN_BORDER)
    add_label(s1, 2.92, 2.60, 0.45, 0.25, "出桿", 9.5, GREEN_DARK, True)
    add_arrow_l(s1, 2.98, 3.65, 0.26, MUTED)
    add_label(s1, 2.92, 3.40, 0.45, 0.25, "回報", 9.5, MUTED, True)

    # Middle Column: Physics Engine
    add_group(s1, 3.28, 1.10, 3.15, 4.55, "物理引擎（vblank 執行，每幀 8 子步）", GREEN_FILL, GREEN_BORDER, GREEN_DARK)
    add_node(s1, 3.45, 1.50, 2.80, 0.72, "微碼主狀態機", "出桿 → 逐顆球 → 逐對球 → 回報事件", AMBER_BOX, AMBER_BORDER, AMBER_DARK)
    add_node(s1, 3.45, 2.35, 0.88, 0.80, "CORDIC", "長度/角度\n旋轉", WHITE, GREEN_BORDER, INK, MUTED, 11, 9.5)
    add_node(s1, 4.41, 2.35, 0.88, 0.80, "乘法器", "單一 32×18\n分時共用", WHITE, GREEN_BORDER, INK, MUTED, 11, 9.5)
    add_node(s1, 5.37, 2.35, 0.88, 0.80, "加法比較", "碰撞/庫邊\n二分回溯", WHITE, GREEN_BORDER, INK, MUTED, 11, 9.5)
    add_node(s1, 3.45, 3.28, 2.80, 0.72, "64×32 Register File (11 SLICEM)", "取代 28 個獨立 FF 與 28:1 超寬 MUX", GREEN_BOX, GREEN_BORDER, GREEN_DARK)
    add_node(s1, 3.45, 4.12, 2.80, 0.65, "參數暫存器 (11 個)", "滑動/滾動摩擦、恢復係數 (可 UART 改)", WHITE, GREEN_BORDER)
    add_node(s1, 3.45, 4.88, 2.80, 0.62, "單一雙 Bank 存取控制", "Bank 0 賽局 / Bank 1 回放與模擬共用", WHITE, GREEN_BORDER)

    add_arrow_d(s1, 4.35, 5.68, 0.22, GREEN_BORDER)
    add_arrow_d(s1, 5.15, 5.68, 0.22, GREEN_BORDER)
    add_node(s1, 3.28, 5.93, 3.15, 1.02, "球狀態記憶體（單一 512×32 BRAM）", "22 顆球 × (位置, 速度, 自旋, 有效) × 2 Bank\n(取代初版 14 顆平行小記憶體，省 ~950 LUT)", SLATE_FILL, SLATE_BORDER, INK, MUTED, 11.5, 9.5)

    # Arrow Physics -> Render
    add_arrow_r(s1, 6.46, 2.15, 0.28, AMBER_BORDER)

    # Right Column: 1080p60 Dual-Pixel Render Pipeline
    add_group(s1, 6.78, 1.10, 6.15, 5.85, "1080p60 雙像素渲染管線（無 Framebuffer · 74.25 MHz 每拍產出 2 像素）", AMBER_FILL, AMBER_BORDER, AMBER_DARK)

    # VBlank
    add_label(s1, 6.92, 1.42, 2.2, 0.24, "每幀一次 (vblank)", 10.5, AMBER_DARK, True)
    add_node(s1, 6.92, 1.66, 1.85, 0.72, "攝影機姿態 & 射線", "CORDIC 求旋轉\n60Hz 全檯射線預測", GREEN_BOX, GREEN_BORDER, GREEN_DARK, MUTED, 11, 9.5)
    add_arrow_r(s1, 8.80, 1.94, 0.16, GREEN_BORDER)
    add_node(s1, 8.98, 1.66, 1.85, 0.72, "22 球投影", "透視映射 → u, v, r\n擴增位寬防 >4.1m 溢位", GREEN_BOX, GREEN_BORDER, GREEN_DARK, MUTED, 11, 9.5)
    add_arrow_r(s1, 10.86, 1.94, 0.16, GREEN_BORDER)
    add_node(s1, 11.04, 1.66, 1.75, 0.72, "深度排序 RAM", "RAM64X1D 氣泡排序\n近的優先、裁近球", GREEN_BOX, GREEN_BORDER, GREEN_DARK, MUTED, 11, 9.5)

    # HBlank
    add_label(s1, 6.92, 2.46, 2.5, 0.24, "每行一次 (hblank，140 clks 空檔)", 10.5, AMBER_DARK, True)
    add_node(s1, 6.92, 2.70, 2.85, 0.80, "球體線段預篩選 & 6× DSP 預著色", "趁 HBlank 算好球面光影 + 7 階接觸陰影\n寫入偶/奇 Ping-Pong Bank (省雙份著色器)", GREEN_BOX, GREEN_BORDER, GREEN_DARK, MUTED, 11, 9.5)
    add_node(s1, 9.90, 2.70, 2.89, 0.80, "9 平面起點與對稱查表 ROM", "四象限＋中袋折疊 (19→5.5 BRAM)\n頂燈 rom_lx×rom_ly · 木紋 · 球桿", WHITE, AMBER_BORDER, INK, MUTED, 11, 9.5)

    # Active 10-stage pipeline
    add_label(s1, 6.92, 3.60, 5.5, 0.24, "每個像素週期 (74.25 MHz 10 級 Pipeline，每拍輸出偶/奇 2 像素)", 10.5, AMBER_DARK, True)
    add_node(s1, 6.92, 3.86, 1.38, 1.05, "① 9 平面插值", "5→9 點無乘法\n37mm 高度遮擋\n解析袋口交線", AMBER_BOX, AMBER_BORDER, AMBER_DARK, MUTED, 10.5, 9)
    add_arrow_r(s1, 8.32, 4.30, 0.12, AMBER_BORDER)
    add_node(s1, 8.46, 3.86, 1.38, 1.05, "② 1× 共享背景", "偶奇共用絨布/木紋\n頂燈照明與 AO\nSRL16E 位址延遲", AMBER_BOX, AMBER_BORDER, AMBER_DARK, MUTED, 10.5, 9)
    add_arrow_r(s1, 9.86, 4.30, 0.12, AMBER_BORDER)
    add_node(s1, 10.00, 3.86, 1.38, 1.05, "③ 6×DSP 混色", "(fg-bg)*cov+bg\n0 LUT Alpha 混色\n預測線與陰影", AMBER_BOX, AMBER_BORDER, AMBER_DARK, MUTED, 10.5, 9)
    add_arrow_r(s1, 11.40, 4.30, 0.12, AMBER_BORDER)
    add_node(s1, 11.54, 3.86, 1.25, 1.05, "④ 抖動輸出", "Gamma 校正\n4×4 Bayer 抖動\n12-bit RGB", AMBER_BOX, AMBER_BORDER, AMBER_DARK, MUTED, 10.5, 9)

    # Bottom CDC + HUD + VGA
    add_arrow_d(s1, 12.10, 4.94, 0.22, AMBER_BORDER)
    add_node(s1, 6.92, 5.20, 2.80, 0.85, "雙掃描線跨時脈橋接 (CDC)", "2 條 24b×960 BRAM 乒乓緩衝\n74.25 MHz 寫入 → 148.5 MHz 讀出", WHITE, AMBER_BORDER, INK, MUTED, 11, 9.5)
    add_arrow_r(s1, 9.75, 5.55, 0.18, AMBER_BORDER)
    add_node(s1, 9.95, 5.20, 2.84, 0.85, "148.5 MHz HUD (3 級管線)", "單份邏輯疊加小地圖/比分/打點\n14 根 VGA 鎖定 IOB TRUE + SLEW FAST", WHITE, AMBER_BORDER, INK, MUTED, 11, 9.5)
    add_arrow_d(s1, 11.30, 6.08, 0.18, INK)
    add_node(s1, 9.95, 6.28, 2.84, 0.55, "VGA 螢幕 1920×1080 @ 60 Hz", "0.000% 時脈誤差 (WNS +0.448 ns)", INK, INK, WHITE, SOFT_GREEN, 11.5, 9.5)

    # =========================================================================
    # SLIDE 2: 運算架構對比 (一) — 物理引擎 Before vs After
    # =========================================================================
    s2 = add_slide(
        prs,
        "四、 運算架構突破（一）：物理引擎「從平行展開轉為 CPU 式 Datapath」",
        "球數從 13 顆升到 22 顆並支援雙 Bank 回放，物理核心 LUT 卻從 19,523 (42%) 降到 7,662 (↓60.8%)",
        notes="這張對比圖一眼就能看懂物理引擎為什麼能瘦身 61%。初版像左邊這樣，把 14 顆平行小 RAM 和 28 個獨立 32-bit 暫存器全部攤開，乘法器前面被迫接超寬的 28 選 1 和 22 選 1 多工器。優化版改成右邊這種像迷你 CPU 的 Datapath：單一 512x32 BRAM 統一管理 22 球雙 Bank 狀態，搭配僅佔 11 個 SLICEM 的 64x32 Register File，多工與工作暫存器直接從 3,173 LUT 降到 44 LUT。",
    )
    # Left: Before
    add_group(s2, 0.45, 1.15, 5.90, 5.85, "初版架構（640×480）：平行展開造成巨大 MUX 與 FF 浪費", RED_FILL, RED_BORDER, RED_DARK)
    add_node(s2, 0.85, 1.75, 5.10, 0.85, "14 顆平行球狀態小記憶體 (RAMB18)", "各欄位分散獨立存取，外圍控制與選擇邏輯耗用 ~950 LUT", WHITE, RED_BORDER)
    add_arrow_d(s2, 3.32, 2.63, 0.25, RED_BORDER)
    add_node(s2, 0.85, 2.92, 5.10, 0.95, "28 個獨立 32-bit 工作暫存器 (Discrete FFs)", "每次算兩球碰撞將 work_i / work_j 全部複製到 FF (~1,640 FFs)", WHITE, RED_BORDER)
    add_arrow_d(s2, 3.32, 3.90, 0.25, RED_BORDER)
    add_node(s2, 0.85, 4.20, 5.10, 1.00, "超寬組合邏輯多工器（28:1 + 22:1 MUX）", "把大量 32-bit 暫存器選進單一乘法器，吃掉 ~3,173 LUTs 且佈線擁塞", RED_FILL, RED_BORDER, RED_DARK)
    add_arrow_d(s2, 3.32, 5.23, 0.25, RED_BORDER)
    add_node(s2, 0.85, 5.52, 5.10, 0.70, "乘法器 & CORDIC", "總計：19,523 LUT (佔全晶片 42%) · 14 顆 BRAM", WHITE, RED_BORDER, RED_DARK)

    # Center Arrow
    add_arrow_r(s2, 6.45, 3.85, 0.42, GREEN_DARK)

    # Right: After
    add_group(s2, 6.98, 1.15, 5.90, 5.85, "終版架構（1080p60）：CPU 式微碼 Datapath + 雙 Bank 單一 BRAM", GREEN_FILL, GREEN_BORDER, GREEN_DARK)
    add_node(s2, 7.38, 1.75, 5.10, 0.95, "單一 512×32 Block RAM（僅 1 顆 RAMB18E1）", "統一 32-bit 介面管理 22 球 × (Bank 0 賽局 + Bank 1 回放/模擬)", WHITE, GREEN_BORDER, GREEN_DARK)
    add_arrow_d(s2, 9.85, 2.73, 0.25, GREEN_BORDER)
    add_node(s2, 7.38, 3.02, 5.10, 1.05, "64×32 Dual-Port Register File（僅 11 SLICEM）", "用極小分散式記憶體取代 28 個獨立 FF 與 28:1/22:1 超寬 MUX\n多工與工作暫存器從 ~3,173 LUT 驟降至 ~44 LUT！", GREEN_BOX, GREEN_BORDER, GREEN_DARK)
    add_arrow_d(s2, 9.85, 4.10, 0.25, GREEN_BORDER)
    add_node(s2, 7.38, 4.40, 5.10, 0.95, "微碼時序排程：單一 32×18 乘法器 + 共用 CORDIC", "只讀需要的欄位送進乘法器，省下 ~1,640 FFs 與大量繞線", WHITE, GREEN_BORDER)
    add_arrow_d(s2, 9.85, 5.38, 0.25, GREEN_BORDER)
    add_node(s2, 7.38, 5.66, 5.10, 0.70, "量化成果：7,662 LUT (↓ 60.8%) · 1 顆 BRAM", "同時支援完整 22 球剛體自旋物理 + 無錄影記憶體雙 Bank 回放", GREEN_DARK, GREEN_DARK, WHITE, SOFT_GREEN)

    # =========================================================================
    # SLIDE 3: 運算架構對比 (二) — 渲染管線 Before vs After (含 9 平面 + DSP 混色)
    # =========================================================================
    s3 = add_slide(
        prs,
        "五、 運算架構突破（二）：渲染管線「從 4× 暴力取樣到 9 平面混合＋預著色」",
        "像素率暴增 6.75 倍到 1080p60，渲染＋背景 LUT 卻從 17,109 (37%) 降到 4,291 (↓74.9%)、BRAM 從 19 顆降到 5.5 顆",
        notes="這張對比圖呈現渲染器的三次重大架構改版：左邊初版每個像素都要跑 4 個 bg_sample、查 19 顆 RAMB36 的袋口 ROM，在渲染端現算球面著色。右邊終版把球面光影往前提進 HBlank 預著色；背景取樣縮成 1 套偶奇共享，利用球桌四象限對稱與中袋折疊把 BRAM 從 19 顆砍到 5.5 顆，並用 9 平面插值加零乘法器解析公式修掉袋口破洞；最後再把 Alpha 混色公式塞進 6 顆 DSP48E1 做到零 LUT 混色。",
    )
    # Left: Before
    add_group(s3, 0.45, 1.15, 4.90, 5.85, "初版渲染架構（640×480）：吃掉 37% LUT", RED_FILL, RED_BORDER, RED_DARK)
    add_node(s3, 0.75, 1.70, 4.30, 1.15, "4× 平行背景取樣單元 (bg_sample)", "光 4 份取樣邏輯就吃掉 14,098 LUT (佔全晶片 31%)\n且 29 層組合路徑 (18.3 ns) 卡死無法升頻", WHITE, RED_BORDER)
    add_arrow_d(s3, 2.82, 2.88, 0.22, RED_BORDER)
    add_node(s3, 0.75, 3.13, 4.30, 1.05, "32,768 筆袋口大查表 (19 顆 RAMB36)", "6 個袋口拆 17 區硬背進 ROM\n且離散查表導致遠端袋口出現棕色咬痕破洞", WHITE, RED_BORDER)
    add_arrow_d(s3, 2.82, 4.21, 0.22, RED_BORDER)
    add_node(s3, 0.75, 4.46, 4.30, 1.05, "輸出階段現算球面光影與混色", "若升 2 px/clk 必須複製 2 套乘法與雙埠 ROM", RED_FILL, RED_BORDER, RED_DARK)
    add_node(s3, 0.75, 5.75, 4.30, 0.85, "總計：17,109 LUT · 僅 640×480 @ 40 MHz", "若直接複製為雙像素，LUT 與 BRAM 立即爆表", WHITE, RED_BORDER, RED_DARK)

    # Center Arrow
    add_arrow_r(s3, 5.45, 3.85, 0.35, GREEN_DARK)

    # Right: After
    add_group(s3, 5.90, 1.15, 6.98, 5.85, "終版雙像素渲染架構（1080p60）：減肥 74.9% + 畫質躍升", GREEN_FILL, GREEN_BORDER, GREEN_DARK)

    add_node(s3, 6.15, 1.65, 3.15, 1.25, "① HBlank 球體預著色緩衝", "讀排序 RAM (省 252 LUTRAM + 220 FF)\n6× DSP 預算出球面光影與接觸陰影\n寫入偶/奇 Ping-Pong Bank", GREEN_BOX, GREEN_BORDER, GREEN_DARK, MUTED, 11, 9.5)
    add_node(s3, 9.50, 1.65, 3.15, 1.25, "② 四象限折疊 + 9 平面混合光線", "對稱折疊：19 RAMB36 → 5.5 BRAM\n5→9 點無乘法插值算 37mm 遮擋\nZero-MUL 解析公式修掉袋口破洞", GREEN_BOX, GREEN_BORDER, GREEN_DARK, MUTED, 11, 9.5)

    add_arrow_d(s3, 7.65, 2.93, 0.22, GREEN_BORDER)
    add_arrow_d(s3, 11.00, 2.93, 0.22, GREEN_BORDER)

    add_node(s3, 6.15, 3.18, 6.50, 1.00, "③ 1× 共享低頻背景 + SRL16E 位址延遲壓縮", "偶/奇相鄰像素共用 1 份背景、頂燈照明與木紋 (省 19 RAMB36 + ~1,760 LUT)\n延遲 10-bit 查表位址而非 24-bit RGB，自動壓縮進 74 個 LUT 移位暫存器", WHITE, GREEN_BORDER, INK, MUTED, 11.5, 9.5)
    add_arrow_d(s3, 9.32, 4.21, 0.22, GREEN_BORDER)

    add_node(s3, 6.15, 4.46, 6.50, 1.05, "④ 零 LUT 原生 DSP48E1 混色器 + 4×4 Bayer 空間抖動", "將 (fg - bg) * cov_eff + (bg << 8) 與可見度旁路全部映射進 6 顆 DSP48E1 (0 LUT!)\n移除造成摩爾紋/拍頻的雜湊，以 Bayer 抖動將 8-bit 漸層平滑輸出至 4-bit VGA", AMBER_BOX, AMBER_BORDER, AMBER_DARK, MUTED, 11, 9.5)
    add_arrow_d(s3, 9.32, 5.54, 0.20, GREEN_BORDER)

    add_node(s3, 6.15, 5.77, 6.50, 0.90, "成果：4,291 LUT (↓ 74.9%) · 單線最忙僅 799 / 1100 clks", "經雙掃描線 CDC 橋接 148.5 MHz 單份 HUD，達成 1080p60 零超時、零水波紋", GREEN_DARK, GREEN_DARK, WHITE, SOFT_GREEN, 12, 10)

    # =========================================================================
    # SLIDE 4: 時脈、畫質四階段演進與除錯實測對照
    # =========================================================================
    s4 = add_slide(
        prs,
        "六、 顯示工程與畫質演進：從 1280 失敗到 1080p60 實體質感",
        "11/18 單像素 1280 失敗 → 雙像素 + 0.000% 誤差 MMCM；關閉摩爾紋/拍頻雜湊，改為 2D 聚光燈 + Bayer 抖動 + 解析交線",
        notes="這頁把顯示時脈與畫質的四個演進階段排出來。左邊兩張圖對比早期 1D 水平色帶與終版木框遮擋/袋口修復；右邊四個方塊依序講：1. 1280 單像素失敗改 74.25MHz 雙像素與 0.000% 誤差 MMCM 消除水波紋；2. 雜湊失敗改 2D 聚光燈加 Bayer 抖動；3. 遠端袋口破洞、右緣長線、>4.1m 球消失與影子白圈連環修復；4. 實測 1080p 雙視角與 799/1100 clks 零超時驗證。",
    )
    s4.shapes.add_picture(os.path.join(ASSETS_DIR, "fp_early.png"), Inches(0.45), Inches(1.10), width=Inches(4.45))
    add_label(s4, 0.45, 3.45, 4.45, 0.30, "早期版：1D 水平色帶、平面感、無接觸陰影", 11, MUTED, True, PP_ALIGN.CENTER)

    s4.shapes.add_picture(os.path.join(ASSETS_DIR, "fp_1080p.png"), Inches(0.45), Inches(3.85), width=Inches(4.45))
    add_label(s4, 0.45, 6.22, 4.45, 0.30, "終版 1080p60：2D 聚光燈 + 木紋斜角 + 接觸陰影", 11, GREEN_DARK, True, PP_ALIGN.CENTER)

    s4.shapes.add_picture(os.path.join(ASSETS_DIR, "pockets_1080p.png"), Inches(5.15), Inches(4.55), width=Inches(3.60))
    add_label(s4, 5.15, 6.48, 3.60, 0.30, "遠端袋口特寫：零破洞 + 黃銅高光", 11, GREEN_DARK, True, PP_ALIGN.CENTER)

    s4.shapes.add_picture(os.path.join(ASSETS_DIR, "top_1080p.png"), Inches(8.95), Inches(4.55), width=Inches(3.90))
    add_label(s4, 8.95, 6.48, 3.90, 0.30, "上帝俯視：無摩爾紋 + 60Hz 射線", 11, GREEN_DARK, True, PP_ALIGN.CENTER)

    add_node(s4, 5.15, 1.10, 3.75, 1.55, "1. 時脈突破：0.000% MMCM", "11/18 單像素 1280 失敗 → 74.25M 雙像素\nVCO 742.5M (×37.125÷5) 零誤差\n14 根 VGA 加 IOB TRUE 消除水波紋", BLUE_FILL, BLUE_BORDER, BLUE_DARK, INK, 12, 10)
    add_node(s4, 9.10, 1.10, 3.75, 1.55, "2. 雜湊失敗 → Bayer 空間抖動", "XOR 雜湊產生俯視摩爾紋方格\n1px 微顆粒與類比 VGA ADC 拍頻閃爍\n改為 rom_lx×rom_ly + 4×4 Bayer 抖動", AMBER_FILL, AMBER_BORDER, AMBER_DARK, INK, 12, 10)
    add_node(s4, 5.15, 2.80, 3.75, 1.55, "3. 幾何邊界 Bug 連環除錯", "遠端袋口破洞 → 解析交線公式\n右緣長線 & >4.1m 消失 → 擴充位寬\n影子重疊白圈 → 重疊處取最深黑", RED_FILL, RED_BORDER, RED_DARK, INK, 12, 10)
    add_node(s4, 9.10, 2.80, 3.75, 1.55, "4. 黃金模型與掃描線驗證", "物理 74,360 行 trace 0 誤差\n音效 48kHz 逐樣本 bit-exact\n1080p 單線最忙 799/1100 clks", GREEN_FILL, GREEN_BORDER, GREEN_DARK, INK, 12, 10)

    # =========================================================================
    # SLIDE 5: PPA 量化演進總表與耗能分析 (保留最精華的雙表)
    # =========================================================================
    s5 = add_slide(
        prs,
        "七、 PPA 量化成績單：Area、Performance 與 Power 全面躍進",
        "所有數據來自 Vivado Routed 實測報告 (xc7a100tcsg324-1) · 640×480 初版 → 1080p60 終版優化",
        notes="最後一頁用實測數據總結整體 PPA 成果：左上全晶片從 92% Slice 降到 48.57%，148.5MHz WNS 拉開 6.6 倍到 +0.448 ns；左下是各運算核心的 LUT 變化；右上則是 Power 拆解，兩顆 MMCM 併成一顆就省了 0.086W，讓 1080p60 總功耗 0.663W 甚至比 720p 的 0.678W 還低，每像素能耗大幅下降 5.7 倍！",
    )
    add_label(s5, 0.45, 1.02, 6.2, 0.30, "全晶片資源與時序演進 (Routed)", 13, GREEN_DARK, True)
    add_table(
        s5, 0.45, 1.32, 6.45, 3.25,
        ["指標 (A7-100T)", "640×480 初版", "720p 過渡", "1080p 初版", "終版優化"],
        [
            ["Slice LUTs (63.4k)", "46,010 (72.6%)", "26,530 (41.9%)", "26,558 (41.9%)", "**25,320 (39.9%)**"],
            ["Slices (15.8k)", "14,590 (92.0%)", "9,989 (63.0%)", "8,453 (53.3%)", "**7,698 (48.57%)**"],
            ["Flip-Flops (126.8k)", "24,814 (19.6%)", "19,428 (15.3%)", "15,633 (12.3%)", "**12,649 (9.98%)**"],
            ["Block RAM (135)", "23.5 (17.4%)", "35.5 (26.3%)", "81.5 (60.4%)", "**68.5 (50.74%)**"],
            ["DSP48E1 (240)", "47 (19.6%)", "68 (28.3%)", "69 (28.8%)", "**69 (28.75%)**"],
            ["WNS (clk / pix)", "+3.01ns @40M", "+0.61 / +8.04", "+0.005 / +0.068", "**+0.021 / +0.448**"],
        ],
        col_widths=[1.45, 1.25, 1.20, 1.25, 1.30],
        font_size=11,
    )

    add_label(s5, 0.45, 4.72, 6.2, 0.30, "核心運算模組 LUT 變化對比", 13, GREEN_DARK, True)
    add_table(
        s5, 0.45, 5.02, 6.45, 2.20,
        ["運算核心", "640 初版", "1080 終版", "架構關鍵"],
        [
            ["物理引擎", "19,523 (42%)", "**7,662 (30%)**", "↓60.8% (64-reg + 1 BRAM)"],
            ["渲染＋背景", "17,109 (37%)", "**4,291 (17%)**", "↓74.9% (預著色+對稱)"],
            ["裁判機", "2,012 (4%)", "**1,891 (7%)**", "5 棵比較樹收斂進迴圈"],
            ["音效微引擎", "獨立濾波", "**1,154 (4.5%)**", "1 DSP + 16×24 DistRAM"],
        ],
        col_widths=[1.35, 1.30, 1.35, 2.45],
        font_size=11,
    )

    add_label(s5, 7.15, 1.02, 5.7, 0.30, "終版 0.663 W 功耗結構（動態 0.560W + 靜態 0.102W）", 13, AMBER_DARK, True)
    add_table(
        s5, 7.15, 1.32, 5.70, 3.25,
        ["功耗組成", "功耗 (W)", "佔比", "優化貢獻"],
        [
            ["訊號繞線 (Signals)", "0.133 W", "20.1%", "消滅平行樹後 ↓ 9.5%"],
            ["內建記憶體 (BRAM)", "0.109 W", "16.4%", "對稱折疊省下 13 顆"],
            ["時脈產生器 (MMCM)", "0.104 W", "15.7%", "**2 顆併 1 顆省 0.086 W**"],
            ["邏輯單元 (Logic)", "0.099 W", "14.9%", "LUT+FF 僅佔 <15%"],
            ["乘法器 (DSP)", "0.048 W", "7.2%", "69 顆分攤定點乘加"],
            ["時脈樹 + I/O + 靜態", "0.169 W", "25.5%", "FF 減半使時脈 ↓ 19%"],
        ],
        col_widths=[1.65, 0.90, 0.75, 2.40],
        font_size=11,
    )

    add_node(
        s5, 7.15, 4.78, 5.70, 2.42,
        "P-P-A 三維度核心結論",
        "• Power：720p (0.678W) → 1080p (0.663W) 總功耗反降；每像素能耗 30.3 → 5.3 nJ/px (↓ 5.7×)，結溫僅 28.0°C。\n• Performance：148.5MHz WNS 拉開 6.6× 至 +0.448 ns；最忙掃描線 799/1100 clks。\n• Area：全晶片主要資源全部壓在 51% 以下（Slice 48.57%）。",
        GREEN_FILL, GREEN_BORDER, GREEN_DARK, INK, 13, 11.5,
    )

    out_path = os.path.join(os.path.dirname(__file__), "slides_visual_arch.pptx")
    prs.save(out_path)
    print("Saved:", out_path)


if __name__ == "__main__":
    build()
