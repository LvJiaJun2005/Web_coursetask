package com.webcoursetask.platform.catalog;

import org.apache.poi.ss.usermodel.*;
import org.apache.poi.xssf.usermodel.XSSFWorkbook;
import org.junit.jupiter.api.Test;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.function.Consumer;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;
import java.util.zip.ZipOutputStream;
import static org.junit.jupiter.api.Assertions.*;

class FacilityImportWorkbookTest {
    private final FacilityImportWorkbook parser=new FacilityImportWorkbook();

    private byte[] book(Consumer<XSSFWorkbook> edit)throws IOException{
        try(XSSFWorkbook w=new XSSFWorkbook(new ByteArrayInputStream(parser.template()));ByteArrayOutputStream out=new ByteArrayOutputStream()){
            edit.accept(w);w.write(out);return out.toByteArray();
        }
    }
    private Row valid(XSSFWorkbook w,int index){
        Row r=w.getSheetAt(0).createRow(index);
        String[] v={"CI facility","LIGHTING","CI_AREA","CI synthetic position","2026-01-01","CI team","","NO","ACTIVE"};
        for(int i=0;i<v.length;i++)r.createCell(i).setCellValue(v[i]);
        return r;
    }
    @Test void templateRoundTripAndPhysicalRowNumber()throws Exception{
        byte[] b=book(w->{Row r=valid(w,3);r.createCell(9).setCellValue(121.5);r.createCell(10).setCellValue(31.2);
            r.createCell(11).setCellValue("CI");r.createCell(12).setCellValue("2026-01-01T08:00:00+08:00");});
        var rows=parser.read(b);
        assertEquals(1,rows.size());assertEquals(4,rows.getFirst().rowNumber());
        assertEquals("CI facility",rows.getFirst().cells().getFirst());
        assertEquals("121.5",rows.getFirst().cells().get(9));assertEquals(14,rows.getFirst().cells().size());
    }
    @Test void blankTemplateIsNotAnImport(){
        assertThrows(FacilityImportWorkbook.WorkbookRejectedException.class,()->parser.read(parser.template()));
    }
    @Test void nonWorkbookIsRejected(){
        assertThrows(FacilityImportWorkbook.WorkbookRejectedException.class,()->parser.read("not an Excel workbook".getBytes(StandardCharsets.UTF_8)));
    }
    @Test void changedHeaderOrExtraIdentityColumnRejected()throws Exception{
        byte[] b=book(w->{valid(w,1);w.getSheetAt(0).getRow(0).createCell(14).setCellValue("facilityNo");});
        assertThrows(FacilityImportWorkbook.WorkbookRejectedException.class,()->parser.read(b));
    }
    @Test void formulasAreNotEvaluatedOrStaged()throws Exception{
        byte[] b=book(w->{Row r=valid(w,1);r.getCell(0).setCellFormula("1+1");});
        assertThrows(FacilityImportWorkbook.WorkbookRejectedException.class,()->parser.read(b));
    }
    @Test void extraSheetRejected()throws Exception{
        byte[] b=book(w->{valid(w,1);w.createSheet("extra");});
        assertThrows(FacilityImportWorkbook.WorkbookRejectedException.class,()->parser.read(b));
    }
    @Test void rowLimitIsAppliedEvenWithSparseRows()throws Exception{
        byte[] b=book(w->valid(w,501));
        assertThrows(FacilityImportWorkbook.WorkbookRejectedException.class,()->parser.read(b));
    }
    @Test void unrecognizedPackagePartRejected()throws Exception{
        byte[] b=book(w->valid(w,1));
        try(ZipInputStream in=new ZipInputStream(new ByteArrayInputStream(b));ByteArrayOutputStream bytes=new ByteArrayOutputStream();
            ZipOutputStream out=new ZipOutputStream(bytes)){
            ZipEntry e;
            while((e=in.getNextEntry())!=null){out.putNextEntry(new ZipEntry(e.getName()));in.transferTo(out);out.closeEntry();}
            out.putNextEntry(new ZipEntry("xl/embeddings/unsupported.bin"));out.write(new byte[]{1,2,3});out.closeEntry();out.finish();
            assertThrows(FacilityImportWorkbook.WorkbookRejectedException.class,()->parser.read(bytes.toByteArray()));
        }
    }
}
