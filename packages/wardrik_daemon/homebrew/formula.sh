#!/bin/sh
#
# Prints the Homebrew formula for a release of the daemon:
#
#   formula.sh VERSION URL SHA256SUMS
#
# URL is where the release's tarballs are, and SHA256SUMS lists them. The daemon's release
# workflow writes the formula into wardrik-dev/homebrew-tap with it, and installs it from a tap
# of its own to check it first.
set -eu

[ $# -eq 3 ] || { echo "usage: formula.sh VERSION URL SHA256SUMS" >&2; exit 1; }
version=$1
url=${2%/}
sums=$3

sum() {
  found=$(awk -v name="wardrik-$version-$1.tar.gz" '$2 == name || $2 == "*" name { print $1; exit }' "$sums")
  [ -n "$found" ] || { echo "formula.sh: $sums lists no wardrik-$version-$1.tar.gz" >&2; exit 1; }
  echo "$found"
}

tarball() {
  printf '      url "%s/wardrik-%s-%s.tar.gz"\n' "$url" "$version" "$1"
  printf '      sha256 "%s"\n' "$2"
}

macos_arm=$(sum macos-aarch64)
macos_intel=$(sum macos-x86_64)
linux_arm=$(sum linux-aarch64)
linux_intel=$(sum linux-x86_64)

cat <<FORMULA
class Wardrik < Formula
  desc "Runtime for AI agents that keep working, with approvals and budgets"
  homepage "https://wardrik.tech"
  version "$version"
  license "Apache-2.0"

  on_macos do
    depends_on macos: :sequoia

    on_arm do
$(tarball macos-aarch64 "$macos_arm")
    end
    on_intel do
$(tarball macos-x86_64 "$macos_intel")
    end
  end

  on_linux do
    on_arm do
$(tarball linux-aarch64 "$linux_arm")
    end
    on_intel do
$(tarball linux-x86_64 "$linux_intel")
    end
  end

  def install
    libexec.install Dir["*"]
    bin.install_symlink libexec/"bin/wardrik", libexec/"bin/rik"
  end

  def caveats
    <<~EOS
      Set Wardrik up, with a model and its key, and start the daemon:
        wardrik init

      To run the daemon as a service that starts again at login instead:
        wardrik stop
        brew services start wardrik
    EOS
  end

  service do
    run [opt_bin/"wardrik", "serve"]
    keep_alive crashed: true
    environment_variables PATH: std_service_path_env
    log_path var/"log/wardrik.log"
    error_log_path var/"log/wardrik.log"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/wardrik version")
  end
end
FORMULA
