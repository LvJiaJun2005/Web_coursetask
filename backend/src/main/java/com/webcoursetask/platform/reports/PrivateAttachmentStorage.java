package com.webcoursetask.platform.reports;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

import java.io.IOException;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.FileAlreadyExistsException;
import java.nio.file.attribute.FileAttribute;
import java.nio.file.attribute.PosixFilePermissions;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.nio.file.attribute.PosixFilePermission;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.Set;
import java.util.UUID;

@Component
public class PrivateAttachmentStorage {
    private final Path configuredRoot;

    public PrivateAttachmentStorage(@Value("${attachments.storage-root:./var/private-attachments}") String root) {
        this.configuredRoot = Path.of(root).toAbsolutePath().normalize();
        boolean webRoot = false;
        for (Path ancestor = Path.of("").toAbsolutePath().normalize(); ancestor != null; ancestor = ancestor.getParent()) {
            Path frontendPublic = ancestor.resolve("frontend/public").normalize();
            Path frontendDist = ancestor.resolve("frontend/dist").normalize();
            Path frontendBuild = ancestor.resolve("frontend/build").normalize();
            Path backendStatic = ancestor.resolve("backend/src/main/resources/static").normalize();
            Path backendPublic = ancestor.resolve("backend/src/main/resources/public").normalize();
            Path backendBuiltStatic = ancestor.resolve("backend/target/classes/static").normalize();
            Path backendBuiltPublic = ancestor.resolve("backend/target/classes/public").normalize();
            if (configuredRoot.startsWith(frontendPublic) || configuredRoot.startsWith(frontendDist)
                || configuredRoot.startsWith(frontendBuild) || configuredRoot.startsWith(backendStatic)
                || configuredRoot.startsWith(backendPublic) || configuredRoot.startsWith(backendBuiltStatic)
                || configuredRoot.startsWith(backendBuiltPublic)) {
                webRoot = true;
                break;
            }
        }
        if (webRoot) throw new IllegalStateException("Attachment storage must not be inside a web-served directory.");
    }

    public void stage(UUID key, byte[] bytes) {
        Path target = null;
        try {
            Path staging = stagingDirectory();
            target = staging.resolve(key + ".part");
            if (Files.exists(target, LinkOption.NOFOLLOW_LINKS)) {
                throw new StorageException("An attachment staging object already exists.");
            }
            Files.write(target, bytes, StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE);
            privateFile(target);
        } catch (IOException e) {
            if (target != null) {
                try { Files.deleteIfExists(target); } catch (IOException | RuntimeException ignored) { }
            }
            throw new StorageException("The attachment could not be written to private staging storage.", e);
        }
    }

    /** Copies staged bytes to a private publish temp and atomically exposes the opaque final key. */
    public boolean promote(UUID key, String extension, String expectedSha256) {
        Path temporary = null;
        try {
            Path root = rootDirectory();
            Path staging = stagingDirectory();
            Path source = staging.resolve(key + ".part");
            Path target = root.resolve(key + extension).normalize();
            if (!target.startsWith(root) || Files.isSymbolicLink(target)) {
                throw new StorageException("Invalid private attachment storage path.");
            }
            if (Files.exists(target, LinkOption.NOFOLLOW_LINKS)) {
                verify(target, expectedSha256);
                return false;
            }
            if (Files.isSymbolicLink(source) || !Files.isRegularFile(source, LinkOption.NOFOLLOW_LINKS)) {
                throw new StorageException("The staged attachment is unavailable.");
            }
            verify(source, expectedSha256);
            temporary = Files.createTempFile(root, key.toString(), ".publish");
            privateFile(temporary);
            Files.copy(source, temporary, StandardCopyOption.REPLACE_EXISTING);
            privateFile(temporary);
            verify(temporary, expectedSha256);
            try {
                Files.move(temporary, target, StandardCopyOption.ATOMIC_MOVE);
            } catch (AtomicMoveNotSupportedException e) {
                throw new StorageException("The storage volume does not support atomic publication.", e);
            }
            return true;
        } catch (IOException e) {
            throw new StorageException("The attachment could not be published from private staging storage.", e);
        } finally {
            if (temporary != null) {
                try { Files.deleteIfExists(temporary); } catch (IOException | RuntimeException ignored) { }
            }
        }
    }

    public byte[] read(UUID key, String extension, String expectedSha256) {
        try {
            Path root = rootDirectory();
            Path file = root.resolve(key + extension).normalize();
            if (!file.startsWith(root) || Files.isSymbolicLink(file)
                || !Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS)
                || Files.size(file) > FaultReportImageSanitizer.MAX_OUTPUT_BYTES) {
                throw new StorageException("The private attachment is unavailable.");
            }
            byte[] bytes = Files.readAllBytes(file);
            if (!sha256(bytes).equals(expectedSha256)) {
                throw new StorageException("The private attachment integrity check failed.");
            }
            return bytes;
        } catch (IOException e) {
            throw new StorageException("The private attachment could not be read.", e);
        }
    }

    public void deleteStage(UUID key) {
        try { Files.deleteIfExists(stagingDirectory().resolve(key + ".part")); }
        catch (IOException ignored) { }
    }

    public void deletePublished(UUID key, String extension) {
        try { Files.deleteIfExists(rootDirectory().resolve(key + extension)); }
        catch (IOException ignored) { }
    }

    private Path rootDirectory() throws IOException {
        if (Files.exists(configuredRoot, LinkOption.NOFOLLOW_LINKS)) {
            if (Files.isSymbolicLink(configuredRoot)) {
                throw new StorageException("Attachment storage root must not be a symbolic link.");
            }
            Path root = configuredRoot.toRealPath(LinkOption.NOFOLLOW_LINKS);
            verifyPrivateDirectory(root);
            return root;
        }
        Path parent = configuredRoot.getParent();
        if (parent == null) throw new StorageException("Attachment storage root must be a dedicated directory.");
        Files.createDirectories(parent);
        createPrivateDirectory(configuredRoot);
        Path root = configuredRoot.toRealPath(LinkOption.NOFOLLOW_LINKS);
        verifyPrivateDirectory(root);
        return root;
    }

    private Path stagingDirectory() throws IOException {
        Path root = rootDirectory();
        Path staging = root.resolve(".staging");
        if (Files.exists(staging, LinkOption.NOFOLLOW_LINKS)) {
            if (Files.isSymbolicLink(staging)) {
                throw new StorageException("Attachment staging directory must not be a symbolic link.");
            }
            verifyPrivateDirectory(staging);
        } else {
            createPrivateDirectory(staging);
            verifyPrivateDirectory(staging);
        }
        return staging;
    }

    private void createPrivateDirectory(Path path) throws IOException {
        Set<PosixFilePermission> ownerOnly = Set.of(PosixFilePermission.OWNER_READ,
            PosixFilePermission.OWNER_WRITE, PosixFilePermission.OWNER_EXECUTE);
        FileAttribute<Set<PosixFilePermission>> attribute = PosixFilePermissions.asFileAttribute(ownerOnly);
        try {
            Files.createDirectory(path, attribute);
        } catch (UnsupportedOperationException e) {
            Files.createDirectory(path);
            try { Files.setPosixFilePermissions(path, ownerOnly); }
            catch (UnsupportedOperationException ignored) { }
        } catch (FileAlreadyExistsException e) {
            if (Files.isSymbolicLink(path)) throw new StorageException("Private storage directory cannot be a symbolic link.");
        }
    }

    private void verifyPrivateDirectory(Path path) throws IOException {
        if (Files.isSymbolicLink(path) || !Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) {
            throw new StorageException("Private attachment storage path must be a real directory.");
        }
        try {
            Set<PosixFilePermission> permissions = Files.getPosixFilePermissions(path, LinkOption.NOFOLLOW_LINKS);
            Set<PosixFilePermission> ownerOnly = Set.of(PosixFilePermission.OWNER_READ,
                PosixFilePermission.OWNER_WRITE, PosixFilePermission.OWNER_EXECUTE);
            if (!permissions.containsAll(ownerOnly) || permissions.stream().anyMatch(permission ->
                permission.name().startsWith("GROUP_") || permission.name().startsWith("OTHERS_"))) {
                throw new StorageException("Private attachment directories must be owner-only and writable.");
            }
        } catch (UnsupportedOperationException ignored) {
            // Windows and non-POSIX file systems must be secured with operating-system ACLs.
        }
    }

    private void verify(Path file, String expectedSha256) throws IOException {
        if (Files.isSymbolicLink(file) || !Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS)
            || Files.size(file) > FaultReportImageSanitizer.MAX_OUTPUT_BYTES
            || !sha256(Files.readAllBytes(file)).equals(expectedSha256)) {
            throw new StorageException("The staged attachment integrity check failed.");
        }
    }

    private String sha256(byte[] bytes) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    private void privateFile(Path path) throws IOException {
        try {
            Files.setPosixFilePermissions(path, Set.of(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE));
        } catch (UnsupportedOperationException ignored) {
            // Non-POSIX file systems must enforce equivalent ACLs for the application account.
        }
    }

    public static class StorageException extends RuntimeException {
        public StorageException(String message) { super(message); }
        public StorageException(String message, Throwable cause) { super(message, cause); }
    }
}
