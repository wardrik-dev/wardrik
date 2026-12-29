#!/usr/bin/env bash
# Releases Wardrik: each package whose version isn't published yet is published and tagged, at its
# own version. Packages are versioned independently: bump one by PR when it changes.
#
# A package that stores data keeps a corpus of it for each version, which later versions must
# read. The version's bump PR writes it; see test/*/corpus_test.exs.
#
#   scripts/release.sh          # dry run: checks everything, changes nothing
#   scripts/release.sh --go     # publishes to Hex, npm, PyPI and RubyGems, then tags and pushes the tags
#
# .github/workflows/release.yml runs it with --go when a version change reaches main. There, npm,
# PyPI and RubyGems trust the workflow itself, so the script asks them for no sign-in.
#
# Every packages/* and extensions/* directory whose mix.exs has a package() is a Hex package; the
# TypeScript SDK in sdk/typescript goes to npm, the Python SDK in sdk/python to PyPI, and the Ruby
# SDK in sdk/ruby to RubyGems. Hex packages publish in the order of their sibling deps, resolved
# from Hex with WARDRIK_HEX=1.
#
# The SDKs are generated from wardrik_protocol, so they release in step with it: a release of
# wardrik_protocol must release every SDK too. The dry run prints the release pull request's title.
#
# It releases the commit checked out, which must be on origin/main: main itself, or an older commit
# of it, because the workflow checks out the commit that started it.
#
# Each package is tagged <name>-v<its version> on that commit, after every package is published:
# wardrik_daemon-v* starts the daemon's release build, which fetches its deps from Hex. Safe to rerun
# after a failure: tags already there, and versions already published, are skipped. To add a step,
# write a function and name it in STEPS.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
GO=
for flag in "$@"; do
  case $flag in
    --go) GO=1 ;;
    *) echo "unknown flag: $flag" >&2; exit 2 ;;
  esac
done
NPM_PACKAGE=@wardrik/sdk
SDK=typescript
PYPI_PACKAGE=wardrik
PYTHON=python
GEM=wardrik
RUBY_SDK=ruby
SDKS=("$SDK" "$PYTHON" "$RUBY_SDK")
# The gem goes first: in the workflow, its RubyGems key expires 15 minutes after the job gets it.
STEPS=(publish_gem publish_hex publish_npm publish_pypi tag_packages)

hex_packages() {
  local dir
  for dir in "$ROOT"/packages/* "$ROOT"/extensions/*; do
    grep -q 'package: package()' "$dir/mix.exs" 2>/dev/null && basename "$dir"
  done
}

dir_of() {
  case $1 in
    "$SDK" | "$PYTHON" | "$RUBY_SDK") echo "$ROOT/sdk/$1" ;;
    *) for dir in "$ROOT"/packages/"$1" "$ROOT"/extensions/"$1"; do if [[ -d $dir ]]; then echo "$dir"; return; fi; done ;;
  esac
}

HEX=()
while read -r pkg; do HEX+=("$pkg"); done < <(hex_packages)

problems=0
say() { printf '%s\n' "$*"; }
problem() { say "  !! $*"; problems=$((problems + 1)); }

version_of() {
  case $1 in
    "$SDK") node -p "require('$(dir_of "$1")/package.json').version" ;;
    "$PYTHON") grep -m1 -oE '^version = "[^"]+"' "$(dir_of "$1")/pyproject.toml" | cut -d'"' -f2 ;;
    "$RUBY_SDK") grep -m1 -oE 'VERSION = "[^"]+"' "$(dir_of "$1")/lib/wardrik/version.rb" | cut -d'"' -f2 ;;
    *) grep -m1 -oE '(@version |version: )"[^"]+"' "$(dir_of "$1")/mix.exs" | cut -d'"' -f2 ;;
  esac
}

on_hex() { curl -fsS "https://hex.pm/api/packages/$1/releases/$(version_of "$1")" >/dev/null 2>&1; }
on_npm() { [[ $(npm view "$NPM_PACKAGE@$(version_of $SDK)" version 2>/dev/null) == "$(version_of $SDK)" ]]; }
on_pypi() { curl -fsS "https://pypi.org/pypi/$PYPI_PACKAGE/$(version_of $PYTHON)/json" >/dev/null 2>&1; }
on_rubygems() { curl -fsS "https://rubygems.org/api/v2/rubygems/$GEM/versions/$(version_of $RUBY_SDK).json" >/dev/null 2>&1; }

unpublished() {
  case $1 in
    "$SDK") ! on_npm ;;
    "$PYTHON") ! on_pypi ;;
    "$RUBY_SDK") ! on_rubygems ;;
    *) ! on_hex "$1" ;;
  esac
}

tag_of() { echo "$1-v$(version_of "$1")"; }
untagged() { ! git -C "$ROOT" ls-remote --exit-code -q --tags origin "$(tag_of "$1")" >/dev/null; }

# What this run releases: each package whose version isn't published or tagged yet when the run starts.
RELEASING=()
for repo in "${HEX[@]}" "${SDKS[@]}"; do
  if unpublished "$repo" || untagged "$repo"; then RELEASING+=("$repo"); fi
done
releasing() { [[ " ${RELEASING[*]-} " == *" $1 "* ]]; }

hex_order() {
  for pkg in "${HEX[@]}"; do
    say "$pkg $pkg"
    grep -oE 'sibling\(:wardrik[a-z0-9_]*' "$(dir_of "$pkg")/mix.exs" | sed 's/sibling(://' |
      sort -u | while read -r dep; do say "$dep $pkg"; done
  done | tsort
}

check() {
  say "-- accounts"
  local user
  user=$(cd "$(dir_of wardrik_core)" && mix hex.user whoami 2>/dev/null | tail -1) || true
  [[ -n $user ]] && say "  hex: $user" || problem "not signed in to Hex: mix hex.user auth"
  if releasing "$SDK" && unpublished "$SDK" && [[ -n ${ACTIONS_ID_TOKEN_REQUEST_URL-} ]]; then
    say "  npm: trusted publishing from GitHub Actions"
  elif releasing "$SDK" && unpublished "$SDK"; then
    user=$(npm whoami 2>/dev/null) || true
    [[ -n $user ]] && say "  npm: $user" || problem "not signed in to npm: npm login"
  fi
  if releasing "$PYTHON" && unpublished "$PYTHON"; then
    if [[ -n ${ACTIONS_ID_TOKEN_REQUEST_URL-} ]]; then say "  pypi: trusted publishing from GitHub Actions"
    elif [[ -n ${UV_PUBLISH_TOKEN-} ]]; then say "  pypi: UV_PUBLISH_TOKEN"
    else problem "no PyPI token: set UV_PUBLISH_TOKEN"
    fi
  fi
  if releasing "$RUBY_SDK" && unpublished "$RUBY_SDK"; then
    if [[ -n ${ACTIONS_ID_TOKEN_REQUEST_URL-} ]]; then say "  rubygems: trusted publishing from GitHub Actions"
    elif [[ -n ${GEM_HOST_API_KEY-} || -s ${HOME}/.gem/credentials ]]; then say "  rubygems: signed in"
    else problem "not signed in to RubyGems: gem signin"
    fi
  fi

  say "-- repo"
  local repo head tag tagged
  git -C "$ROOT" fetch -q --tags origin main || problem "fetch failed"
  head=$(git -C "$ROOT" rev-parse HEAD)
  [[ -z $(git -C "$ROOT" status --porcelain) ]] || problem "uncommitted changes"
  git -C "$ROOT" merge-base --is-ancestor "$head" origin/main || problem "HEAD isn't on origin/main"
  say "  releasing $(git -C "$ROOT" log -1 --format='%h %s' "$head")"
  for repo in "${HEX[@]}" "${SDKS[@]}"; do
    tag=$(tag_of "$repo")
    if tagged=$(git -C "$ROOT" rev-parse -q --verify "refs/tags/$tag^{commit}"); then
      releasing "$repo" && [[ $tagged != "$head" ]] && problem "$tag is on another commit"
    fi
  done

  say "-- stored formats"
  local dir corpus_test
  for repo in "${HEX[@]}"; do
    dir=$(dir_of "$repo")
    corpus_test=$(compgen -G "$dir/test/*/corpus_test.exs" | head -1) || continue
    releasing "$repo" || continue
    if [[ -f $dir/test/corpus/$(version_of "$repo").json ]]; then
      say "  $repo $(version_of "$repo"): corpus kept"
    else
      problem "$repo $(version_of "$repo") has no corpus: (cd ${dir#"$ROOT"/} && mix test ${corpus_test#"$dir"/} --only corpus), then commit it"
    fi
  done

  say "-- hex, in order"
  local pkg
  for pkg in $(hex_order); do
    if ! releasing "$pkg"; then say "  $pkg $(version_of "$pkg"): released"
    elif unpublished "$pkg"; then say "  $pkg $(version_of "$pkg"): publish, then tag"
    else say "  $pkg $(version_of "$pkg"): on Hex, tag"
    fi
  done

  say "-- npm"
  if ! releasing "$SDK"; then say "  $NPM_PACKAGE $(version_of $SDK): released"
  elif unpublished "$SDK"; then say "  $NPM_PACKAGE $(version_of $SDK): publish, then tag"
  else say "  $NPM_PACKAGE $(version_of $SDK): on npm, tag"
  fi

  say "-- pypi"
  if ! releasing "$PYTHON"; then say "  $PYPI_PACKAGE $(version_of $PYTHON): released"
  elif unpublished "$PYTHON"; then say "  $PYPI_PACKAGE $(version_of $PYTHON): publish, then tag"
  else say "  $PYPI_PACKAGE $(version_of $PYTHON): on PyPI, tag"
  fi

  say "-- rubygems"
  if ! releasing "$RUBY_SDK"; then say "  $GEM $(version_of $RUBY_SDK): released"
  elif unpublished "$RUBY_SDK"; then say "  $GEM $(version_of $RUBY_SDK): publish, then tag"
  else say "  $GEM $(version_of $RUBY_SDK): on RubyGems, tag"
  fi

  say "-- in step with wardrik_protocol"
  if releasing wardrik_protocol; then
    for repo in "${SDKS[@]}"; do
      releasing "$repo" || problem "wardrik_protocol $(version_of wardrik_protocol) releases, but $(sdk_name "$repo") doesn't: bump its version"
    done
  fi
  say "  $(release_title)"
}

sdk_name() {
  case $1 in
    "$SDK") echo "the SDK" ;;
    "$PYTHON") echo "the Python SDK" ;;
    "$RUBY_SDK") echo "the Ruby SDK" ;;
  esac
}

# The release pull request's title: each package that releases, in publishing order.
release_title() {
  local names=() pkg repo title i
  for pkg in $(hex_order); do releasing "$pkg" && names+=("$pkg $(version_of "$pkg")"); done
  for repo in "${SDKS[@]}"; do releasing "$repo" && names+=("$(sdk_name "$repo") $(version_of "$repo")"); done
  if ((${#names[@]} == 0)); then echo "nothing to release"; return; fi
  title=${names[0]}
  for ((i = 1; i < ${#names[@]}; i++)); do
    if ((i == ${#names[@]} - 1)); then title+=" and ${names[i]}"; else title+=", ${names[i]}"; fi
  done
  echo "Release $title"
}

tag_packages() {
  local repo tag
  for repo in "${HEX[@]}" "${SDKS[@]}"; do
    releasing "$repo" || continue
    tag=$(tag_of "$repo")
    git -C "$ROOT" rev-parse -q --verify "refs/tags/$tag" >/dev/null ||
      git -C "$ROOT" tag -s "$tag" -m "$tag" HEAD
    git -C "$ROOT" push -q origin "$tag"
    say "  $tag"
  done
}

publish_hex() {
  local pkg
  for pkg in $(hex_order); do
    releasing "$pkg" && unpublished "$pkg" || continue
    say "  $pkg $(version_of "$pkg")"
    # In this repo siblings come by path, so a lockfile's Hex pins for them go stale. Unlock them,
    # if it has any, resolve against Hex, publish, then restore the lock.
    (cd "$(dir_of "$pkg")" &&
      siblings=$(grep -oE '^  "wardrik[a-z0-9_]*"' mix.lock | tr -d ' "' || true) &&
      { [[ -z $siblings ]] || WARDRIK_HEX=1 mix deps.unlock $siblings; } &&
      WARDRIK_HEX=1 mix deps.get >/dev/null &&
      WARDRIK_HEX=1 mix hex.publish --yes)
    git -C "$ROOT" checkout -q -- "$(dir_of "$pkg")/mix.lock"
  done
}

publish_npm() {
  releasing "$SDK" && unpublished "$SDK" || return 0
  (cd "$(dir_of $SDK)" && npm ci && npm run check && npm run build && npm publish)
}

publish_pypi() {
  releasing "$PYTHON" && unpublished "$PYTHON" || return 0
  (cd "$(dir_of $PYTHON)" && uv sync --locked && uv run scripts/check.py &&
    uv build --clear && uv publish)
}

publish_gem() {
  releasing "$RUBY_SDK" && unpublished "$RUBY_SDK" || return 0
  local gem_file
  gem_file="$GEM-$(version_of $RUBY_SDK).gem"
  (cd "$(dir_of $RUBY_SDK)" && bundle install --quiet && bundle exec rake check &&
    gem build "$GEM.gemspec" --output "$gem_file" && gem push "$gem_file" && rm -f "$gem_file")
}

say "== Release from $ROOT"
check
if ((problems > 0)); then say "== $problems problem(s). Nothing changed."; exit 1; fi
if [[ -z $GO ]]; then say "== Dry run clean. Rerun with --go to release."; exit 0; fi
for step in "${STEPS[@]}"; do say "-- $step"; "$step"; done
say "== Released."
