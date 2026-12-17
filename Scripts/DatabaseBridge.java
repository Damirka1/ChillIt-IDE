import java.io.*;
import java.nio.charset.StandardCharsets;
import java.sql.*;
import java.util.*;
import java.util.concurrent.*;

/**
 * Private stdin/stdout transport used by JDBCSession. One worker owns the
 * connection. The reader remains available to cancel a blocking statement.
 */
public final class DatabaseBridge {
    private Connection db;
    private volatile Statement running;
    private boolean readOnly;
    private boolean transaction;
    private boolean maria;
    private int timeout;
    private static final int MAX_BYTES = 16 * 1024 * 1024;

    public static void main(String[] args) throws Exception {
        var input = new DataInputStream(new BufferedInputStream(System.in));
        var output = new DataOutputStream(new BufferedOutputStream(System.out));
        System.setOut(System.err);
        var bridge = new DatabaseBridge();
        var worker = Executors.newSingleThreadExecutor();
        try {
            while (true) {
                int count = input.readInt();
                if (count < 1 || count > 1_000_000) throw new IOException("Invalid field count");
                String[] fields = new String[count];
                for (int i = 0; i < count; i++) {
                    int length = input.readInt();
                    if (length == -1) continue;
                    if (length < 0 || length > MAX_BYTES) throw new IOException("Invalid field size");
                    byte[] bytes = new byte[length];
                    input.readFully(bytes);
                    fields[i] = new String(bytes, StandardCharsets.UTF_8);
                }
                if ("cancel".equals(fields[0])) {
                    Statement current = bridge.running;
                    if (current != null) try { current.cancel(); } catch (SQLException ignored) {}
                } else {
                    worker.execute(() -> bridge.reply(fields, output));
                }
            }
        } catch (EOFException ignored) {
            // The IDE closed the session or exited.
        } finally {
            worker.execute(() -> {
                if (bridge.db != null) try {
                    if (!bridge.db.getAutoCommit()) bridge.db.rollback();
                    bridge.db.close();
                } catch (SQLException ignored) {}
            });
            worker.shutdown();
            if (!worker.awaitTermination(5, TimeUnit.SECONDS)) System.exit(1);
        }
    }

    private void reply(String[] fields, DataOutputStream out) {
        StringBuilder json = new StringBuilder("{");
        try {
            switch (fields[0]) {
                case "open" -> open(fields);
                case "tables" -> tables(json);
                case "query" -> query(json, fields[2], Integer.parseInt(fields[1]));
                case "apply" -> apply(fields);
                case "manual" -> {
                    boolean manual = Boolean.parseBoolean(fields[1]);
                    if (!manual && transaction) throw new SQLException("Commit or roll back first.");
                    db.setAutoCommit(!manual);
                }
                case "commit", "rollback" -> {
                    if (!db.getAutoCommit()) {
                        if (fields[0].equals("commit")) db.commit();
                        else db.rollback();
                    }
                    transaction = false;
                }
                default -> throw new SQLException("Unsupported JDBC command.");
            }
        } catch (Exception error) {
            json.setLength(1);
            String message = error.getMessage();
            if (fields[0].equals("open") && !fields[6].isEmpty() && message != null)
                message = message.replace(fields[6], "***");
            quote(json.append("\"error\":"), message == null ? "JDBC error" : message).append(',');
        } finally {
            running = null;
        }
        json.append("\"transaction\":").append(transaction).append('}');
        var bytes = json.toString().getBytes(StandardCharsets.UTF_8);
        try {
            out.writeInt(bytes.length);
            out.write(bytes);
            out.flush();
        } catch (IOException failure) {
            System.exit(1);
        }
    }

    private void open(String[] f) throws SQLException {
        String host = f[2];
        int port = Integer.parseInt(f[3]);
        String name = f[4];
        if (!host.matches("[a-zA-Z0-9._-]+|\\[[a-fA-F0-9:]+\\]") || port < 1 || port > 65535)
            throw new SQLException("Invalid database host or port.");
        boolean tls = Boolean.parseBoolean(f[7]);
        readOnly = Boolean.parseBoolean(f[8]);
        timeout = Integer.parseInt(f[9]);
        DriverManager.setLoginTimeout(timeout);
        Properties props = new Properties();
        props.setProperty("user", f[5]);
        props.setProperty("password", f[6]);
        String address = host + ":" + port;
        String url;
        switch (f[1]) {
            case "PostgreSQL" -> {
                url = "jdbc:postgresql://" + address + "/" +
                    java.net.URLEncoder.encode(name, StandardCharsets.UTF_8).replace("+", "%20");
                props.setProperty("sslmode", tls ? "verify-full" : "disable");
                props.setProperty("stringtype", "unspecified");
                props.setProperty("connectTimeout", f[9]);
                props.setProperty("readOnlyMode", "always");
            }
            case "SQL Server" -> {
                url = "jdbc:sqlserver://" + address;
                if (!name.isEmpty()) props.setProperty("databaseName", name);
                props.setProperty("encrypt", String.valueOf(tls));
                props.setProperty("trustServerCertificate", "false");
                props.setProperty("loginTimeout", f[9]);
            }
            case "MySQL", "MariaDB" -> {
                maria = true;
                if (name.matches(".*[?&;#/\\\\%].*")) throw new SQLException("Invalid database name.");
                url = "jdbc:mariadb://" + address + "/" + name;
                props.setProperty("sslMode", tls ? "verify-full" : "disable");
                props.setProperty("connectTimeout", String.valueOf(timeout * 1000));
                props.setProperty("allowLocalInfile", "false");
            }
            default -> throw new SQLException("Unknown database type.");
        }
        db = DriverManager.getConnection(url, props);
        if (readOnly) db.setReadOnly(true);
    }

    private void tables(StringBuilder json) throws SQLException {
        DatabaseMetaData md = db.getMetaData();
        String catalog = db.getCatalog();
        List<String[]> tables = new ArrayList<>();
        if (!db.getAutoCommit()) transaction = true;
        try (var rs = md.getTables(catalog, null, "%", new String[]{"TABLE", "VIEW"})) {
            while (rs.next()) {
                String schema = rs.getString("TABLE_SCHEM");
                if (schema != null && Set.of("information_schema", "pg_catalog", "sys").contains(schema.toLowerCase(Locale.ROOT))) continue;
                if (tables.size() >= 5000) throw new SQLException("Too many tables. Select a smaller database.");
                tables.add(new String[]{rs.getString("TABLE_CAT"), schema, rs.getString("TABLE_NAME"), rs.getString("TABLE_TYPE")});
            }
        }
        json.append("\"tables\":[");
        boolean first = true;
        for (String[] t : tables) {
            if (!first) json.append(',');
            first = false;
            String schema = maria ? t[0] : t[1];
            quote(json.append("{\"schema\":"), schema == null ? "" : schema);
            quote(json.append(",\"name\":"), t[2]);
            boolean view = "VIEW".equalsIgnoreCase(t[3]);
            json.append(",\"isView\":").append(view).append(",\"columns\":[");
            Set<String> keys = new HashSet<>();
            if (!view) try (var pk = md.getPrimaryKeys(t[0], t[1], t[2])) {
                while (pk.next()) keys.add(pk.getString("COLUMN_NAME"));
            }
            try (var columns = md.getColumns(t[0], t[1], t[2], "%")) {
                boolean firstColumn = true;
                while (columns.next()) {
                    // JDBC treats '_' and '%' in table names as wildcard patterns.
                    if (!Objects.equals(t[1], columns.getString("TABLE_SCHEM"))
                            || !t[2].equals(columns.getString("TABLE_NAME"))) continue;
                    if (!firstColumn) json.append(',');
                    firstColumn = false;
                    String col = columns.getString("COLUMN_NAME");
                    quote(json.append("{\"name\":"), col);
                    quote(json.append(",\"type\":"), columns.getString("TYPE_NAME"));
                    json.append(",\"primaryKey\":").append(keys.contains(col))
                        .append(",\"nullable\":").append(columns.getInt("NULLABLE") != DatabaseMetaData.columnNoNulls)
                        .append('}');
                    if (json.length() > MAX_BYTES) throw new SQLException("Schema too large.");
                }
            }
            json.append("]}");
        }
        json.append("],");
    }

    private void query(StringBuilder json, String sql, int limit) throws SQLException {
        json.append("\"results\":[");
        if (!db.getAutoCommit()) transaction = true;
        try (Statement stmt = db.createStatement()) {
            running = stmt;
            stmt.setQueryTimeout(timeout);
            stmt.setMaxRows(limit + 1);
            stmt.setFetchSize(Math.min(200, limit));
            boolean rows = stmt.execute(sql);
            int resultIndex = 0;
            while (rows || stmt.getUpdateCount() != -1) {
                if (resultIndex++ > 0) json.append(',');
                if (rows) {
                    try (ResultSet result = stmt.getResultSet()) { result(json, result, limit); }
                } else {
                    json.append("{\"columns\":[],\"rows\":[],\"lossy\":false,\"truncated\":false,\"affected\":")
                        .append(stmt.getUpdateCount()).append('}');
                }
                rows = stmt.getMoreResults();
            }
        }
        json.append("],");
    }

    private void result(StringBuilder json, ResultSet rs, int limit) throws SQLException {
        var md = rs.getMetaData();
        int count = md.getColumnCount();
        json.append("{\"columns\":[");
        for (int i = 1; i <= count; i++) {
            if (i > 1) json.append(',');
            quote(json, md.getColumnLabel(i));
        }
        json.append("],\"rows\":[");
        int rows = 0;
        boolean truncated = false;
        boolean lossy = false;
        while (rs.next()) {
            if (rows >= limit || json.length() > MAX_BYTES) {
                truncated = true;
                break;
            }
            if (rows++ > 0) json.append(',');
            json.append('[');
            for (int i = 1; i <= count; i++) {
                if (i > 1) json.append(',');
                String value;
                switch (md.getColumnType(i)) {
                    case Types.BLOB, Types.BINARY, Types.VARBINARY, Types.LONGVARBINARY -> {
                        try (var bytes = rs.getBinaryStream(i)) { value = bytes == null ? null : "<BLOB>"; }
                        catch (IOException e) { throw new SQLException(e); }
                        lossy = true;
                    }
                    default -> value = rs.getString(i);
                }
                if (value != null && value.length() > 262144) {
                    value = value.substring(0, 262144) + "…";
                    lossy = true;
                }
                quote(json, value);
                if (json.length() > MAX_BYTES * 1.1) throw new SQLException("Result row too large.");
            }
            json.append(']');
        }
        json.append("],\"truncated\":").append(truncated).append(",\"lossy\":").append(lossy).append('}');
    }

    private void apply(String[] fields) throws SQLException {
        if (readOnly) throw new SQLException("Read-only connection.");
        boolean auto = db.getAutoCommit();
        // A nontransactional table engine cannot guarantee rollback.
        if (maria) {
            try (var s = db.createStatement();
                 var rs = s.executeQuery("SELECT 1 FROM information_schema.tables WHERE table_schema=DATABASE() "
                     + "AND table_type='BASE TABLE' AND engine <> 'InnoDB' LIMIT 1")) {
                if (rs.next()) throw new SQLException("Grid edits require InnoDB tables.");
            }
        }
        if (auto) db.setAutoCommit(false);
        else transaction = true;
        Savepoint point = auto ? null : db.setSavepoint();
        try {
            for (int i = 1; i < fields.length;) {
                try (PreparedStatement stmt = db.prepareStatement(fields[i++])) {
                    running = stmt;
                    stmt.setQueryTimeout(timeout);
                    int count = Integer.parseInt(fields[i++]);
                    for (int j = 1; j <= count; j++) stmt.setString(j, fields[i++]);
                    if (stmt.executeUpdate() != 1) throw new SQLException("Row changed. Refresh the table.");
                }
            }
            if (auto) db.commit();
        } catch (SQLException error) {
            if (auto) db.rollback();
            else db.rollback(point);
            throw error;
        } finally {
            if (auto) db.setAutoCommit(true);
        }
    }

    private static StringBuilder quote(StringBuilder out, String value) {
        if (value == null) return out.append("null");
        out.append('"');
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            if (c == '"' || c == '\\') out.append('\\').append(c);
            else if (c < 32) out.append(String.format("\\u%04x", (int)c));
            else out.append(c);
        }
        return out.append('"');
    }
}
