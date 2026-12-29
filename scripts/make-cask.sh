#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Write the Homebrew cask for a Fyluro release into a tap checkout (Taaanos/homebrew-tap).

Usage:
  scripts/make-cask.sh --version <version> --tap <dir>

Example:
  scripts/make-cask.sh --version 0.6.1 --tap ../homebrew-tap
EOF
}

version=""
tap=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            shift
            [[ $# -gt 0 ]] || release_die "--version requires a value"
            version="$1"
            ;;
        --tap)
            shift
            [[ $# -gt 0 ]] || release_die "--tap requires a value"
            tap="$1"
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            release_die "unknown argument: $1"
            ;;
    esac
    shift
done

[[ -n "$version" ]] || release_die "--version is required"
[[ -n "$tap" ]] || release_die "--tap is required"

release_validate_version "$version"
tap="$(release_require_tap_repo "$tap")"

checksum_path="$(release_checksum_path "$version")"
[[ -f "$checksum_path" ]] || release_die "missing checksum file: $checksum_path (run scripts/package-macos-app.sh --version $version first)"

sum="$(cut -d' ' -f1 "$checksum_path")"
release_validate_sha256 "$sum" "$checksum_path"

mkdir -p "$tap/Casks"

cat > "$tap/Casks/fyluro.rb" <<CASK
cask "fyluro" do
  version "$version"
  sha256 "$sum"

  url "https://github.com/${RELEASE_GITHUB_REPO}/releases/download/v#{version}/${RELEASE_APP_NAME}-#{version}-macos-${RELEASE_ARCH}.zip"
  name "${RELEASE_APP_NAME}"
  desc "Verified media offload app for camera cards"
  homepage "${RELEASE_HOMEPAGE_URL}"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :${RELEASE_ARCH}
  depends_on macos: :ventura

  app "${RELEASE_APP_NAME}.app"

  # The build has no Developer ID, so Gatekeeper blocks it while the quarantine mark is on it.
  # Homebrew sets the mark on each download; this removes it from the app only.
  postflight_steps do
    run "/usr/bin/xattr",
        args: ["-dr", "com.apple.quarantine", "{{appdir}}/${RELEASE_APP_NAME}.app"]
  end

  zap trash: [
    "~/Library/Containers/${RELEASE_BUNDLE_IDENTIFIER}",
    "~/Library/Caches/${RELEASE_BUNDLE_IDENTIFIER}",
    "~/Library/Preferences/${RELEASE_BUNDLE_IDENTIFIER}.plist",
    "~/Library/Saved Application State/${RELEASE_BUNDLE_IDENTIFIER}.savedState",
  ]
end
CASK

print -- "Wrote $tap/Casks/fyluro.rb"
