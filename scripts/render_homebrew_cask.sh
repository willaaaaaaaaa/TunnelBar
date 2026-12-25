#!/usr/bin/env bash
set -euo pipefail

OWNER="willaaaaaaaaa"
REPO="TunnelBar"
NOTARIZED=0
OUTPUT=""
VERSION=""
SHA256=""

usage() {
    cat <<'EOF'
Usage: ./scripts/render_homebrew_cask.sh --version <X.Y.Z> --sha256 <64-hex> [--owner <org>] [--repo <name>] [--notarized] [--output <path>]
       ./scripts/render_homebrew_cask.sh -h|--help

Render a Homebrew Cask (Casks/tunnelbar.rb) pointing to the GitHub Release Universal ZIP.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --version)
            [[ $# -ge 2 ]] || { echo "ERROR: --version requires a value" >&2; exit 2; }
            VERSION="$2"
            shift 2
            ;;
        --sha256)
            [[ $# -ge 2 ]] || { echo "ERROR: --sha256 requires a value" >&2; exit 2; }
            SHA256="$2"
            shift 2
            ;;
        --owner)
            [[ $# -ge 2 ]] || { echo "ERROR: --owner requires a value" >&2; exit 2; }
            OWNER="$2"
            shift 2
            ;;
        --repo)
            [[ $# -ge 2 ]] || { echo "ERROR: --repo requires a value" >&2; exit 2; }
            REPO="$2"
            shift 2
            ;;
        --notarized)
            NOTARIZED=1
            shift
            ;;
        --output)
            [[ $# -ge 2 ]] || { echo "ERROR: --output requires a value" >&2; exit 2; }
            OUTPUT="$2"
            shift 2
            ;;
        *)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -z "$VERSION" || -z "$SHA256" ]]; then
    echo "ERROR: Both --version and --sha256 are required." >&2
    usage >&2
    exit 2
fi

if [[ ! "$SHA256" =~ ^[0-9a-fA-F]{64}$ ]]; then
    echo "ERROR: --sha256 must be a 64-character hex SHA-256 digest." >&2
    exit 2
fi

SHA256_LOWER="$(printf '%s' "$SHA256" | tr '[:upper:]' '[:lower:]')"

render() {
    cat <<RUBY
cask "tunnelbar" do
  version "${VERSION}"
  sha256 "${SHA256_LOWER}"

  url "https://github.com/${OWNER}/${REPO}/releases/download/v#{version}/TunnelBar-#{version}-universal-macos.zip"
  name "TunnelBar"
  desc "Native macOS menu bar manager for SSH local port-forwarding tunnels"
  homepage "https://github.com/${OWNER}/${REPO}"

  depends_on macos: :sonoma

  app "TunnelBar.app"
  binary "#{appdir}/TunnelBar.app/Contents/MacOS/TunnelBar", target: "tunnelbar"

  zap trash: [
    "~/.tunnelbar",
    "~/Library/Preferences/io.github.${OWNER}.TunnelBar.plist",
  ]
RUBY
    if [[ "$NOTARIZED" -eq 0 ]]; then
        cat <<'RUBY'

  caveats <<~EOS
    TunnelBar releases are currently ad hoc signed and not notarized by Apple.
    On first launch, if macOS blocks the app because it cannot verify the developer,
    open System Settings -> Privacy & Security and click Open Anyway.
  EOS
RUBY
    fi
    printf 'end\n'
}

if [[ -n "$OUTPUT" ]]; then
    mkdir -p "$(dirname "$OUTPUT")"
    render > "$OUTPUT"
    echo "Wrote Homebrew Cask: $OUTPUT"
else
    render
fi
