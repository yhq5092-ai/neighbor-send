"""Generate the editable report draft from the implemented software and evidence."""
from pathlib import Path
from docx import Document
from docx.shared import Inches, Pt, RGBColor
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.enum.text import WD_ALIGN_PARAGRAPH

ROOT = Path(__file__).resolve().parents[1]
doc = Document()
sec = doc.sections[0]
sec.page_width, sec.page_height = Inches(8.5), Inches(11)
sec.top_margin = sec.bottom_margin = sec.left_margin = sec.right_margin = Inches(1)
for name in ['Normal', 'Title', 'Heading 1', 'Heading 2', 'Caption']:
    style = doc.styles[name]
    style.font.name = 'Times New Roman'
    style.font.color.rgb = RGBColor(0, 0, 0)
    style.font.size = Pt(12)
    style.element.get_or_add_rPr().rFonts.set(qn('w:eastAsia'), 'Arial Unicode MS')
    for attribute in list(style.element.get_or_add_rPr().rFonts.attrib):
        if attribute.endswith('Theme'):
            del style.element.get_or_add_rPr().rFonts.attrib[attribute]
    style.paragraph_format.space_after = Pt(6)
    style.paragraph_format.line_spacing = 1.1
    grid = OxmlElement('w:snapToGrid'); grid.set(qn('w:val'), '0'); style.element.get_or_add_pPr().append(grid)
for name, size in [('Title', 19), ('Heading 1', 15), ('Heading 2', 13)]:
    doc.styles[name].font.size = Pt(size)
    doc.styles[name].font.bold = True
    doc.styles[name].paragraph_format.keep_with_next = True
    doc.styles[name].paragraph_format.space_before = Pt(12)
for border in doc.styles['Title'].element.xpath('./w:pPr/w:pBdr/w:bottom'):
    border.set(qn('w:val'), 'nil')
header = sec.header.paragraphs[0]
header.text = '局域网文件传输软件实训'
header.style = doc.styles['Normal']
header.runs[0].font.size = Pt(10)
footer = sec.footer.paragraphs[0]
footer.alignment = WD_ALIGN_PARAGRAPH.CENTER
field = OxmlElement('w:fldSimple'); field.set(qn('w:instr'), 'PAGE'); footer._p.append(field)
doc.core_properties.title = '邻传局域网文件互传软件实训报告'
doc.core_properties.subject = 'Windows、macOS 与 Android 客户端，待补真机验收'
doc.core_properties.author = ''

def para(text, style=None): return doc.add_paragraph(text, style)
def heading(text): doc.add_heading(text, 1)
def page(): doc.add_page_break()
def link(paragraph, text, url):
    relationship = paragraph.part.relate_to(url, 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink', is_external=True)
    element = OxmlElement('w:hyperlink'); element.set(qn('r:id'), relationship)
    run = OxmlElement('w:r'); props = OxmlElement('w:rPr')
    font = OxmlElement('w:rFonts'); font.set(qn('w:ascii'), 'Times New Roman'); font.set(qn('w:eastAsia'), 'Arial Unicode MS'); props.append(font)
    run.append(props); value = OxmlElement('w:t'); value.text = text; run.append(value); element.append(run); paragraph._p.append(element)
def table(headers, rows, widths):
    t = doc.add_table(rows=1, cols=len(headers)); t.autofit = False
    for i, width in enumerate(widths): t.columns[i].width = Inches(width)
    for i, title in enumerate(headers): t.rows[0].cells[i].text = title
    repeat = OxmlElement('w:tblHeader'); t.rows[0]._tr.get_or_add_trPr().append(repeat)
    for row in rows:
        for cell, text in zip(t.add_row().cells, row): cell.text = text
    for row_index, row in enumerate(t.rows):
        trpr = row._tr.get_or_add_trPr(); avoid = OxmlElement('w:cantSplit'); trpr.append(avoid)
        for i, cell in enumerate(row.cells):
            cell.width = Inches(widths[i]); tcpr = cell._tc.get_or_add_tcPr()
            shade = OxmlElement('w:shd'); shade.set(qn('w:fill'), 'E8EDF2' if row_index == 0 else ('F6F7F8' if row_index % 2 == 0 else 'FFFFFF')); tcpr.append(shade)
            margins = OxmlElement('w:tcMar')
            for edge in ['top','left','bottom','right']:
                v=OxmlElement('w:'+edge);v.set(qn('w:w'),'80');v.set(qn('w:type'),'dxa');margins.append(v)
            tcpr.append(margins)
            for p in cell.paragraphs:
                p.paragraph_format.space_after=Pt(3)
                for r in p.runs: r.bold = row_index == 0
    return t

# Page 1
para('邻传局域网文件互传软件', 'Title')
para('实训报告（软件实现稿，待补真机验收）')
para('课程：实训课程\n姓名与学号：________________\n小组成员：________________\n整理日期：2026 年 12 月 7 日')
heading('一、项目目标')
para('本项目选择“利用 Python 或其他软件制作局域网传文件软件”这一实训题目，开发 Windows、macOS 桌面软件及 Android 应用。三端安装客户端后，在同一允许设备互访的局域网中选择文件、确认接收并完成双向传输，不依赖账号或云端服务器。')
p = para('产品体验参考 '); link(p, 'LocalSend 官方项目', 'https://github.com/localsend/localsend'); p.add_run('。本项目自行实现邻传协议和中文界面，第一版不兼容 LocalSend 客户端，也不以其源代码改名作为交付。')
heading('二、需求与边界')
para('核心需求包括自动发现与手动连接、多文件发送、整批接受或拒绝、实时进度与速度、取消与超时、SHA-256 完整性校验、同名保护、本地设置与历史记录。')
para('目标平台为 Windows 10/11 x64、macOS 12 及以上、Android 10 及以上。第一版仅支持前台传输，不包含 iOS、Linux、文件夹、断点续传、后台服务及互联网远程传输。通信使用局域网 HTTP，未提供传输加密。')
para('当前证据包括本机真实 HTTP 传输测试、Flutter 布局测试和静态分析；三端真机安装、系统文件操作及演示视频仍待完成，不能以本机测试替代。')

# Page 2
page(); heading('三、总体设计')
para('客户端使用 Flutter 与 Dart，共享业务模型、通信引擎和大部分界面；Windows、macOS 与 Android 分别适配文件选择、接收目录、打开文件和导出。网络引擎不依赖 Flutter UI，因此可以在本机独立进行网络测试。')
table(['层次','职责'], [
('界面层','附近设备、传输记录、设置；桌面侧栏与手机底栏。'),
('核心层','设备模型、会话状态、发现服务、流式传输、完整性校验。'),
('存储层','JSON 设置、最近 200 条记录、接收文件及临时文件。'),
('平台层','Windows/Mac 文件目录和运行窗口；Android 多播锁及系统文档导出。'),
], [1.15,5.35])
heading('四、设备发现与传输流程')
para('UDP 组播地址为 224.0.0.168，端口为 53318；同时广播并单播回应。1.0.1 增加私有 IPv4 的 /24 邻域探测作为兜底，并通过 HTTP 双向登记，一方连接后双方可见。完全隔离的设备仍需更换网络。')
para('发送流程为：选文件并计算哈希 → 提交元数据 → 对方确认 → 上传并校验 → 保存文件与记录。60 秒未确认或连续 30 秒无进展时失败。')
table(['接口（/neighbor/v1/ 下）','方法与用途'], [
('info','GET，读取设备与协议版本信息。'),
('prepare','POST，提交文件元数据并创建待确认会话。'),
('decision','GET，携带会话信息查询接收状态。'),
('upload','POST，携带文件标识上传单个文件。'),
('cancel','POST，取消本次传输会话。'),
], [2.35,4.15])

# Page 3
heading('五、关键实现')
doc.add_heading('5.1 流式传输与完整性校验', 2)
para('文件通过流分块读写，避免整体加载到内存。接收端拒绝超过声明大小的数据，将内容写入临时文件，再计算 SHA-256；大小和哈希均一致后保存正式文件。发送端检查回执中的哈希。')
para('字节进度达到 100% 后仍需等待校验；完成数量只统计已通过校验的文件。哈希可发现内容损坏，不等同于加密或发送者身份认证。')
doc.add_heading('5.2 会话与文件保护', 2)
para('每批申请产生随机会话标识和令牌，后续请求验证令牌与来源 IP，仅允许上传本批声明的文件。每次处理一个批次，防止会话相互覆盖。')
para('接收路径由本机决定，远端文件名去除路径与保留字符；同名文件自动编号。拒绝不接收文件；取消或失败清理当前临时文件，已完成文件保留。')
doc.add_heading('5.3 平台差异', 2)
para('Windows 与 Mac 可选择接收目录。Mac 配置本地网络及文件夹用途说明，采用直接安装的非 App Store 沙盒构建。Android 文件保存到应用目录，可通过系统打开或导出；原生层分块复制大文件。卸载应用会删除未导出的应用目录文件。')
para('Android 获取 Wi-Fi 多播锁以辅助设备发现。第一版切到后台会取消当前批次，恢复前台后可重新发送；选择系统文件或导出位置时单独处理生命周期，避免把文件选择误判为传输中断。')
doc.add_heading('5.4 状态与持久化', 2)
para('状态包括等待确认、传输中、已完成、已拒绝、已取消和失败。设置与记录写入 JSON，并串行保存以避免多个更新竞争；历史限制为最近 200 条。清除记录不删除接收到的文件。')

# Page 4
heading('六、测试与结果')
para('测试环境：macOS，Flutter 3.50.2，Dart 3.14.2。静态分析无问题；22 项自动测试通过，包含 19 项核心与发现测试和 3 种窗口宽度的界面测试。三实例六方向测试验证真实本机 HTTP 路由，不代表三种系统已通过真机验收。')
table(['测试组','覆盖场景','结果'], [
('双向与文件','双向、多文件、中文及空格文件名、空文件。','通过'),
('文件与记录','同名编号、不覆盖原文件、历史和设置重载。','通过'),
('接收决定','拒绝后可重发；立即取消申请；连续批次状态隔离。','通过'),
('内容校验','错误哈希、大小超额、失败临时文件清理。','通过'),
('会话保护','无效令牌拒绝、文件路径约束、忙碌批次拒绝。','通过'),
('失败处理','确认及空闲超时、断连清理、接收目录不可写。','通过'),
('二进制文件','8 MiB 文件传输，独立比较 SHA-256。','通过'),
('布局','1280、390、320 像素宽度，导航和接收确认。','通过'),
('大文件','1 GiB，真实本机 HTTP 传输并独立核对哈希。','通过'),
('多设备','三实例六方向路由，目标与接收内容一致。','通过'),
], [1.05,4.65,0.8])
para('大文件测试的数据量为 1,073,741,824 字节，传输流程耗时 13.042 秒（包含流程中的校验）。结果仅代表该次本机回环测试，不用于宣称实际 Wi-Fi 速度；本轮未测峰值内存。结果原始数据保存在“大文件测试.json”。')


# Page 5
page(); heading('七、软件界面')
para('Windows/Mac 桌面端使用侧边导航组织附近设备、传输记录与设置。选择文件后再选择目标设备，减少选错目标时的操作歧义。未选择文件或当前忙碌时，发送按钮禁用。')
image = ROOT / 'docs/previews/desktop.png'
if image.exists(): doc.add_picture(str(image), width=Inches(6.5))
para('图 1  桌面布局渲染预览。设备名称和地址为样例数据，不作为 Windows/Mac 真机验收证据。', 'Caption')
para('接收时显示来源设备、文件名、总大小与接受或拒绝操作。传输时显示当前文件、字节进度、速度和已校验文件数量；失败时提供具体原因，允许结束后重新发送。')
para('设置页显示可复制的本机地址、设备名称、接收位置、网络排查说明和开源许可入口。无法自动发现时，用户可以读取对方地址并手动连接。')

# Page 6
page(); heading('八、手机适配与项目总结')
para('手机端使用底部导航，文件选择和保存复用 Android 系统能力。下图为 Flutter 手机宽度预览；实际安装运行效果仍需安卓真机记录。')
image = ROOT / 'docs/previews/phone.png'
if image.exists():
    paragraph = doc.add_paragraph(); paragraph.alignment = WD_ALIGN_PARAGRAPH.CENTER
    paragraph.add_run().add_picture(str(image), width=Inches(2.1))
para('图 2  手机布局渲染预览，采用样例设备数据。', 'Caption')
para('本轮完成三端代码、构建脚本、测试与演示脚本。Android APK 和 Mac App 已构建并通过签名检查；Mac App 已安装启动，本地接收服务响应正常。Windows 运行包通过 GitHub Actions 的 Windows 环境构建。提交前仍须完成跨设备验收、录制实操视频。AI 辅助方案、代码和测试，成员需理解并复核实现。')
p=para('参考资料：');link(p,'Flutter Windows 开发要求','https://docs.flutter.dev/platform-integration/windows/setup');p.add_run('；');link(p,'Flutter macOS 构建与权限','https://docs.flutter.dev/platform-integration/macos/building');p.add_run('；');link(p,'LocalSend 通信协议','https://github.com/localsend/protocol');p.add_run('。')
para('可继续改进的方向包括断点续传、前台服务支持的后台传输、文件夹传输和 HTTPS；这些能力不属于本次第一版已完成范围。')

output = ROOT / 'docs/邻传实训报告_待真机验收.docx'
doc.save(output)
print(output)
