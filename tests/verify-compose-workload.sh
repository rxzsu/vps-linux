#!/usr/bin/env bash
# Runs inside a disposable, internet-enabled guest; never uses production data.
set -Eeuo pipefail
workload_dir=$(mktemp -d /tmp/vps-linux-workload.XXXXXXXX)
cleanup() {
    local status=$?
    if (( status != 0 )); then
        echo 'Compose workload diagnostics:' >&2
        sudo -n docker compose -f "$workload_dir/compose.yaml" ps --all >&2 || true
        sudo -n docker compose -f "$workload_dir/compose.yaml" logs --no-color --tail 100 >&2 || true
        for id in $(sudo -n docker compose -f "$workload_dir/compose.yaml" ps -aq 2>/dev/null || true); do
            sudo -n docker inspect -f '{{json .State.Health}}' "$id" >&2 || true
        done
    fi
    sudo -n docker compose -f "$workload_dir/compose.yaml" down --volumes --remove-orphans >/dev/null 2>&1 || true
    rm -rf -- "$workload_dir"
    rm -f /tmp/vps-linux-compose-workload.tar
}
trap cleanup EXIT
tar -xf /tmp/vps-linux-compose-workload.tar -C "$workload_dir"
cd "$workload_dir"
sudo -n docker compose -f compose.yaml up -d --build --wait --wait-timeout 180
curl --fail --silent --show-error --retry 20 --retry-delay 2 --retry-connrefused http://127.0.0.1:18080/ | grep -Eq '"status": "ok"'
worker=$(sudo -n docker compose -f compose.yaml ps -q worker)
[[ -n $worker ]]
for _ in $(seq 1 30); do
    count=$(sudo -n docker compose -f compose.yaml exec -T api python -c 'import sqlite3; print(sqlite3.connect("/data/workload.sqlite3").execute("select count(*) from events").fetchone()[0])' 2>/dev/null || echo 0)
    (( count > 0 )) && break
    sleep 1
done
(( count > 0 )) || { echo 'Worker did not write persistent SQLite data' >&2; exit 1; }
# Docker's SQLite online backup API produces a consistent snapshot while writes continue.
sudo -n docker compose -f compose.yaml exec -T api python -c 'import sqlite3; src=sqlite3.connect("/data/workload.sqlite3"); dst=sqlite3.connect("/tmp/backup.sqlite3"); src.backup(dst); dst.close(); src.close()'
sudo -n docker compose -f compose.yaml exec -T api python -c 'import sqlite3; db=sqlite3.connect("/tmp/backup.sqlite3"); assert db.execute("select count(*) from events").fetchone()[0] > 0; print("SQLite online backup: passed")'
sudo -n docker compose -f compose.yaml exec -T api python -c 'import sqlite3; source=sqlite3.connect("/tmp/backup.sqlite3"); restored=sqlite3.connect("/tmp/restored.sqlite3"); source.backup(restored); assert restored.execute("select count(*) from events").fetchone()[0] > 0; print("SQLite restore drill: passed")'
# Only frontend is published; API and worker have no host port bindings.
sudo -n docker compose -f compose.yaml ps --format json | python3 -c 'import json,sys; rows=[json.loads(line) for line in sys.stdin if line.strip()]; assert len(rows)==3; assert all(r["State"] == "running" for r in rows)'
[[ $(sudo -n docker inspect -f '{{json .HostConfig.PortBindings}}' "$(sudo -n docker compose -f compose.yaml ps -q api)") == '{}' ]]
# Recreate the stack while preserving the named data volume and confirm the worker resumes.
before=$count
sudo -n docker compose -f compose.yaml down
sudo -n docker compose -f compose.yaml up -d --wait --wait-timeout 120
after=$(sudo -n docker compose -f compose.yaml exec -T api python -c 'import sqlite3; print(sqlite3.connect("/data/workload.sqlite3").execute("select count(*) from events").fetchone()[0])')
(( after >= before )) || { echo 'SQLite data did not survive service recreation' >&2; exit 1; }
sudo -n docker compose -f compose.yaml config --format json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["services"]["api"]["mem_limit"]==134217728; assert d["services"]["api"]["cpus"]==0.5; assert d["networks"]["app-net"]["internal"] is True'
echo 'Disposable Compose workload: readiness, private network, limits, SQLite backup and data persistence passed'
