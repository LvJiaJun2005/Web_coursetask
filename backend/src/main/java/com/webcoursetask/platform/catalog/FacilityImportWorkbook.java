package com.webcoursetask.platform.catalog;

import org.apache.poi.ss.usermodel.*;
import org.apache.poi.ss.util.CellRangeAddressList;
import org.apache.poi.xssf.usermodel.XSSFWorkbook;
import org.springframework.stereotype.Component;

import javax.xml.stream.XMLInputFactory;
import javax.xml.stream.XMLStreamConstants;
import javax.xml.stream.XMLStreamException;
import java.io.*;
import java.math.BigDecimal;
import java.util.*;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;

/** The import format is intentionally a small, data-only XLSX subset. No formula evaluation. */
@Component
public class FacilityImportWorkbook {
    public static final String SHEET="设施导入_V1";
    public static final int MAX_FILE_BYTES=2*1024*1024, MAX_ROWS=500, MAX_EXPANDED_BYTES=16*1024*1024;
    public static final List<String> HEADERS=List.of("设施名称","设施分类编码","区域编码","文字位置","安装日期","责任部门",
        "内部备注","允许公开","生命周期","经度","纬度","坐标来源","采集时间","精度说明");
    private static final Set<String> PARTS=Set.of("[Content_Types].xml","_rels/.rels",
        "docProps/core.xml","docProps/app.xml","xl/workbook.xml","xl/_rels/workbook.xml.rels",
        "xl/styles.xml","xl/sharedStrings.xml","xl/theme/theme1.xml","xl/worksheets/sheet1.xml");
    private static final Set<String> DIRECTORIES=Set.of("_rels/","docProps/","xl/","xl/_rels/","xl/theme/","xl/worksheets/");

    public record RawRow(int rowNumber,List<String> cells){}
    public static class WorkbookRejectedException extends RuntimeException {
        public WorkbookRejectedException(String message){super(message);}
    }

    public byte[] template(){
        try(XSSFWorkbook book=new XSSFWorkbook();ByteArrayOutputStream out=new ByteArrayOutputStream()){
            Sheet sheet=book.createSheet(SHEET);sheet.createFreezePane(0,1);
            Row header=sheet.createRow(0);header.setHeightInPoints(28);
            CellStyle headerStyle=book.createCellStyle();
            headerStyle.setFillForegroundColor(IndexedColors.DARK_BLUE.getIndex());
            headerStyle.setFillPattern(FillPatternType.SOLID_FOREGROUND);
            headerStyle.setAlignment(HorizontalAlignment.CENTER);
            headerStyle.setVerticalAlignment(VerticalAlignment.CENTER);
            Font font=book.createFont();font.setBold(true);font.setColor(IndexedColors.WHITE.getIndex());headerStyle.setFont(font);
            CellStyle text=book.createCellStyle();text.setDataFormat(book.createDataFormat().getFormat("@"));
            CellStyle coordinate=book.createCellStyle();coordinate.setDataFormat(book.createDataFormat().getFormat("0.000000"));
            int[] widths={24,20,20,30,17,24,30,14,16,15,15,22,27,25};
            for(int i=0;i<HEADERS.size();i++){
                Cell c=header.createCell(i);c.setCellValue(HEADERS.get(i));c.setCellStyle(headerStyle);
                sheet.setColumnWidth(i,widths[i]*256);
                sheet.setDefaultColumnStyle(i,i==9||i==10?coordinate:text);
            }
            validation(sheet,7,new String[]{"YES","NO"});
            validation(sheet,8,new String[]{"ACTIVE","DISABLED"});
            book.write(out);return out.toByteArray();
        }catch(IOException e){throw new IllegalStateException("Cannot generate import template.",e);}
    }
    private void validation(Sheet sheet,int column,String[] allowed){
        DataValidationHelper h=sheet.getDataValidationHelper();
        DataValidation v=h.createValidation(h.createExplicitListConstraint(allowed),new CellRangeAddressList(1,MAX_ROWS,column,column));
        v.setShowErrorBox(true);v.setEmptyCellAllowed(true);sheet.addValidationData(v);
    }

    public List<RawRow> read(byte[] bytes){
        if(bytes==null||bytes.length==0||bytes.length>MAX_FILE_BYTES)
            throw rejected("Excel 文件为空或超过 2 MiB。");
        inspectPackage(bytes);
        try(XSSFWorkbook book=new XSSFWorkbook(new ByteArrayInputStream(bytes))){
            if(book.getNumberOfSheets()!=1||!SHEET.equals(book.getSheetName(0))||book.isSheetHidden(0)||book.isSheetVeryHidden(0))
                throw rejected("只允许模板中的单个可见工作表。");
            Sheet sheet=book.getSheetAt(0);
            if(sheet.getLastRowNum()>MAX_ROWS||sheet.getPhysicalNumberOfRows()>MAX_ROWS+1)
                throw rejected("每批最多 500 个数据行。");
            Row header=sheet.getRow(0);
            if(header==null||header.getLastCellNum()!=HEADERS.size())
                throw rejected("表头必须与 V1 模板一致。");
            for(int i=0;i<HEADERS.size();i++){
                Cell c=header.getCell(i);
                if(c==null||c.getCellType()!=CellType.STRING||!HEADERS.get(i).equals(c.getStringCellValue()))
                    throw rejected("表头必须与 V1 模板一致，不允许额外编号列。");
            }
            List<RawRow> rows=new ArrayList<>();
            for(int r=1;r<=sheet.getLastRowNum();r++){
                Row row=sheet.getRow(r);if(row==null)continue;
                for(Cell c:row){
                    if(c.getColumnIndex()>=HEADERS.size()&&c.getCellType()!=CellType.BLANK)
                        throw rejected("存在模板以外的数据列。");
                    if(c.getCellType()==CellType.FORMULA||c.getHyperlink()!=null)
                        throw rejected("不允许公式、超链接或可执行内容。");
                }
                List<String> values=new ArrayList<>(HEADERS.size());boolean nonEmpty=false;
                for(int c=0;c<HEADERS.size();c++){
                    String value=value(row.getCell(c),c);
                    if(value.length()>2000)throw rejected("单元格内容超过长度上限。");
                    values.add(value);if(!value.isBlank())nonEmpty=true;
                }
                if(nonEmpty)rows.add(new RawRow(r+1,List.copyOf(values)));
            }
            if(rows.isEmpty())throw rejected("模板中没有可导入的数据行。");
            return List.copyOf(rows);
        }catch(WorkbookRejectedException e){throw e;}
        catch(IOException|RuntimeException e){throw rejected("无法读取 Excel 工作簿，请使用标准 .xlsx 模板。");}
    }

    private String value(Cell c,int column){
        if(c==null||c.getCellType()==CellType.BLANK)return "";
        return switch(c.getCellType()){
            case STRING -> c.getStringCellValue().trim();
            case BOOLEAN -> column==7?(c.getBooleanCellValue()?"YES":"NO"):String.valueOf(c.getBooleanCellValue());
            case NUMERIC -> {
                if(column==4&&DateUtil.isCellDateFormatted(c))yield c.getLocalDateTimeCellValue().toLocalDate().toString();
                double n=c.getNumericCellValue();
                if(!Double.isFinite(n))throw rejected("无效数值单元格。");
                yield BigDecimal.valueOf(n).stripTrailingZeros().toPlainString();
            }
            default -> throw rejected("不允许公式、错误或未知类型的单元格。");
        };
    }

    private void inspectPackage(byte[] bytes){
        // Inspect every expanded entry before invoking the spreadsheet library.
        // Reject other document types, embedded files, macros, external links, duplicate names,
        // unbounded compression, custom XML and unrecognized OOXML parts.
        Set<String> names=new HashSet<>();int total=0,entries=0;
        try(ZipInputStream zip=new ZipInputStream(new ByteArrayInputStream(bytes))){
            ZipEntry entry;
            while((entry=zip.getNextEntry())!=null){
                String name=entry.getName();
                if(++entries>48||!names.add(name))throw rejected("工作簿包含过多或重复的文件项。");
                if(entry.isDirectory()){
                    if(!DIRECTORIES.contains(name))throw rejected("工作簿包含不允许的目录。");
                    continue;
                }
                if(!PARTS.contains(name))throw rejected("工作簿包含非模板内容、嵌入对象或宏。");
                ByteArrayOutputStream part=new ByteArrayOutputStream();
                byte[] buf=new byte[8192];int n;
                while((n=zip.read(buf))!=-1){
                    total+=n;
                    if(total>MAX_EXPANDED_BYTES||part.size()+n>8*1024*1024)
                        throw rejected("工作簿解压后的大小超过安全上限。");
                    part.write(buf,0,n);
                }
                inspectXml(part.toByteArray());
                zip.closeEntry();
            }
            if(!names.containsAll(Set.of("[Content_Types].xml","_rels/.rels","xl/workbook.xml",
                "xl/_rels/workbook.xml.rels","xl/worksheets/sheet1.xml")))
                throw rejected("文件不是有效的单表 XLSX 工作簿。");
        }catch(WorkbookRejectedException e){throw e;}
        catch(IOException|XMLStreamException|IllegalArgumentException e){throw rejected("Excel 文件结构无效或不符合安全规则。");}
    }

    private void inspectXml(byte[] bytes)throws XMLStreamException{
        XMLInputFactory factory=XMLInputFactory.newFactory();
        factory.setProperty(XMLInputFactory.SUPPORT_DTD,false);
        factory.setProperty(XMLInputFactory.IS_SUPPORTING_EXTERNAL_ENTITIES,false);
        factory.setXMLResolver((publicId,systemId,base,namespace)->{throw new XMLStreamException("External XML resource denied");});
        var reader=factory.createXMLStreamReader(new ByteArrayInputStream(bytes));
        int depth=0,events=0;
        try{
            while(reader.hasNext()){
                int event=reader.next();
                if(++events>300000)throw rejected("工作簿 XML 复杂度超过上限。");
                if(event==XMLStreamConstants.DTD||event==XMLStreamConstants.ENTITY_REFERENCE)
                    throw rejected("不允许外部实体或文档类型声明。");
                if(event==XMLStreamConstants.START_ELEMENT){
                    if(++depth>64)throw rejected("工作簿 XML 嵌套过深。");
                    String local=reader.getLocalName();
                    if("definedNames".equals(local)||"externalReferences".equals(local)||"oleObjects".equals(local))
                        throw rejected("不允许命名公式、外部引用或嵌入对象。");
                    if("Relationship".equals(local)){
                        String mode=reader.getAttributeValue(null,"TargetMode"),target=reader.getAttributeValue(null,"Target");
                        if("External".equalsIgnoreCase(mode)||target==null||target.contains(":")||target.contains("\\")||target.startsWith("//"))
                            throw rejected("不允许外部关系。");
                    }
                }else if(event==XMLStreamConstants.END_ELEMENT)depth--;
            }
        }finally{reader.close();}
    }
    private WorkbookRejectedException rejected(String message){return new WorkbookRejectedException(message);}
}
