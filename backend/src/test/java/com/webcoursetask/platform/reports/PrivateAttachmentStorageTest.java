package com.webcoursetask.platform.reports;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;

class PrivateAttachmentStorageTest {
    @TempDir Path temporary;

    @Test void stagedBytesArePublishedAndIntegrityChecked() throws Exception {
        PrivateAttachmentStorage storage = new PrivateAttachmentStorage(temporary.resolve("private").toString());
        UUID key = UUID.randomUUID();
        byte[] bytes = "normalized synthetic image bytes".getBytes(java.nio.charset.StandardCharsets.UTF_8);
        String digest = java.util.HexFormat.of().formatHex(
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes));

        storage.stage(key, bytes);
        assertTrue(Files.exists(temporary.resolve("private/.staging").resolve(key + ".part")));
        assertTrue(storage.promote(key, ".png", digest));
        assertArrayEquals(bytes, storage.read(key, ".png", digest));
        storage.deleteStage(key);
        assertFalse(Files.exists(temporary.resolve("private/.staging").resolve(key + ".part")));

        Files.write(temporary.resolve("private").resolve(key + ".png"), new byte[]{1, 2, 3});
        assertThrows(PrivateAttachmentStorage.StorageException.class,
            () -> storage.read(key, ".png", digest));
    }

    @Test void publicationIsIdempotentWhenTheFinalObjectAlreadyExists() throws Exception {
        PrivateAttachmentStorage storage = new PrivateAttachmentStorage(temporary.resolve("private").toString());
        UUID key = UUID.randomUUID();
        byte[] bytes = new byte[]{1, 2, 3, 4};
        String digest = java.util.HexFormat.of().formatHex(
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes));
        storage.stage(key, bytes);
        assertTrue(storage.promote(key, ".jpg", digest));
        assertFalse(storage.promote(key, ".jpg", digest));
    }

    @Test void rollbackCleanupRemovesStagedAndNewlyPublishedObjects() throws Exception {
        PrivateAttachmentStorage storage = new PrivateAttachmentStorage(temporary.resolve("private").toString());
        UUID key = UUID.randomUUID();
        byte[] bytes = "rollback cleanup image bytes".getBytes(java.nio.charset.StandardCharsets.UTF_8);
        String digest = java.util.HexFormat.of().formatHex(
            java.security.MessageDigest.getInstance("SHA-256").digest(bytes));
        Path stagingFile = temporary.resolve("private/.staging").resolve(key + ".part");
        Path publishedFile = temporary.resolve("private").resolve(key + ".png");

        storage.stage(key, bytes);
        assertTrue(Files.exists(stagingFile));
        assertTrue(storage.promote(key, ".png", digest));
        assertTrue(Files.exists(publishedFile));

        // These are the same compensating actions registered for a rolled-back DB transaction.
        storage.deleteStage(key);
        storage.deletePublished(key, ".png");
        assertFalse(Files.exists(stagingFile));
        assertFalse(Files.exists(publishedFile));
    }

    @Test void rejectsStorageRootsInsideWebServedDirectories() {
        Path webRoot = Path.of("frontend", "public", "uploads").toAbsolutePath().normalize();
        assertThrows(IllegalStateException.class, () -> new PrivateAttachmentStorage(webRoot.toString()));
        Path frontendDist = Path.of("frontend", "dist", "uploads").toAbsolutePath().normalize();
        assertThrows(IllegalStateException.class, () -> new PrivateAttachmentStorage(frontendDist.toString()));
        Path springStatic = Path.of("backend", "target", "classes", "static", "uploads").toAbsolutePath().normalize();
        assertThrows(IllegalStateException.class, () -> new PrivateAttachmentStorage(springStatic.toString()));
    }
}
