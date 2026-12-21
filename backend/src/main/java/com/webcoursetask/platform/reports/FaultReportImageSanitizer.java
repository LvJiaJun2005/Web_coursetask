package com.webcoursetask.platform.reports;

import org.springframework.stereotype.Component;

import javax.imageio.IIOImage;
import javax.imageio.ImageIO;
import javax.imageio.ImageReader;
import javax.imageio.ImageWriteParam;
import javax.imageio.ImageWriter;
import javax.imageio.stream.ImageInputStream;
import javax.imageio.stream.ImageOutputStream;
import java.awt.Graphics2D;
import java.awt.Color;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.text.Normalizer;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.Iterator;
import java.util.Locale;

@Component
public class FaultReportImageSanitizer {
    public static final int MAX_INPUT_BYTES = 10 * 1024 * 1024;
    public static final int MAX_OUTPUT_BYTES = 10 * 1024 * 1024;
    public static final int MAX_DIMENSION = 8000;
    public static final long MAX_PIXELS = 20_000_000L;

    public record SanitizedImage(String fileName, String mediaType, String extension,
                                 byte[] bytes, String sha256, int width, int height) {}

    public static class AttachmentRejectedException extends RuntimeException {
        public AttachmentRejectedException(String message) { super(message); }
    }

    private static final java.util.regex.Pattern SCRIPT = java.util.regex.Pattern.compile(
        "(?i)<(?:script(?:[ >\\s/])|\\?php|iframe[ >]|svg[ >]|!doctype html)|javascript:|<%[@=]");
    public synchronized SanitizedImage sanitize(byte[] input, String originalFileName) {
        if (input == null || input.length == 0 || input.length > MAX_INPUT_BYTES) {
            throw rejected("图片为空或超过 10 MiB。");
        }
        String detected = detectFormat(input);
        String extension = "JPEG".equals(detected) ? ".jpg" : ".png";
        String safeName = safeFileName(originalFileName, extension);

        try (ImageInputStream imageInput = ImageIO.createImageInputStream(new ByteArrayInputStream(input))) {
            if (imageInput == null) throw rejected("无法读取图片内容。");
            Iterator<ImageReader> readers = ImageIO.getImageReaders(imageInput);
            if (!readers.hasNext()) throw rejected("文件不是受支持的真实图片。");
            ImageReader reader = readers.next();
            try {
                reader.setInput(imageInput, false, true);
                String actualFormat = reader.getFormatName().toUpperCase(Locale.ROOT);
                if (!detected.equals(actualFormat)) throw rejected("图片签名与实际解码格式不一致。");
                int width = reader.getWidth(0);
                int height = reader.getHeight(0);
                if (width < 1 || height < 1 || width > MAX_DIMENSION || height > MAX_DIMENSION
                    || (long) width * height > MAX_PIXELS) {
                    throw rejected("图片尺寸或像素总量超过安全限制。");
                }
                int imageCount = reader.getNumImages(true);
                if (imageCount != 1) throw rejected("不接受动图或多帧图片。");
                BufferedImage decoded = reader.read(0);
                if (decoded == null || decoded.getWidth() != width || decoded.getHeight() != height) {
                    throw rejected("图片解码失败。");
                }
                BufferedImage normalized = decoded;
                if ("JPEG".equals(detected) && decoded.getColorModel().hasAlpha()) {
                    normalized = new BufferedImage(width, height, BufferedImage.TYPE_INT_RGB);
                    Graphics2D graphics = normalized.createGraphics();
                    try {
                        graphics.setColor(Color.WHITE);
                        graphics.fillRect(0, 0, width, height);
                        graphics.drawImage(decoded, 0, 0, null);
                    } finally {
                        graphics.dispose();
                        decoded.flush();
                    }
                }
                byte[] clean = reencode(normalized, detected);
                String payload = new String(clean, java.nio.charset.StandardCharsets.ISO_8859_1);
                if (SCRIPT.matcher(payload).find()) throw rejected("图片含有可执行脚本标记。");
                if (clean.length == 0 || clean.length > MAX_OUTPUT_BYTES) {
                    throw rejected("规范化后的图片超过 10 MiB。");
                }
                return new SanitizedImage(safeName, "JPEG".equals(detected) ? "image/jpeg" : "image/png",
                    extension, clean, sha256(clean), width, height);
            } finally {
                reader.dispose();
            }
        } catch (AttachmentRejectedException e) {
            throw e;
        } catch (Exception e) {
            throw rejected("图片无法安全解码，请重新导出为标准 JPEG 或 PNG。");
        }
    }

    private String detectFormat(byte[] bytes) {
        boolean png = bytes.length >= 8 && bytes[0] == (byte) 0x89 && bytes[1] == 0x50
            && bytes[2] == 0x4e && bytes[3] == 0x47 && bytes[4] == 0x0d
            && bytes[5] == 0x0a && bytes[6] == 0x1a && bytes[7] == 0x0a;
        boolean jpeg = bytes.length >= 3 && bytes[0] == (byte) 0xff
            && bytes[1] == (byte) 0xd8 && bytes[2] == (byte) 0xff;
        if (!png && !jpeg) throw rejected("仅接受真实 JPEG 或 PNG 图片，不能仅修改扩展名伪装文件类型。");
        if (png && hasPngAnimationControl(bytes)) throw rejected("不接受 APNG 动画图片。");
        return png ? "PNG" : "JPEG";
    }

    private boolean hasPngAnimationControl(byte[] bytes) {
        int offset = 8;
        while (offset <= bytes.length - 12) {
            long length = Integer.toUnsignedLong(ByteBuffer.wrap(bytes, offset, 4).getInt());
            if (length > bytes.length - offset - 12L) return false;
            String type = new String(bytes, offset + 4, 4, StandardCharsets.US_ASCII);
            if ("acTL".equals(type)) return true;
            offset += (int) length + 12;
            if ("IEND".equals(type)) return false;
        }
        return false;
    }

    private byte[] reencode(BufferedImage image, String format) throws IOException {
        Iterator<ImageWriter> writers = ImageIO.getImageWritersByFormatName(format);
        if (!writers.hasNext()) throw new IOException("No image writer.");
        ImageWriter writer = writers.next();
        try (ByteArrayOutputStream bytes = new ByteArrayOutputStream();
             ImageOutputStream output = ImageIO.createImageOutputStream(bytes)) {
            writer.setOutput(output);
            ImageWriteParam parameters = writer.getDefaultWriteParam();
            if ("JPEG".equals(format) && parameters.canWriteCompressed()) {
                parameters.setCompressionMode(ImageWriteParam.MODE_EXPLICIT);
                parameters.setCompressionQuality(0.88f);
            }
            // No source metadata is passed to the writer: EXIF, comments and ancillary
            // chunks are intentionally discarded instead of copied to the stored image.
            writer.write(null, new IIOImage(image, null, null), parameters);
            output.flush();
            return bytes.toByteArray();
        } finally {
            writer.dispose();
            image.flush();
        }
    }

    private String safeFileName(String original, String expectedExtension) {
        String name = original == null ? "" : original.replace('\\', '/');
        int slash = name.lastIndexOf('/');
        if (slash >= 0) name = name.substring(slash + 1);
        String suppliedExtension = "";
        int dot = name.lastIndexOf('.');
        if (dot >= 0) suppliedExtension = name.substring(dot).toLowerCase(Locale.ROOT);
        boolean extensionMatches = ".png".equals(expectedExtension)
            ? ".png".equals(suppliedExtension)
            : ".jpg".equals(suppliedExtension) || ".jpeg".equals(suppliedExtension);
        if (!extensionMatches) throw rejected("文件扩展名必须与实际 JPEG/PNG 内容一致。");
        String stem = dot > 0 ? name.substring(0, dot) : name;
        stem = Normalizer.normalize(stem, Normalizer.Form.NFC)
            .replaceAll("[\\p{Cc}\\p{Cf}]", "")
            .replaceAll("[^\\p{L}\\p{N} _().-]", "_")
            .replaceAll("\\.{2,}", ".")
            .replaceAll("\\s+", " ")
            .replaceAll("^[. ]+|[. ]+$", "")
            .trim();
        if (stem.isBlank()) stem = "evidence";
        int points = stem.codePointCount(0, stem.length());
        if (points > 100) stem = stem.substring(0, stem.offsetByCodePoints(0, 100));
        return stem + expectedExtension;
    }

    private String sha256(byte[] bytes) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    private AttachmentRejectedException rejected(String message) {
        return new AttachmentRejectedException(message);
    }
}
