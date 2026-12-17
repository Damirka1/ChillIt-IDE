"""Run the JDBC bridge against a newly initialized loopback PostgreSQL cluster.

Usage: python Scripts/test-database-bridge.py --pg-bin path/to/postgres/bin \
    --driver path/to/postgresql-42.7.15.jar [--java path/to/java]
Requires javac >= 17. No existing cluster, network downloads or user credentials.
"""
import argparse
import hashlib
import json
from pathlib import Path
import secrets
import socket
import struct
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def run(*args):
    subprocess.run(args, check=True, timeout=60, creationflags=NO_WINDOW)


def send(process, *fields):
    packet = bytearray(struct.pack(">i", len(fields)))
    for value in fields:
        if value is None:
            packet += struct.pack(">i", -1)
        else:
            data = value.encode()
            packet += struct.pack(">i", len(data)) + data
    process.stdin.write(packet)
    process.stdin.flush()


def read(process):
    count = struct.unpack(">i", process.stdout.read(4))[0]
    assert 0 < count <= 64 * 1024 * 1024
    return json.loads(process.stdout.read(count))


def request(process, *fields):
    send(process, *fields)
    result = read(process)
    assert "error" not in result, result
    return result


def check(process, port, password):
    request(process, "open", "PostgreSQL", "127.0.0.1", str(port), "postgres",
            "chillit_test", password, "false", "false", "10")
    request(process, "query", "50", "CREATE TABLE test_users (id INT PRIMARY KEY, name TEXT)")
    metadata = request(process, "tables")
    table = next(t for t in metadata["tables"] if t["name"] == "test_users")
    assert table["columns"][0]["primaryKey"]
    name = "Дамир '\"🚀\n"
    insert = "INSERT INTO test_users VALUES (?, ?)"
    request(process, "apply", insert, "2", "1", name, insert, "2", "2", None)
    select = "SELECT * FROM test_users ORDER BY id"
    expected = [["1", name], ["2", None]]
    assert request(process, "query", "50", select)["results"][0]["rows"] == expected
    page = request(process, "query", "1", select)["results"][0]
    assert page["truncated"] and page["rows"] == expected[:1]
    send(process, "apply", insert, "2", "3", "test", "DELETE FROM test_users WHERE id=?", "1", "4")
    assert "error" in read(process)
    assert request(process, "query", "50", select)["results"][0]["rows"] == expected
    request(process, "manual", "true")
    assert request(process, "query", "1", "DELETE FROM test_users")["transaction"]
    assert not request(process, "rollback")["transaction"]
    assert request(process, "query", "50", select)["results"][0]["rows"] == expected
    request(process, "commit")
    request(process, "manual", "false")
    start = time.monotonic()
    send(process, "query", "10", "SELECT pg_sleep(8)")
    time.sleep(0.25)
    send(process, "cancel")
    assert "error" in read(process)
    assert time.monotonic() - start < 5
    assert request(process, "query", "1", "SELECT 42")["results"][0]["rows"] == [["42"]]


def main():
    import os
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pg-bin", required=True, type=Path)
    parser.add_argument("--driver", required=True, type=Path)
    parser.add_argument("--java", default="java")
    args = parser.parse_args()
    if hashlib.sha256(args.driver.read_bytes()).hexdigest() != "9776fca62dfc84f312d5c1aff9791f6f3cf56d518a8eca4a3a8dca7a95ef8881":
        raise ValueError("Expected pgJDBC 42.7.15")
    with tempfile.TemporaryDirectory(dir=ROOT / ".build") as folder:
        root = Path(folder)
        data = root / "pgdata"
        password = secrets.token_hex(32)
        secret = root / "pw"
        secret.write_text(password, encoding="ascii")
        run("javac", "--release", "17", "-encoding", "UTF-8", "-d", root, ROOT / "Scripts/DatabaseBridge.java")
        run(args.pg_bin / "initdb", "-U", "chillit_test", "-D", data, "--auth=scram-sha-256",
            "--encoding=UTF8", "--locale=C", "--no-sync", "--pwfile", secret)
        secret.unlink()
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        pg_ctl = args.pg_bin / "pg_ctl"
        run(pg_ctl, "-D", data, "-l", root / "pg.log", "-o",
            f"-h 127.0.0.1 -p {port} -c unix_socket_directories=", "-w", "start")
        try:
            process = subprocess.Popen([args.java, "-cp", str(root) + os.pathsep + str(args.driver),
                                        "DatabaseBridge"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                       creationflags=NO_WINDOW)
            try:
                check(process, port, password)
            finally:
                process.stdin.close()
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                process.stdout.close()
        finally:
            run(pg_ctl, "-D", data, "-m", "fast", "-w", "stop")
    print("DatabaseBridge PostgreSQL tests passed")


if __name__ == "__main__":
    main()
