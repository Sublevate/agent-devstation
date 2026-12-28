#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d /tmp/devstation-sdks.XXXXXX)

python3 -m pip --version
python --version
pip3 --version
python3 -c 'import ssl; print(ssl.OPENSSL_VERSION)'
node -e 'if (process.arch !== "x64" && process.arch !== "arm64") process.exit(1)'
npm --version
npx --version
pnpm --version
[[ $(pnpm_config_store_dir="$work/pnpm-store" pnpm store path) == "$work/pnpm-store/"* ]]
node <<'JS'
const assert = require("node:assert/strict");
const choose = require("/usr/local/lib/agent-devstation/resolve-node-tools.cjs");
const metadata = {
  "dist-tags": {latest: "12.2.3"},
  versions: {
    "11.9.0": {engines: {node: ">=18"}},
    "11.10.0": {engines: {node: ">=20"}},
    "11.12.0": {engines: {node: ">=20"}, deprecated: "withdrawn"},
    "12.0.0-rc.1": {engines: {node: ">=18"}},
    "12.2.3": {engines: {node: "^22.22.2 || ^24.15.0 || >=26.0.0"}},
    "13.0.0": {engines: {node: ">=18"}},
  },
};
assert.equal(choose(metadata, "24.0.1"), "11.10.0");
assert.equal(choose(metadata, "22.22.2"), "12.2.3");
assert.equal(choose(metadata, "26.0.1"), "12.2.3");
assert.equal(choose(metadata, "18.4.0"), "11.9.0");
assert.throws(() => choose(metadata, "16.0.0"), /No compatible/);
JS
if command -v corepack >/dev/null 2>&1; then
  corepack --version
fi

dotnet new console --output "$work/dotnet" --no-restore >/dev/null
dotnet restore "$work/dotnet" --ignore-failed-sources >/dev/null
dotnet run --project "$work/dotnet" --no-restore | grep -qx 'Hello, World!'
(
  cd "$work/dotnet"
  echo '{"sdk":{"version":"99.0.100","rollForward":"disable"}}' > global.json
  # A project may require an unavailable SDK. The workstation still has .NET 10.
  if dotnet --version >/dev/null 2>&1; then exit 1; fi
  devstation sdk list | grep -E '^dotnet +10[.]'
)

printf '%s\n' 'class Smoke { public static void main(String[] args) { System.out.println("java ok"); } }' > "$work/Smoke.java"
javac "$work/Smoke.java"
java -cp "$work" Smoke | grep -qx 'java ok'

printf '%s\n' 'package main' 'import "fmt"' 'func main() { fmt.Println("go ok") }' > "$work/main.go"
gofmt -w "$work/main.go"
go run "$work/main.go" | grep -qx 'go ok'
[[ -z "$(gofmt -l "$work/main.go")" ]]

cargo new --quiet --bin "$work/rust"
cargo run --quiet --offline --manifest-path "$work/rust/Cargo.toml" | grep -qx 'Hello, world!'
rustup show active-toolchain

printf '%s\n' 'All selected SDKs compiled or ran a small program.'
