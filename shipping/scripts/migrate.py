"""Offline, repeatable import into Shipping PostgreSQL. Only Docker and Python 3 required."""
import argparse
import json
import sqlite3
from contextlib import closing
import subprocess
from pathlib import Path

SQL = Path(__file__).resolve().parents[1] / "src/main/resources"
TABLES = {
    "shipments": "id,order_id,recipient_name,address,city,tracking_number,status,created_at,updated_at",
    "processed_messages": "message_id,order_id,processed_at",
}


def mysql_rows(container):
    # All fields are hex-encoded to preserve tabs, accents and line breaks.
    queries = ["START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY;",
               "SELECT COUNT(*) FROM shipment_event_outbox;"]
    for name, columns in TABLES.items():
        values = ",".join("HEX(" + col + ")" for col in columns.split(","))
        queries.append(f"SELECT '{name}',{values} FROM {name};")
    queries.append("COMMIT;")
    output = subprocess.run(["docker", "exec", "-i", container, "sh", "-c",
        'MYSQL_PWD="$MYSQL_PASSWORD" exec mysql --batch --raw --skip-column-names -u "$MYSQL_USER" "$MYSQL_DATABASE"'],
        input="\n".join(queries), capture_output=True, text=True, check=True).stdout.splitlines()
    if not output or output[0] != "0":
        raise RuntimeError("Drain the MySQL outbox before migration. No changes made.")
    for line in output[1:]:
        table, *fields = line.split("\t")
        yield table, tuple(bytes.fromhex(value).decode("utf-8") for value in fields)


def sqlite_rows(path):
    with closing(sqlite3.connect(path.resolve(strict=True).as_uri() + "?mode=ro", uri=True)) as source:
        source.row_factory = sqlite3.Row
        for row in source.execute("SELECT * FROM shipments"):
            if "order_id" in row.keys():
                yield "shipments", tuple(row[col] for col in TABLES["shipments"].split(","))
            else:
                address = json.loads(row["address"])
                yield "shipments", (row["id"], row["orderId"], address["name"], address["address"],
                                    address["city"], row["trackingNumber"], row["status"],
                                    row["createdAt"], row["updatedAt"])


def migrate(rows, target):
    statements = ["BEGIN;", (SQL / "schema.sql").read_text(), (SQL / "outbox.sql").read_text()]
    for name in TABLES:
        statements.append(f"CREATE TEMP TABLE src_{name} (LIKE {name} INCLUDING ALL) ON COMMIT DROP;")
    for name, fields in rows:
        columns = TABLES[name]
        if len(fields) != len(columns.split(",")) or None in fields:
            raise ValueError("Unexpected source columns")
        values = ",".join("convert_from(decode('" + str(x).encode().hex() + "','hex'),'UTF8')" for x in fields)
        statements.append(f"INSERT INTO src_{name} ({columns}) VALUES ({values});")
    for name, columns in TABLES.items():
        statements.append(f"""
        WITH added AS (INSERT INTO {name} ({columns}) SELECT {columns} FROM src_{name}
          ON CONFLICT DO NOTHING RETURNING 1)
        SELECT '{name}', (SELECT count(*) FROM src_{name}) AS source_rows, count(*) AS inserted FROM added;
        DO $$ BEGIN
          IF EXISTS (SELECT {columns} FROM src_{name} EXCEPT SELECT {columns} FROM {name})
          THEN RAISE EXCEPTION 'Inconsistent {name} import'; END IF;
        END $$;""")
    statements.append("COMMIT;")
    result = subprocess.run(["docker", "exec", "-i", target, "sh", "-c",
        'exec psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'],
        input="\n".join(statements).encode(), capture_output=True)
    if result.returncode:
        raise RuntimeError("Import rolled back. Check source conflicts, constraints and target availability.")
    print(result.stdout.decode())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--sqlite", type=Path)
    source.add_argument("--mysql-container")
    parser.add_argument("--target", default="shipping-shipping-pg-1")
    args = parser.parse_args()
    migrate(sqlite_rows(args.sqlite) if args.sqlite else mysql_rows(args.mysql_container), args.target)
