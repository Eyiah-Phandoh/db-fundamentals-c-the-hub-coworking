package org.amalitech.hub.config;

import java.io.IOException;
import java.io.Reader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;
import java.util.Properties;

/**
 * Connection settings for the hub database.
 *
 * <p>Values are read from {@code db.local.properties} in the working directory (gitignored; see
 * {@code db.example.properties} for its shape). Each value can be overridden by an environment
 * variable: {@code HUB_DB_URL}, {@code HUB_DB_USER}, {@code HUB_DB_PASSWORD}.
 */
public record DatabaseConfig(String url, String user, String password) {

    public static final Path DEFAULT_FILE = Path.of("db.local.properties");

    static final String URL_KEY = "db.url";
    static final String USER_KEY = "db.user";
    static final String PASSWORD_KEY = "db.password";

    static final String URL_ENV = "HUB_DB_URL";
    static final String USER_ENV = "HUB_DB_USER";
    static final String PASSWORD_ENV = "HUB_DB_PASSWORD";

    public DatabaseConfig {
        url = requireText(url, URL_KEY, URL_ENV);
        user = requireText(user, USER_KEY, USER_ENV);
        password = requirePassword(password);
    }

    /** Loads settings from {@link #DEFAULT_FILE} and the process environment. */
    public static DatabaseConfig load() {
        return load(DEFAULT_FILE, System.getenv());
    }

    /**
     * Loads settings from the given file (optional) and environment; environment values win.
     *
     * @throws IllegalStateException if a required value is missing or the file cannot be read
     */
    public static DatabaseConfig load(Path file, Map<String, String> environment) {
        Properties fromFile = readIfPresent(file);
        return new DatabaseConfig(
                pick(environment, URL_ENV, fromFile, URL_KEY),
                pick(environment, USER_ENV, fromFile, USER_KEY),
                pick(environment, PASSWORD_ENV, fromFile, PASSWORD_KEY));
    }

    /** Never prints the password. */
    @Override
    public String toString() {
        return "DatabaseConfig[url=" + url + ", user=" + user + ", password=****]";
    }

    private static Properties readIfPresent(Path file) {
        Properties properties = new Properties();
        if (file != null && Files.isRegularFile(file)) {
            try (Reader reader = Files.newBufferedReader(file, StandardCharsets.UTF_8)) {
                properties.load(reader);
            } catch (IOException e) {
                throw new IllegalStateException("Cannot read database settings from " + file, e);
            }
        }
        return properties;
    }

    private static String pick(Map<String, String> environment, String envName, Properties file, String key) {
        String fromEnv = environment.get(envName);
        return (fromEnv != null && !fromEnv.isBlank()) ? fromEnv : file.getProperty(key);
    }

    private static String requireText(String value, String key, String envName) {
        if (value == null || value.isBlank()) {
            return missing(key, envName);
        }
        return value.strip();
    }

    /**
     * Refuses a missing or blank password, like the other settings, but keeps it exactly as given:
     * spaces at either end can be part of a real password, so it is never stripped.
     */
    private static String requirePassword(String value) {
        if (value == null || value.isBlank()) {
            return missing(PASSWORD_KEY, PASSWORD_ENV);
        }
        return value;
    }

    private static String missing(String key, String envName) {
        throw new IllegalStateException("Missing database setting '" + key + "': set it in "
                + DEFAULT_FILE + " or the " + envName + " environment variable");
    }
}
