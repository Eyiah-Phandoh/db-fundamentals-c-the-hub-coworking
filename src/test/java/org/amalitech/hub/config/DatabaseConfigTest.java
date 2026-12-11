package org.amalitech.hub.config;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class DatabaseConfigTest {

    @TempDir
    Path dir;

    private Path file(String content) throws IOException {
        return Files.writeString(dir.resolve("db.local.properties"), content);
    }

    @Test
    void readsAllValuesFromTheFile() throws IOException {
        Path file = file("db.url=jdbc:postgresql://db:5432/hub\ndb.user=alice\ndb.password=s3cret\n");

        DatabaseConfig config = DatabaseConfig.load(file, Map.of());

        assertEquals("jdbc:postgresql://db:5432/hub", config.url());
        assertEquals("alice", config.user());
        assertEquals("s3cret", config.password());
    }

    @Test
    void environmentVariablesOverrideTheFile() throws IOException {
        Path file = file("db.url=jdbc:postgresql://file/hub\ndb.user=from-file\ndb.password=file-pw\n");

        DatabaseConfig config = DatabaseConfig.load(file, Map.of(
                "HUB_DB_URL", "jdbc:postgresql://env/hub",
                "HUB_DB_PASSWORD", "env-pw"));

        assertEquals("jdbc:postgresql://env/hub", config.url());
        assertEquals("from-file", config.user(), "a value with no environment override comes from the file");
        assertEquals("env-pw", config.password());
    }

    @Test
    void worksFromEnvironmentAloneWhenThereIsNoFile() {
        DatabaseConfig config = DatabaseConfig.load(dir.resolve("absent.properties"), Map.of(
                "HUB_DB_URL", "jdbc:postgresql://env/hub",
                "HUB_DB_USER", "bob",
                "HUB_DB_PASSWORD", "pw"));

        assertEquals("bob", config.user());
    }

    @Test
    void aMissingSettingFailsAndNamesTheFileKeyAndVariable() throws IOException {
        Path file = file("db.url=jdbc:postgresql://db/hub\ndb.password=pw\n");

        IllegalStateException e = assertThrows(IllegalStateException.class,
                () -> DatabaseConfig.load(file, Map.of()));

        assertTrue(e.getMessage().contains("db.user"), e.getMessage());
        assertTrue(e.getMessage().contains("HUB_DB_USER"), e.getMessage());
    }

    @Test
    void aMissingPasswordFails() throws IOException {
        Path file = file("db.url=jdbc:postgresql://db/hub\ndb.user=alice\n");

        IllegalStateException e = assertThrows(IllegalStateException.class,
                () -> DatabaseConfig.load(file, Map.of()));

        assertTrue(e.getMessage().contains("HUB_DB_PASSWORD"), e.getMessage());
    }

    @Test
    void aBlankPasswordIsRefusedLikeAMissingOne() throws IOException {
        Path file = file("db.url=jdbc:postgresql://db/hub\ndb.user=alice\ndb.password=   \n");

        IllegalStateException e = assertThrows(IllegalStateException.class,
                () -> DatabaseConfig.load(file, Map.of()));

        assertTrue(e.getMessage().contains("db.password"), e.getMessage());
        assertThrows(IllegalStateException.class,
                () -> new DatabaseConfig("jdbc:postgresql://db/hub", "alice", ""));
    }

    @Test
    void aPasswordIsKeptExactlyAsGivenIncludingSpacesAtTheEnds() {
        DatabaseConfig config = DatabaseConfig.load(dir.resolve("absent.properties"), Map.of(
                "HUB_DB_URL", "jdbc:postgresql://env/hub",
                "HUB_DB_USER", "bob",
                "HUB_DB_PASSWORD", " pass word "));

        assertEquals(" pass word ", config.password());
    }

    @Test
    void toStringNeverShowsThePassword() {
        DatabaseConfig config = new DatabaseConfig("jdbc:postgresql://db/hub", "alice", "s3cret");

        assertFalse(config.toString().contains("s3cret"), config.toString());
    }
}
