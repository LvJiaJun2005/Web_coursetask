package com.webcoursetask.platform.reports;

import org.junit.jupiter.api.Test;

import javax.imageio.ImageIO;
import java.awt.Color;
import java.awt.image.BufferedImage;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;

import static org.junit.jupiter.api.Assertions.*;

class FaultReportImageSanitizerTest {
    private final FaultReportImageSanitizer sanitizer = new FaultReportImageSanitizer();

    private byte[] image(String format, int width, int height) throws Exception {
        BufferedImage source = new BufferedImage(width, height,
            "JPEG".equals(format) ? BufferedImage.TYPE_INT_RGB : BufferedImage.TYPE_INT_ARGB);
        source.setRGB(0, 0, Color.BLUE.getRGB());
        try (ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            assertTrue(ImageIO.write(source, format, out));
            return out.toByteArray();
        } finally {
            source.flush();
        }
    }

    @Test void pngIsDecodedReencodedAndTrailingPolyglotPayloadIsRemoved() throws Exception {
        byte[] png = image("PNG", 24, 16);
        byte[] payload = "<script>alert(1)</script>".getBytes(StandardCharsets.UTF_8);
        byte[] polyglot = new byte[png.length + payload.length];
        System.arraycopy(png, 0, polyglot, 0, png.length);
        System.arraycopy(payload, 0, polyglot, png.length, payload.length);

        var result = sanitizer.sanitize(polyglot, "../../现场照片.png");

        assertEquals("image/png", result.mediaType());
        assertEquals("现场照片.png", result.fileName());
        assertEquals(24, result.width());
        assertEquals(16, result.height());
        assertFalse(new String(result.bytes(), StandardCharsets.ISO_8859_1).contains("<script>"));
        BufferedImage decoded = ImageIO.read(new java.io.ByteArrayInputStream(result.bytes()));
        assertNotNull(decoded);
        assertEquals(24, decoded.getWidth());
        assertEquals(16, decoded.getHeight());
        decoded.flush();
    }

    @Test void jpegIsNormalizedToJpegAndMetadataIsNotCopied() throws Exception {
        var result = sanitizer.sanitize(image("JPEG", 32, 18), "现场照片.jpeg");
        assertEquals("image/jpeg", result.mediaType());
        assertEquals(".jpg", result.extension());
        assertEquals("现场照片.jpg", result.fileName());
        assertTrue(result.bytes().length > 0);
        assertEquals(64, result.sha256().length());
    }

    @Test void htmlOrScriptDisguisedAsPngIsRejected() {
        byte[] html = "<html><script>alert(1)</script></html>".getBytes(StandardCharsets.UTF_8);
        assertThrows(FaultReportImageSanitizer.AttachmentRejectedException.class,
            () -> sanitizer.sanitize(html, "proof.png"));
    }

    @Test void extensionMustMatchDetectedContent() throws Exception {
        assertThrows(FaultReportImageSanitizer.AttachmentRejectedException.class,
            () -> sanitizer.sanitize(image("PNG", 4, 4), "photo.jpg"));
    }

    @Test void unsupportedSvgExtensionIsRejectedEvenIfNameContainsImage() throws Exception {
        assertThrows(FaultReportImageSanitizer.AttachmentRejectedException.class,
            () -> sanitizer.sanitize(image("PNG", 4, 4), "image.svg"));
    }

    @Test void oversizedCompressedInputIsRejectedBeforeDecoding() {
        byte[] tooLarge = new byte[FaultReportImageSanitizer.MAX_INPUT_BYTES + 1];
        assertThrows(FaultReportImageSanitizer.AttachmentRejectedException.class,
            () -> sanitizer.sanitize(tooLarge, "large.png"));
    }

    @Test void excessiveImageDimensionsAreRejectedBeforeFullDecode() throws Exception {
        assertThrows(FaultReportImageSanitizer.AttachmentRejectedException.class,
            () -> sanitizer.sanitize(image("PNG", 8001, 1), "wide.png"));
    }

    @Test void animatedPngControlChunkIsRejected() throws Exception {
        byte[] png = image("PNG", 4, 4);
        byte[] animated = new byte[png.length + 20];
        System.arraycopy(png, 0, animated, 0, png.length - 12);
        animated[png.length - 12] = 0; animated[png.length - 11] = 0;
        animated[png.length - 10] = 0; animated[png.length - 9] = 8;
        animated[png.length - 8] = 'a'; animated[png.length - 7] = 'c';
        animated[png.length - 6] = 'T'; animated[png.length - 5] = 'L';
        System.arraycopy(png, png.length - 12, animated, png.length + 8, 12);
        assertThrows(FaultReportImageSanitizer.AttachmentRejectedException.class,
            () -> sanitizer.sanitize(animated, "animated.png"));
    }
}
