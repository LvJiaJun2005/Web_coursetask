"""Create deterministic synthetic import fixtures from the server's own XLSX template.

Only used by the local CI browser integration test. No production files or accounts.
"""
from pathlib import Path
import sys
import zipfile
import xml.etree.ElementTree as ET

directory = Path(sys.argv[1])
template = directory / "template.xlsx"
headers = ["设施名称","设施分类编码","区域编码","文字位置","安装日期","责任部门","内部备注","允许公开","生命周期","经度","纬度","坐标来源","采集时间","精度说明"]
namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
ET.register_namespace("", namespace)

def tag(name):
    return "{" + namespace + "}" + name

def row(name, region="D2_A1", status="ACTIVE", visible="YES", lon="", lat="", category="LIGHTING"):
    return [name, category, region, "CI synthetic location", "2026-01-01", "CI internal team",
            "CI private note", visible, status, lon, lat, "CI" if lon else "",
            "2026-01-01T08:00:00+08:00" if lon else "", ""]

def workbook(filename, rows, formula=False):
    sheet=ET.Element(tag("worksheet"))
    data=ET.SubElement(sheet,tag("sheetData"))
    for number, values in enumerate([headers]+rows,1):
        r=ET.SubElement(data,tag("row"),{"r":str(number)})
        for column, value in enumerate(values):
            c=ET.SubElement(r,tag("c"),{"r":chr(65+column)+str(number),"t":"inlineStr"})
            if formula and number==2 and column==0:
                c.attrib.pop("t")
                ET.SubElement(c,tag("f")).text="1+1"
                ET.SubElement(c,tag("v")).text="2"
            else:
                ET.SubElement(ET.SubElement(c,tag("is")),tag("t")).text=str(value)
    sheet_xml=ET.tostring(sheet,encoding="utf-8",xml_declaration=True)
    with zipfile.ZipFile(template) as source, zipfile.ZipFile(directory/filename,"w",zipfile.ZIP_DEFLATED) as dest:
        for part in source.namelist():
            dest.writestr(part,sheet_xml if part=="xl/worksheets/sheet1.xml" else source.read(part))

workbook("valid.xlsx",[row("D22 valid active"),row("D22 valid disabled",status="DISABLED",lon="120.5",lat="30.5")])
invalid=row("D22 invalid values",category="MISSING_CATEGORY",lon="181",lat="")
invalid[4]="not-a-date"
invalid[5]=""
workbook("invalid.xlsx",[row("D22 blocked valid"),row("D22 outside area",region="D2_B1"),invalid,row("D22 blocked valid")])
workbook("stale.xlsx",[row("D22 stale category")])
workbook("revoked.xlsx",[row("D22 revoked region")])
workbook("formula.xlsx",[row("D22 formula")],formula=True)
workbook("rollback.xlsx",[row("D22 rollback first"),row("D22 rollback second")])
workbook("browser.xlsx",[row("D22 browser facility")])
(directory/"plain.xlsx").write_text("not a workbook",encoding="utf-8")
