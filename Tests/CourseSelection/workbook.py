"""Synthetic report. No platform records, published titles or login data."""
import sys
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED

folder = Path(sys.argv[1])
folder.mkdir(parents=True,exist_ok=True)
with ZipFile(folder/'作品数据.xlsx','w',ZIP_DEFLATED) as book:
    book.writestr('xl/styles.xml','''<styleSheet><cellXfs><xf numFmtId="0"/><xf numFmtId="10"/></cellXfs></styleSheet>''')
    book.writestr('xl/sharedStrings.xml','''<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
    <si><t>作品标题</t></si><si><t>播放量</t></si><si><t>点赞数</t></si><si><t>完播率(%)</t></si>
    <si><r><t>测试作品</t></r><r><t>甲</t></r></si></sst>''')
    book.writestr('xl/worksheets/sheet1.xml','''<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
    <sheetData><row><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c>
    <c r="D1" t="s"><v>2</v></c><c r="E1" t="s"><v>3</v></c></row>
    <row><c r="A2" t="s"><v>4</v></c><c r="C2"><v>1987</v></c>
    <c r="D2"><v>106</v></c><c r="E2" s="1"><v>0.72</v></c></row>
    <row><c r="A3" t="inlineStr"><is><t>测试作品乙</t></is></c><c r="C3"><v>100</v></c>
    <c r="D3"><v>8</v></c><c r="E3" t="inlineStr"><is><t>30%</t></is></c></row>
    </sheetData></worksheet>''')
