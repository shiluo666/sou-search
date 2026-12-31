#!/bin/bash
# 在既有 build-proxy workflow 的 macOS runner 内、Xcode 编译 MihomoTunnel 前
# 编裁剪版 Libmihomo.xcframework（不新增 workflow 文件）。
set -euo pipefail
exec > >(tee /tmp/libmihomo-build.log) 2>&1
trap 'echo "::error::libmihomo build failed: $(tail -5 /tmp/libmihomo-build.log | tr "\n" " | ")"' ERR
echo "::notice::diagnostic: build phase reached, xcode $(xcodebuild -version | head -1)"
cd "$(dirname "$0")"
if [ -d Libmihomo.xcframework ]; then echo "Libmihomo already built"; exit 0; fi
export PATH="/opt/homebrew/bin:/usr/local/bin:/opt/hostedtoolcache/go/bin:$PATH"
if ! command -v go >/dev/null; then
  GO_BIN=$(ls -d /opt/hostedtoolcache/go/*/arm64/bin /opt/hostedtoolcache/go/*/x64/bin 2>/dev/null | tail -1 || true)
  [ -n "$GO_BIN" ] && export PATH="$GO_BIN:$PATH"
fi
if ! command -v go >/dev/null; then
  ARCH=$(uname -m); [ "$ARCH" = "x86_64" ] && ARCH=amd64
  curl -fsSL "https://go.dev/dl/go1.24.11.darwin-$ARCH.tar.gz" -o /tmp/go.tgz
  mkdir -p /tmp/goroot && tar -xzf /tmp/go.tgz -C /tmp/goroot --strip-components=1
  export PATH="/tmp/goroot/bin:$PATH"
fi
SDK0=$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)
if [ -n "$SDK0" ]; then swiftc -sdk "$SDK0" -target arm64-apple-ios16.2 -typecheck ../ProxyTest/*.swift 2>/tmp/swift-early.txt || echo "::error::ProxyTest swift early: $(head -c 2500 /tmp/swift-early.txt | tr '\n' '|')"; fi
export GOPATH="$PWD/gopath" GOCACHE="$PWD/gocache" TMPDIR="$PWD/tmp"
mkdir -p "$TMPDIR" "$GOPATH"
go version
if [ ! -d src ]; then
  git clone --depth 1 --branch v1.19.36 https://github.com/MetaCubeX/mihomo.git src
fi
python3 trim.py src
for f in src/adapter/parser.go src/adapter/outbound/options.go; do
  grep -q fuyao_trim "$f" || { printf '//go:build !fuyao_trim\n\n' > /tmp/tagged.go && cat "$f" >> /tmp/tagged.go && mv /tmp/tagged.go "$f"; }
done
cp overlay/adapter/parser_trim.go src/adapter/parser_trim.go
cp overlay/adapter/outbound/options_trim.go src/adapter/outbound/options_trim.go
mkdir -p src/bind/libmihomo
cp bind/main.go src/bind/libmihomo/main.go
cat > src/bind/libmihomo/go.mod <<'EOF'
module libmihomo

go 1.24

require github.com/metacubex/mihomo v1.19.36

replace github.com/metacubex/mihomo => ../../
EOF
go install github.com/sagernet/gomobile/cmd/gomobile@latest
export PATH="$GOPATH/bin:$PATH"
gomobile init
cd src/bind/libmihomo
go get github.com/sagernet/gomobile/bind@latest
go mod tidy
gomobile bind -target=ios -tags "with_gvisor fuyao_trim no_easytier no_naive no_tailscale no_zerotier" -ldflags="-s -w" -o ../../../Libmihomo.xcframework .
cd ../../..
mkdir -p Frameworks
rm -rf Frameworks/Libmihomo.framework
cp -R Libmihomo.xcframework/ios-arm64/Libmihomo.framework Frameworks/
ls -lh Libmihomo.xcframework Frameworks/Libmihomo.framework
du -sh Libmihomo.xcframework
# 诊断: 提前 typecheck, 把 Swift 报错打成 annotation (日志无权限看)
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
swiftc -sdk "$SDK" -target arm64-apple-ios16.2 -F "$PWD/Frameworks" -typecheck ../MihomoTunnel/PacketTunnelProvider.swift 2>/tmp/swift-err.txt || echo "::error::MihomoTunnel swift: $(head -c 1500 /tmp/swift-err.txt | tr '\n' '|')"
swiftc -sdk "$SDK" -target arm64-apple-ios16.2 -typecheck ../ProxyTest/*.swift 2>/tmp/swift-err2.txt || echo "::error::ProxyTest swift: $(head -c 1500 /tmp/swift-err2.txt | tr '\n' '|')"
