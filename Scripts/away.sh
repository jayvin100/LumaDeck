#!/bin/bash
# Private, pinned arm64 toolchain. Nothing is installed into the system.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.deps"
sdk="$root/toolchain"
mkdir -p "$sdk" "$root/native/lib"
export GOTOOLCHAIN=local GOENV=off GOPATH="$root/gopath" GOCACHE="$root/gocache"
export PATH="$sdk/go/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=27.2
if [[ ! -x "$sdk/go/bin/go" ]]; then
  temp="$(mktemp -d "$sdk/install.XXXXXX")"
  trap 'rm -rf "$temp"' EXIT
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    https://go.dev/dl/go1.26.12.darwin-arm64.tar.gz -o "$temp/go.tar.gz"
  echo "8b4ad658d0e26c675a8ea1577dd19720e0abaa71d1b74745fb780e271889674d  $temp/go.tar.gz" | shasum -a 256 -c -
  tar xzf "$temp/go.tar.gz" -C "$temp"
  mv "$temp/go" "$sdk/go"
  rm -rf "$temp"
  trap - EXIT
fi
test "$(go version)" = 'go version go1.26.12 darwin/arm64'
cd Away
# Add a single status method in an isolated copy of the verified module.
# The module cache stays read-only. Build and race tests use the same copy.
go mod download golang.zx2c4.com/wireguard
go mod verify
module=golang.zx2c4.com/wireguard
sourceDir="$(go list -mod=readonly -m -f '{{.Dir}}' "$module")"
test -f "$sourceDir/device/timers.go"
stage="$(mktemp -d "$root/wireguard.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
cp -R "$sourceDir" "$stage/wireguard"
chmod -R u+w "$stage/wireguard"
cp ../Scripts/wireguard-status.go "$stage/wireguard/device/lumadeck_status.go"
cp go.mod go.sum "$stage/"
go mod edit -modfile="$stage/go.mod" -replace="$module=$stage/wireguard"
case "${1:-build}" in
  build)
    go build -modfile="$stage/go.mod" -p 4 -mod=readonly -buildvcs=false -trimpath -buildmode=c-archive -o "$root/native/lib/libaway.a" .
    ;;
  test) go test -modfile="$stage/go.mod" -p 4 -mod=readonly -timeout 45s ./... ;;
  race) go test -modfile="$stage/go.mod" -race -p 4 -mod=readonly -timeout 90s ./... ;;
  *) exit 2 ;;
esac
