"""Generate a 100% native, fully editable PowerPoint (.pptx) presentation."""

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
BLUE_BG = RGBColor(0x1E, 0x3A, 0x5F)
BLUE_BORDER = RGBColor(0x60, 0xA5, 0xFA)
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
    bg = slide.background
    fill = bg.fill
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
            p.space_after = Pt(4)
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
        p.text = h_text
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

    # Slide 1: Cover
    s1 = add_slide(
        prs,
        notes_text="各位助教、同學大家好。我們這組做的是跑在 Nexys A7-100T 上的 1080p60 雙人斯諾克實感機台。今天報告的主軸是「FPGA PPA 優化的架構演進分享」：在無外部記憶體、無 CPU 軟核的條件下，我們如何透過架構重構，讓畫面像素率提升 6.75 倍到 1080p60、每像素能耗降低 5.7 倍，同時把原本 92% 快塞爆的 Slice 壓低到 48.6%。",
    )
    badge = s1.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE, Inches(0.8), Inches(1.1), Inches(3.6), Inches(0.45))
    badge.adjustments[0] = 0.5
    badge.fill.solid()
    badge.fill.fore_color.rgb = HEADER_BG
    badge.line.color.rgb = CARD_BORDER
    p = badge.text_frame.paragraphs[0]
    p.alignment = PP_ALIGN.CENTER
    p.text = "NTUEE DCLab 2026 Final Project"
    p.font.name = FONT_NAME
    p.font.size = Pt(14)
    p.font.bold = True
    p.font.color.rgb = MINT

    add_textbox(s1, 0.8, 1.8, 11.7, 0.9, "FPGA 1080p60 雙人斯諾克實感機台", 38, MINT, True)
    add_textbox(s1, 0.8, 2.7, 11.7, 0.6, "PPA 優化架構分享：如何讓畫素 6.75×、能耗效率 5.7×，面積卻從 92% 降到 48.6%", 21, YELLOW, True)
    add_card(
        s1, 0.8, 3.7, 11.7, 2.7,
        bullets=[
            ("報告主軸 (PPA 架構演進)：", "Performance (1080p60 + 0.448ns 餘裕) · Power (每像素能耗 ↓5.7×) · Area (Slice 92% → 48.6%)"),
            ("硬體平台與規格：", "Nexys A7-100T + 紅外線光閘 + 轉盤 + 雙五向鍵 · 完整 22 球（15 紅）雙人賽制＋無限回放"),
            ("核心設計哲學：", "無外部記憶體、無 CPU 軟核，全系統以純數位邏輯與晶片內建 BRAM/DSP 實現"),
            ("報告流程：", "系統架構拆解 → 畫質與解析度突破 → PPA 深度優化與耗能分析 → 驗證與實機 Demo"),
        ],
        font_size=15,
    )

    # Slide 2: Motivation & Summary
    s2 = add_slide(
        prs,
        "一、 專案目標與核心成果：為什麼做這台機台？",
        "我們把傳統電腦桌球改成「實體推球過光閘＋轉盤瞄準」的體感機台；同時挑戰純硬體無 Framebuffer 畫出 1080p60。最反直覺的是右表：畫素量暴增 6.75 倍、球數升至 22 球，但透過架構重構，Slice 使用率反而從 92% 降到 48.57%。",
    )
    add_card(
        s2, 0.55, 1.1, 6.0, 5.8,
        "我們解決了什麼問題？",
        [
            ("真實體感輸入取代鍵盤滑鼠：", "用實體球桿推真球通過雙通道光閘測出真實初速；轉動實體轉盤控制瞄準、五向鍵控制加塞打點。"),
            ("純 FPGA 挑戰 1080p60 無 Framebuffer：", "Nexys A7 僅約 600 KB 內建記憶體，連一張 1080p 畫面 (6.2 MB) 都存不下，必須靠 On-the-fly 掃描線即時管線，每像素僅 6.7 ns。"),
            ("完整 22 球物理與雙人賽制：", "支援推/拉/側塞自旋、袋口圓角反彈、犯規重打、自由球與每桿自動回放。"),
        ],
        font_size=15,
    )
    add_textbox(s2, 6.8, 1.1, 5.9, 0.4, "逆勢優化的最終成績單", 18, YELLOW, True)
    add_table(
        s2, 6.8, 1.55, 5.95, 4.9,
        ["指標", "640×480 初版", "1080p60 終版", "變化"],
        [
            ["畫面解析度", "640×480", "**1920×1080@60**", "**畫素 6.75×**"],
            ["場上球數", "少球初版", "**完整 22 球**", "**規則完整**"],
            ["Slice 使用率", "14,590 (92.0%)", "**7,698 (48.57%)**", "**↓ 47.2%**"],
            ["LUT 邏輯單元", "46,010 (72.6%)", "**25,320 (39.94%)**", "**↓ 45.0%**"],
            ["暫存器 (FF)", "24,814 (19.6%)", "**12,649 (9.98%)**", "**↓ 49.0%**"],
            ["時序餘裕 (WNS)", "40 MHz 單時脈", "**74.25/148.5M 全過**", "**0 違規**"],
        ],
        col_widths=[1.6, 1.55, 1.6, 1.2],
        font_size=13,
    )

    # Slide 3: System Architecture (Editable Native Shapes)
    s3 = add_slide(
        prs,
        "二、 系統硬體總架構：三大時脈與功能分區",
        "系統分成三個區塊：左邊是實體感測與控制輸入；中間是 74.25 MHz 核心運算區，包含物理、裁判、3D 投影與雙像素渲染管線；右邊是 148.5 MHz 輸出區，由同一顆 MMCM 產生嚴格 1:2 同步雙時脈，透過雙掃描線 BRAM 橋接輸出。",
    )
    # Zone backgrounds
    add_card(s3, 0.55, 1.05, 3.1, 5.65, "1. 實體感測與控制輸入", bg_color=RGBColor(0x0F, 0x23, 0x38), border_color=BLUE_BORDER, font_size=14)
    add_card(s3, 3.85, 1.05, 5.7, 5.65, "2. 74.25 MHz 運算與雙像素渲染核心", bg_color=RGBColor(0x0F, 0x2A, 0x1F), border_color=CARD_BORDER, font_size=14)
    add_card(s3, 9.75, 1.05, 3.0, 5.65, "3. 148.5 MHz 輸出域", bg_color=RGBColor(0x2E, 0x21, 0x0A), border_color=AMBER_BORDER, font_size=14)

    add_box(s3, 0.72, 1.75, 2.75, 0.95, "雙通道紅外線光閘", "遮斷時間差 → 球速×1.5", BLUE_BG, BLUE_BORDER)
    add_box(s3, 0.72, 2.90, 2.75, 0.95, "PS/2 光學轉盤", "按住離合累積角度 (×2)", BLUE_BG, BLUE_BORDER)
    add_box(s3, 0.72, 4.05, 2.75, 0.95, "兩組五向鍵控制盒", "加塞 / 45° / 犯規裁決", BLUE_BG, BLUE_BORDER)
    add_box(s3, 0.72, 5.20, 2.75, 0.95, "USB-UART PC 介面", "即時熱調摩擦 / 紀錄回傳", BLUE_BG, BLUE_BORDER)

    add_box(s3, 4.05, 1.75, 2.55, 1.35, "22 球剛體物理引擎", "定點數碰撞 / 摩擦自旋\n雙 Bank 支援無記憶體回放", HEADER_BG, CARD_BORDER)
    add_box(s3, 4.05, 3.30, 2.55, 1.35, "斯諾克裁判與流程控制", "進袋 / 犯規 / 自由球\n依序掃描 22 球裁決", HEADER_BG, CARD_BORDER)
    add_box(s3, 4.05, 4.85, 2.55, 1.50, "3D 投影與自動運鏡", "3D/俯視雙視角 · 60Hz射線\n共用 CORDIC 與除法器", HEADER_BG, CARD_BORDER)

    add_box(s3, 6.80, 1.75, 2.55, 1.40, "掃描線球體預處理緩衝", "趁 HBlank 篩選該行球體\n預著色寫入偶/奇 Bank", CARD_BG, MINT)
    add_box(s3, 6.80, 3.35, 2.55, 1.55, "雙像素即時混色器", "每拍產出 2 像素 (偶/奇)\n共享背景 + 逐像素球/陰影", CARD_BG, MINT)
    add_box(s3, 6.80, 5.10, 2.55, 1.25, "物理共鳴音效合成器", "15 組濾波器分時共用\n→ PWM 音訊輸出", CARD_BG, MINT)

    add_box(s3, 9.95, 1.90, 2.60, 1.35, "雙掃描線跨時脈橋接", "2 條 24b×960 BRAM\n74.25M 寫 → 148.5M 讀", AMBER_BG, AMBER_BORDER)
    add_box(s3, 9.95, 3.55, 2.60, 1.35, "3 級管線 HUD 疊加", "比分 / 小地圖 / 桿點\n單份邏輯省雙倍面積", AMBER_BG, AMBER_BORDER)
    add_box(s3, 9.95, 5.20, 2.60, 1.05, "1080p60 VGA ＋ 音訊", "Dell P2319H 零誤差輸出", RGBColor(0x45, 0x1A, 0x03), AMBER_BORDER)

    add_banner(s3, 0.55, 6.80, 12.2, 0.45, "時脈架構：", "單一鎖相迴路 (MMCM, VCO 742.5 MHz) 產生嚴格 1:2 同步雙時脈，完全避免非同步 CDC 的不確定延遲。", 13)

    # Slide 4: Render Pipeline Details
    s4 = add_slide(
        prs,
        "三、 系統架構細節（一）：無 Framebuffer 怎麼畫出 1080p60？",
        "沒有外部記憶體怎麼畫出 1080p60？我們把渲染拆成三個時間尺度：VBlank 做 3D 投影與 60Hz 射線；HBlank 提前篩選下一條線的球體並算好光影；Active 掃描時每拍同時吐出偶奇兩個像素，依深度疊合輸出。",
    )
    add_card(
        s4, 0.55, 1.15, 3.9, 4.6,
        "階段 A：每幀消隱期 (VBlank)",
        [
            ("3D 透視投影：", "依目前攝影機位置（3D 或俯視），將 22 顆球投影到螢幕座標 (u, v, 半徑, 深度)。"),
            ("60 Hz 幾何射線：", "即時計算白球撞向 4 條庫邊與 21 顆目標球的預測瞄準線段。"),
            ("邊界計算：", "算出 6 個球袋與 4 條木框在螢幕上的投影邊界。"),
        ],
        font_size=14,
    )
    add_card(
        s4, 4.70, 1.15, 3.9, 4.6,
        "階段 B：每線消隱期 (HBlank)",
        [
            ("掃描線預篩選：", "每行共有 1100 個時脈（畫面外有 140 個空檔），提前篩選出「會出現在下一條線上的球」。"),
            ("球面預著色：", "先算好球面立體光影與顏色，依水平座標拆成偶數與奇數像素。"),
            ("雙緩衝寫入：", "存入線緩衝 Bank A / Bank B，將運算與輸出解耦。"),
        ],
        font_size=14,
    )
    add_card(
        s4, 8.85, 1.15, 3.9, 4.6,
        "階段 C：畫素輸出期 (Active)",
        [
            ("雙像素同步輸出：", "每拍 (74.25 MHz) 同時輸出偶、奇 2 個像素。"),
            ("背景材質與燈光：", "判定綠絨布 / 木框 / 袋口 / 地面陰影並套用聚光燈衰減。"),
            ("深度優先序疊合：", "背景 → 7 階球底陰影 → 球體 → 預測線 → 球桿 → 9 階木框遮擋 → 4×4 抖動，寫入橋接 BRAM。"),
        ],
        font_size=14,
    )
    add_banner(s4, 0.55, 6.0, 12.2, 0.9, "關鍵優勢：", "整套渲染只需 2 條掃描線 BRAM（不到 1% 整張畫面大小），且將複雜的球面著色移到 HBlank 預先計算，大幅降低畫素輸出階段的邏輯深度。", 15)

    # Slide 5: Physics & Rules Details
    s5 = add_slide(
        prs,
        "四、 系統架構細節（二）：22 球物理引擎與雙人規則",
        "物理引擎全部用 Q16.16 定點數實作，包含法向/切向碰撞、滑動轉滾動的自旋桿法，以及袋口圓角反彈。搭配雙 Bank 狀態記憶支援無錄影記憶體回放；右邊則是完整雙人斯諾克裁判機。",
    )
    add_card(
        s5, 0.55, 1.15, 6.0, 5.75,
        "定點數剛體物理引擎",
        [
            ("Q16.16 定點數步進：", "不依賴浮點運算 IP，每次擊球以高頻物理步進精準重現斯諾克物理。"),
            ("球與球彈性碰撞：", "拆解法向（速度交換）與切向（摩擦與側塞效應）。"),
            ("滾動與滑動分離：", "母球剛出桿時處於滑動狀態，依滑動摩擦衰減自旋並轉為純滾動，實現推桿、拉桿與左/右塞。"),
            ("庫邊與袋口圓角：", "含袋口圓角反彈，角度不對會彈出袋口。"),
            ("雙 Bank 狀態記憶：", "維護兩份 22 球狀態——一份跑比賽，一份存擊球前快照，實現無錄影記憶體回放。"),
        ],
        font_size=14,
    )
    add_card(
        s5, 6.80, 1.15, 5.95, 5.75,
        "雙人斯諾克規則狀態機",
        [
            ("完整賽制切換：", "支援「練習模式」與「雙人正式賽 (SW6)」。"),
            ("22 球循序掃描裁判：", "1) 追蹤母球第一撞擊球種；2) 判定進袋得分並自動復位彩球；3) 判定犯規（母球進袋、未擊中、打錯球）並扣 4–7 分。"),
            ("互動式犯規處置：", "犯規後對手可選自行接手，或要求犯規方重打 (OK PLAY DOWN AGAIN)。"),
            ("自由球與母球在手：", "支援自由球 (FREE) 指定彩球，以及五向鍵 200 mm/s 擺球。"),
        ],
        font_size=14,
    )

    # Slide 6: Breakthrough 1 - Resolution & Clock
    s6 = add_slide(
        prs,
        "五、 突破故事（一）：1280 失敗 → 1080p60 雙像素＋零誤差時脈",
        "11 月中我們嘗試直接把單像素系統拉到 1280 解析度失敗，因為當時渲染有 29 層邏輯，跑不到 100 多 MHz；且類比 VGA 出現水波紋。後來改採 74.25 MHz 雙像素管線加上 0.000% 誤差 MMCM 一次根治。",
    )
    add_card(
        s6, 0.55, 1.15, 5.95, 4.5,
        "遭遇的失敗與瓶頸",
        [
            ("11/18 升 1280 解析度失敗：", "原本「1 時脈算 1 像素」，但渲染管線長達 29 層組合邏輯 (18.3 ns)。1280/1080p 需 108–148.5 MHz，硬拉頻率導致時序崩潰、畫面破圖。"),
            ("類比 VGA 滾動水波紋：", "早期除頻比例不精確，產生微小時脈誤差，與 Dell P2319H 內部 ADC 取樣相位拍頻，出現滾動橫紋。"),
            ("球堆密集區掃描線超時：", "1080p 每行僅 1100 拍，鏡頭靠近球堆時舊版算一行超過 1100 拍，畫面中段連續漏線破損。"),
        ],
        font_size=14,
    )
    add_card(
        s6, 6.80, 1.15, 5.95, 4.5,
        "我們的架構突破",
        [
            ("改為 74.25 MHz 雙像素管線：", "核心維持較寬鬆的 74.25 MHz (13.4 ns)，每拍同時產出偶、奇 2 個像素，再用雙掃描線 BRAM 橋接到 148.5 MHz 輸出。"),
            ("關鍵路徑對半切：", "將 29 層組合路徑拆級加暫存器，輕鬆過關。"),
            ("0.000% 誤差 MMCM ＋ IOB 鎖定：", "VCO 742.5 MHz (×37.125÷5) 產生精準 148.5 MHz，14 根 VGA 腳位加 IOB TRUE 與 SLEW FAST，徹底消除水波紋。"),
        ],
        font_size=14,
    )
    add_banner(s6, 0.55, 5.95, 12.2, 0.95, "實測驗證：", "在最密集球堆畫面下，舊版 1080p 單線超過 1100 clk 導致 33 條掃描線超時撕裂；優化後單線最忙僅需 799 / 1100 clks，達成 0 超時、0 水波紋。", 15)

    # Slide 7: Breakthrough 2 - Visual Evolution
    s7 = add_slide(
        prs,
        "六、 突破故事（二）：畫質的四階段演進與除錯（圖文對照）",
        "畫質經歷四個階段演進：早期 1D 背景有水平色帶；加了 XOR 雜訊想模擬絨布卻在俯視角出現摩爾紋方格；升上 1080p 又遇到袋口破洞、右緣長線、遠台球消失與影子白圈。我們逐一用技術突破修掉這些問題。",
    )
    s7.shapes.add_picture(os.path.join(ASSETS_DIR, "fp_early.png"), Inches(0.55), Inches(1.10), width=Inches(5.3))
    add_textbox(s7, 0.55, 3.85, 5.3, 0.35, "早期版本：1D 背景水平色帶、平面感重、無接觸陰影", 13, SOFT_GREEN, False, PP_ALIGN.CENTER)
    s7.shapes.add_picture(os.path.join(ASSETS_DIR, "rail_occ.png"), Inches(0.55), Inches(4.25), width=Inches(5.3))
    add_textbox(s7, 0.55, 6.80, 5.3, 0.35, "修復遠端邊界溢位與 9 階木框遮擋貼邊球實測圖", 13, SOFT_GREEN, False, PP_ALIGN.CENTER)

    add_card(
        s7, 6.10, 1.10, 6.65, 5.95,
        "四個階段的嘗試、失敗與突破",
        [
            ("階段一（色帶問題）：", "1D 背景在 4-bit VGA 出現明顯水平色帶、球面赤道藍綠色階 → 改為 2D 聚光燈＋ 4×4 Bayer 空間抖動，消除肉眼色帶。"),
            ("階段二（材質嘗試失敗）：", "加入 XOR 雜訊模擬絨布，俯視角竟產生摩爾紋方格 → 改為距離衰減的 1 mm 羊毛絨微紋理，近看有質感、遠看零干涉。"),
            ("階段三（幾何邊界 Bug 連環修）：", "遠端袋口棕色破洞 → 改用解析幾何交線公式；右緣拉成長線與 >4.1m 遠台球消失 → 擴增投影位寬；影子重疊白圈 → 重疊區一律取最深黑。"),
            ("階段四（立體光影完成）：", "加入 7 階球底接觸陰影、9 階木框遮擋與 24-bit 斜面木紋＋黃銅高光。"),
        ],
        font_size=14,
    )

    # Slide 8: 1080p60 Visual Showcase
    s8 = add_slide(
        prs,
        "七、 突破故事（二延續）：終版 1080p60 雙視角與細節展示",
        "這三張是最終版 1080p60 實測模擬輸出圖：左上第一人稱 3D 視角、右上上帝俯視角、下方是遠端袋口特寫。木紋斜角、黃銅高光、球底接觸陰影與右上角小地圖都非常清晰。",
    )
    s8.shapes.add_picture(os.path.join(ASSETS_DIR, "fp_1080p.png"), Inches(0.55), Inches(1.10), width=Inches(5.9))
    add_textbox(s8, 0.55, 4.48, 5.9, 0.35, "終版第一人稱 3D 視角：2D 聚光燈、木紋斜角與立體球影", 13, SOFT_GREEN, False, PP_ALIGN.CENTER)

    s8.shapes.add_picture(os.path.join(ASSETS_DIR, "top_1080p.png"), Inches(6.85), Inches(1.10), width=Inches(5.9))
    add_textbox(s8, 6.85, 4.48, 5.9, 0.35, "終版上帝俯視角：無摩爾紋絨布、22 球與 60Hz 預測線", 13, SOFT_GREEN, False, PP_ALIGN.CENTER)

    s8.shapes.add_picture(os.path.join(ASSETS_DIR, "pockets_1080p.png"), Inches(0.55), Inches(4.95), height=Inches(2.1))
    add_card(
        s8, 5.20, 4.95, 7.55, 2.1,
        "細節驗證亮點（左圖為遠端袋口特寫）",
        [
            ("遠端角袋與中袋：", "無棕色咬痕穿幫破洞，具黃銅邊框方向性金屬高光。"),
            ("1080p HUD 疊加：", "右上角即時 22 球小地圖＋左下角球桿加塞打點位置指示。"),
            ("模擬檢查指標：", "全畫面 x_cnt=0, overflow=0，無任何掃描線超時。"),
        ],
        font_size=14,
    )

    # Slide 9: PPA Renderer
    s9 = add_slide(
        prs,
        "八、 突破故事（三）：PPA 架構大瘦身 — 渲染器如何減肥 75%？",
        "為什麼畫素變 6.75 倍，渲染器邏輯反而從 17,109 降到 4,291 LUT？靠三招：第一，4 路背景取樣整併成 1 路共享低頻背景；第二，球面光影乘法往前提進 HBlank 預著色；第三，球檯四象限對稱折疊，BRAM 從 19 顆砍到 5.5 顆。",
    )
    add_card(
        s9, 0.55, 1.20, 3.9, 5.6,
        "1. 從 4 路取樣變 1 路共享",
        [
            ("初版痛點：", "640×480 版放了 4 套背景取樣單元，吃掉全晶片 31% LUT (14,098)。"),
            ("架構突破：", "整併為單路取樣，且偶/奇相鄰像素共用低頻背景、燈光與木紋（省 19 BRAM + 1,760 LUT）。"),
            ("品質不打折：", "球體邊緣、陰影、準線與 HUD 仍維持全 1080p 逐像素精度。"),
        ],
        font_size=14,
    )
    add_card(
        s9, 4.70, 1.20, 3.9, 5.6,
        "2. 球面著色往前提一級",
        [
            ("原本痛點：", "若在雙像素輸出階段做球面查表與乘法，必須複製 2 套著色器與雙埠記憶體。"),
            ("架構突破：", "把球體著色查表與光影乘法提前 1× 放進 HBlank 預處理階段，算好 {覆蓋率, R, G, B} 再寫入雙緩衝 Bank。"),
            ("結果：", "掃描輸出時只做單純混色，拔除雙份乘法器。"),
        ],
        font_size=14,
    )
    add_card(
        s9, 8.85, 1.20, 3.9, 5.6,
        "3. 球檯四象限對稱折疊",
        [
            ("原本痛點：", "6 個袋口周圍拆成 17 種區域硬背進 32,768 筆 ROM，吃掉 19 顆大型 BRAM。"),
            ("架構突破：", "利用球檯上下、左右完全對稱的特性，透過座標折疊與幾何公式動態映射，只存一份基礎形狀。"),
            ("結果：", "背景取樣所需 BRAM 從 19 顆驟降為 5.5 顆！"),
        ],
        font_size=14,
    )

    # Slide 10: PPA Physics/Referee/SFX
    s10 = add_slide(
        prs,
        "九、 突破故事（四）：物理、裁判與音效的面積優化哲學",
        "另一半面積節省來自物理、裁判與音效：物理引擎改成像迷你 CPU 的 64 格 Register File 配單一 BRAM；裁判機把外面 5 棵平行比較樹收進原本的 22 球迴圈；音效 15 組濾波器收進小塊分散式記憶體分時輪詢。",
    )
    add_card(
        s10, 0.55, 1.20, 3.9, 5.6,
        "1. 物理引擎「CPU 化」",
        [
            ("原本浪費：", "每次碰撞把兩球數十個 32-bit 變數全攤在獨立暫存器 (FF)，乘法器前接超寬 28 選 1 多工器；球狀態拆成 14 塊小記憶體。"),
            ("架構重構：", "改為像迷你 CPU 的 64 格高速 Register File，需要哪個欄位才讀取送進乘法器；球狀態整併成單一 BRAM。"),
            ("成效：", "LUT 19,523 → 7,662 (↓ 61%)，FF 直接砍半！"),
        ],
        font_size=14,
    )
    add_card(
        s10, 4.70, 1.20, 3.9, 5.6,
        "2. 裁判機「迴圈收斂」",
        [
            ("原本浪費：", "模組內本來就有依序掃描 22 顆球的迴圈，但外面又額外鋪了 5 棵超寬平行比較樹，同時抓 22 顆球表決與找最大值。"),
            ("架構重構：", "把找最大值、合法性判定與裁決全部塞進原本就在跑的 22 球循序迴圈裡逐顆累加比較，拔除外部 5 棵邏輯樹。"),
            ("成效：", "大幅降低佈線擁塞與組合邏輯延遲。"),
        ],
        font_size=14,
    )
    add_card(
        s10, 8.85, 1.20, 3.9, 5.6,
        "3. 音效與延遲鏈「記憶體化」",
        [
            ("原本浪費：", "音效用了 15 組獨立濾波器暫存器；渲染管線用大量 FF 延遲 24-bit 顏色資料。"),
            ("架構重構：", "音訊取樣率遠低於 74.25 MHz，將 15 組濾波器收進 16×24 分散式記憶體輪流更新；管線改延遲 10-bit 查表位址並自動壓進 SRL。"),
            ("成效：", "大幅壓縮 FF 與 MUX 面積。"),
        ],
        font_size=14,
    )

    # Slide 11: PPA Summary Table
    s11 = add_slide(
        prs,
        "十、 PPA 量化演進總表與模組級拆解",
        "這張總表完整呈現從初版 92% Slice 到終版 48.57% Slice 的演進，148.5 MHz 時序餘裕也拉開到 +0.448 ns。右表顯示省下來的資源投資在 60Hz 射線預測、自動運鏡與雙人完整賽制上。",
    )
    add_textbox(s11, 0.55, 1.05, 6.4, 0.35, "全晶片資源演進（Vivado Routed 實測）", 16, YELLOW, True)
    add_table(
        s11, 0.55, 1.45, 6.55, 4.2,
        ["指標 (A7-100T)", "640×480 初版", "720p 過渡", "1080p 初版", "**終版優化**"],
        [
            ["LUTs (63.4k)", "46,010 (72.6%)", "26,530 (41.9%)", "26,558 (41.9%)", "**25,320 (39.9%)**"],
            ["Slices (15.8k)", "14,590 (92.0%)", "9,989 (63.0%)", "8,453 (53.3%)", "**7,698 (48.57%)**"],
            ["FF (126.8k)", "24,814 (19.6%)", "19,428 (15.3%)", "15,633 (12.3%)", "**12,649 (9.98%)**"],
            ["BRAM (135)", "23.5 (17.4%)", "35.5 (26.3%)", "81.5 (60.4%)", "**68.5 (50.7%)**"],
            ["DSP (240)", "47 (19.6%)", "68 (28.3%)", "69 (28.8%)", "**69 (28.75%)**"],
            ["WNS (clk/pix)", "+3.01ns @40M", "+0.61/+8.04", "+0.005/+0.068", "**+0.021/+0.448**"],
            ["晶片總功耗", "0.558 W", "0.678 W", "0.661 W", "**0.663 W**"],
        ],
        col_widths=[1.45, 1.3, 1.25, 1.25, 1.3],
        font_size=12,
    )

    add_textbox(s11, 7.30, 1.05, 5.45, 0.35, "主要模組 LUT 變化對比", 16, YELLOW, True)
    add_table(
        s11, 7.30, 1.45, 5.45, 4.2,
        ["功能模組", "640 初版", "1080 終版", "變化原因"],
        [
            ["物理引擎", "19,523 (42%)", "**7,662 (30%)**", "↓ 60.8% (Regfile)"],
            ["渲染＋背景", "17,109 (37%)", "**4,291 (17%)**", "↓ 74.9% (共享+對稱)"],
            ["3D 投影單元", "2,436 (5%)", "**3,785 (15%)**", "新增 60Hz 射線+運鏡"],
            ["線段預處理", "2,175 (5%)", "**1,293 (5%)**", "↓ 40.6% (精簡管線)"],
            ["規則裁判機", "2,012 (4%)", "**1,891 (7%)**", "升級 22 球反更省"],
            ["介面/HUD/音效", "~2,755 (6%)", "**~6,398 (25%)**", "雙人控制與共鳴音效"],
        ],
        col_widths=[1.35, 1.25, 1.25, 1.6],
        font_size=12,
    )
    add_banner(s11, 0.55, 5.95, 12.2, 0.95, "PPA 設計總結：", "善用 BRAM/DSP 換取大量 LUT/FF，並用分時共用與 HBlank 預處理取代平行展開，在 6.75 倍畫素率下達成 +0.448 ns 餘裕與僅 +0.1 W 功耗代價。", 14)

    # Slide 12: Power & Energy Efficiency (PPA 3D Analysis)
    s11b = add_slide(
        prs,
        "十一、 耗能拆解與 P-P-A 三維度深度分析",
        "從 Vivado 功耗報告來看，我們從 720p 升到 1080p60，總功耗反而從 0.678W 降到 0.663W，因為把兩顆 MMCM 整併成一顆就省了 0.086W；而且每像素能耗從 30.3 nJ 降到 5.3 nJ，能效提升 5.7 倍，晶片結溫只有 28°C。",
    )
    add_textbox(s11b, 0.55, 1.05, 6.2, 0.35, "終版 0.663 W 功耗結構（動態 0.560W ＋ 靜態 0.102W）", 15, YELLOW, True)
    add_table(
        s11b, 0.55, 1.45, 6.35, 4.25,
        ["功耗組成", "功耗 (W)", "佔比", "架構優化貢獻"],
        [
            ["訊號繞線 (Signals)", "0.133 W", "20.1%", "消滅平行樹後 ↓ 9.5%"],
            ["內建記憶體 (BRAM)", "0.109 W", "16.4%", "對稱折疊後省下 13 顆"],
            ["時脈產生器 (MMCM)", "0.104 W", "15.7%", "**2 顆併 1 顆省 0.086 W**"],
            ["邏輯單元 (Slice Logic)", "0.099 W", "14.9%", "LUT+FF 僅佔不到 15%"],
            ["乘法器 (DSP)", "0.048 W", "7.2%", "69 顆分攤定點數乘法"],
            ["時脈樹 (Clocks) + I/O", "0.067 W", "10.1%", "FF 減半使時脈功耗 ↓ 19%"],
            ["靜態功耗 (Static)", "0.102 W", "15.4%", "晶片基礎漏電 (結溫 28°C)"],
        ],
        col_widths=[1.85, 1.0, 0.85, 2.65],
        font_size=12,
    )
    add_card(
        s11b, 7.15, 1.05, 5.6, 4.65,
        "P-P-A 三維度亮點總結",
        [
            ("Power (每像素能耗 ↓ 5.7×)：", "640×480 @ 0.558W ≈ 30.3 nJ/px；1080p60 @ 0.663W ≈ 5.3 nJ/px；720p→1080p 總功耗反降 0.015W，結溫僅 28.0°C (免風扇)。"),
            ("Performance (餘裕拉開 6.6×)：", "148.5 MHz WNS 從 +0.068 ns 拉開至 +0.448 ns；單線最忙僅 799/1100 clks (72.6% 負載)。"),
            ("Area (全資源壓在 51% 以下)：", "Slice 92% → 48.57%、LUT 72.6% → 39.94%、BRAM 60.4% → 50.74%，保留極佳擴充餘裕。"),
        ],
        font_size=14,
    )
    add_banner(s11b, 0.55, 5.95, 12.2, 0.95, "架構核心結論：", "好的硬體架構不是用資源換效能，而是透過「分時共用、對稱折疊與 HBlank 預處理」，同時達成更高畫質、更低單位能耗與更小晶片面積。", 14)

    # Slide 13: UX & Replay
    s12 = add_slide(
        prs,
        "十二、 體驗創新：60Hz 射線、自動運鏡與無記憶體回放",
        "操作體驗上我們做了三項亮點：60Hz 射線預判與自動對準下一顆目標球；無確認鍵直接推球過光閘出桿加上目標球追蹤鏡頭；以及不佔錄影記憶體的雙 Bank 確定性無限回放。",
    )
    add_card(
        s12, 0.55, 1.20, 3.9, 5.6,
        "1. 真實瞄準與轉盤操控",
        [
            ("60 Hz 幾何射線：", "每幀即時對 4 條庫邊與 21 顆目標球做碰撞預判，取代早期 400 mm 短預覽線。"),
            ("轉盤靈敏度 ×2：", "按住離合旋轉轉盤，畫面與瞄準角度即時跟隨；支援 ±45° 快速切角。"),
            ("極座標自動對準：", "每桿結束回到瞄準時，自動計算最近可打球角度並平滑轉過去（約 0.75s，動轉盤立刻交還控制）。"),
        ],
        font_size=14,
    )
    add_card(
        s12, 4.70, 1.20, 3.9, 5.6,
        "2. 擊球追蹤與直覺出桿",
        [
            ("無確認鍵出桿：", "瞄準與加塞完成後，直接推球通過雙通道光閘即出桿（擺球時按住離合防誤觸）。"),
            ("擊球追球鏡頭：", "母球撞擊目標球後，鏡頭平滑轉向目標球看它進袋（最多跟 2.5s），再自動切回母球，臨場感極強。"),
        ],
        font_size=14,
    )
    add_card(
        s12, 8.85, 1.20, 3.9, 5.6,
        "3. 零錄影記憶體回放",
        [
            ("確定性物理重演：", "利用硬體定點數引擎「同輸入必得同結果」特性，擊球前備份至 Bank 1，球停後自動重算同一桿並重播音效。"),
            ("自由切換視角：", "完全不吃錄影記憶體、時長無上限，且回放中可切換上帝俯視 / 母球追蹤視角或一鍵跳過。"),
        ],
        font_size=14,
    )

    # Slide 14: Verification & Debug + Demo
    s13 = add_slide(
        prs,
        "十三、 驗證、實戰除錯與實機 Live Demo",
        "驗證方面我們有 74,360 行 Python 黃金模型逐幀比對零誤差，也透過 UART 熱調出最佳摩擦手感。接下來直接進入現場實機 Demo，演示光閘開球、轉盤加塞追球鏡頭、自動回放與雙人比賽模式！",
    )
    add_card(
        s13, 0.55, 1.15, 6.0, 5.75,
        "雙層驗證與經典 Debug 故事",
        [
            ("物理黃金模型 0 誤差：", "13 個極端碰撞場景、74,360 行逐幀比對與 Python 參考模型完全一致（最忙一幀 34,893 cycles）。"),
            ("1080p 逐像素模擬：", "模擬直接輸出 PNG 檢查袋口接縫、遠端球與掃描線週期（0 溢出）。"),
            ("UART 即時熱調手感：", "不用等 Vivado 重編 20 分鐘，線上修改暫存器調出滑動 0.16、滾動 0.0055 最佳手感。"),
            ("Windows 右鍵與接線診斷：", "改長按/拖曳解決 Tk 右鍵吃事件；用板載 LED 頁快速定位控制盒腳位對調。"),
        ],
        font_size=14,
    )
    add_card(
        s13, 6.80, 1.15, 5.95, 5.75,
        "實機 Live Demo 四部曲（約 5–7 分鐘）",
        [
            ("1. 開球與光閘出桿：", "展示 1080p60 雙視角與 60Hz 預測線，實測推球過光閘開球。"),
            ("2. 轉盤瞄準＋加塞追球：", "離合＋轉盤瞄準、五向鍵調下塞/側塞，展示撞擊後目標球追蹤鏡頭。"),
            ("3. 確定性自動回放：", "球停後進入 REPLAY，切換母球追蹤視角與一鍵跳過。"),
            ("4. 雙人正式賽制 (SW6)：", "示範犯規後選擇對手重打 (OK PLAY DOWN AGAIN) 與自由球擺位。"),
            ("備案：", "已備妥預錄精華影片與 720p 備援 bitstream。"),
        ],
        font_size=14,
    )

    out_path = os.path.join(os.path.dirname(__file__), "slides_editable.pptx")
    prs.save(out_path)
    print("Saved:", out_path)


if __name__ == "__main__":
    build()
