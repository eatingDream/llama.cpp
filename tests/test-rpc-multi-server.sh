#!/usr/bin/env bash
set -euo pipefail

server=$1
client=$2
port_a=$((40000 + $$ % 10000))
port_b=$((port_a + 1))
port_c=$((port_a + 2))
port_d=$((port_a + 3))
endpoint_a="127.0.0.1:${port_a}"
endpoint_b="127.0.0.1:${port_b}"
endpoint_c="127.0.0.1:${port_c}"
endpoint_d="127.0.0.1:${port_d}"
test_dir=$(mktemp -d)

cleanup() {
    kill "${pid_a:-}" "${pid_b:-}" "${pid_c:-}" "${pid_d:-}" 2>/dev/null || true
    rm -rf "$test_dir"
}
trap cleanup EXIT

wait_for_port() {
    local port=$1
    for _ in {1..2400}; do
        if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
            exec 3>&-
            exec 3<&-
            return 0
        fi
        sleep 0.05
    done
    return 1
}

expect_cli_fail() {
    if "$@" >"$test_dir/cli-err.log" 2>&1; then
        echo "expected failure for: $*" >&2
        cat "$test_dir/cli-err.log" >&2
        exit 1
    fi
}

# verify invalid --mem arguments fail cleanly
expect_cli_fail "$server" --device CPU --mem -1
expect_cli_fail "$server" --device CPU --mem abc
expect_cli_fail "$server" --device CPU --mem ""
expect_cli_fail "$server" --device CPU --mem 64,
expect_cli_fail "$server" --device CPU --mem 64,128
expect_cli_fail "$server" --device CPU --mem 99999999999999999999
expect_cli_fail "$server" --device CPU --mem

# the TOP_K alloc size check needs a device whose alloc size depends on src0, e.g. Metal
dev="${TEST_RPC_DEVICE:-CPU}"
"$server" --device "$dev" --host 127.0.0.1 --port "$port_a" >"$test_dir/server-a.log" 2>&1 &
pid_a=$!
"$server" --device CPU --host 127.0.0.1 --port "$port_b" >"$test_dir/server-b.log" 2>&1 &
pid_b=$!
"$server" --device "$dev,$dev" --mem 0,64 --host 127.0.0.1 --port "$port_c" >"$test_dir/server-c.log" 2>&1 &
pid_c=$!
"$server" --device "$dev,$dev" --mem 32 --host 127.0.0.1 --port "$port_d" >"$test_dir/server-d.log" 2>&1 &
pid_d=$!
wait_for_port "$port_a"
wait_for_port "$port_b"
wait_for_port "$port_c"
wait_for_port "$port_d"

"$client" "$endpoint_a" "$endpoint_b" "$endpoint_c" "$endpoint_d"

if grep -q "has a data pointer but no buffer" "$test_dir/server-b.log"; then
    cat "$test_dir/server-b.log"
    exit 1
fi

if ! grep -q "limit: 64 MiB" "$test_dir/server-c.log"; then
    cat "$test_dir/server-c.log"
    exit 1
fi
