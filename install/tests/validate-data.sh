#!/usr/bin/env bash

# Validates data files and Brewfile for common issues:
# - blank lines
# - duplicate entries
# - trailing whitespace
# - Brewfile syntax

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="$(dirname "$SCRIPT_DIR")"
DATA_DIR="$INSTALL_DIR/data"

errors=0

fail() {
    echo "  FAIL: $1"
    errors=$((errors + 1))
}

pass() {
    echo "  PASS: $1"
}

echo "=== Validating data files ==="

# Check each data file for blank lines and duplicates
for file in "$DATA_DIR"/*.txt; do
    name=$(basename "$file")
    echo ""
    echo "--- $name ---"

    # Check for blank lines (ignoring final newline)
    blank_lines=$(grep -c '^$' "$file" 2>/dev/null || true)
    if [ "$blank_lines" -gt 1 ]; then
        fail "$name has $blank_lines blank lines"
    else
        pass "$name has no unexpected blank lines"
    fi

    # Check for duplicates
    total=$(grep -c . "$file" 2>/dev/null || echo 0)
    unique=$(sort -u "$file" | grep -c . 2>/dev/null || echo 0)
    if [ "$total" -ne "$unique" ]; then
        dupes=$(sort "$file" | uniq -d | grep . || true)
        fail "$name has duplicates: $dupes"
    else
        pass "$name has no duplicates"
    fi

    # Check for trailing whitespace
    trailing=$(grep -c '[[:space:]]$' "$file" 2>/dev/null || true)
    if [ "$trailing" -gt 0 ]; then
        fail "$name has $trailing line(s) with trailing whitespace"
    else
        pass "$name has no trailing whitespace"
    fi
done

echo ""
echo "--- Brewfiles ---"

ROOT="$INSTALL_DIR/.."
SPLIT="Brewfile.base Brewfile.worker Brewfile.coordinator"
entries() { grep -hE "^(tap|brew|cask|mas|uv) " "$@" | sed -E "s/^([a-z]+) '([^']*)'.*/\\1 \\2/"; }

for name in $SPLIT; do
    if [ -f "$ROOT/$name" ]; then
        dupes=$(entries "$ROOT/$name" | sort | uniq -d | tr '\n' ' ')
        if [ -n "$dupes" ]; then fail "$name has duplicate entries: $dupes"; else pass "$name has no duplicate entries"; fi
        if grep -n '[[:space:]]$' "$ROOT/$name" >/dev/null; then fail "$name has trailing whitespace"; else pass "$name has no trailing whitespace"; fi
    else
        fail "$name not found"
    fi
done

# An entry belongs to exactly one split file, so each profile installs it once.
cross=$(cd "$ROOT" && entries $SPLIT | sort | uniq -d | tr '\n' ' ')
if [ -n "$cross" ]; then fail "entries listed in more than one Brewfile: $cross"; else pass "no entry is listed in two Brewfiles"; fi

# Taps live in the base file so both profiles can use them.
if grep -q "^tap " "$ROOT/Brewfile.worker" "$ROOT/Brewfile.coordinator"; then
    fail "taps must be declared in Brewfile.base"
else
    pass "taps are declared in Brewfile.base"
fi

for tool in gh mise 1password-cli claude-code codex tmux colima ripgrep jq; do
    if entries "$ROOT/Brewfile.base" | grep -Eq " $tool\$"; then pass "base has $tool"; else fail "Brewfile.base is missing $tool"; fi
done
for app in aside tailscale-app; do
    if entries "$ROOT/Brewfile.worker" | grep -qx "cask $app"; then pass "worker has $app"; else fail "Brewfile.worker is missing $app"; fi
done

# The worker profile must stay free of meeting, chat, media, browser and menu-bar apps.
ui_apps="granola slack zoom microsoft-teams discord obs screen-studio spotify google-chrome firefox notion superhuman figma bartender rescuetime loom gather telegram vlc istat-menus alfred xbar mackup mas"
worker_entries=$(cd "$ROOT" && entries Brewfile.base Brewfile.worker)
leaked=""
for app in $ui_apps; do
    echo "$worker_entries" | grep -Eq " $app\$" && leaked="$leaked $app"
done
if [ -n "$leaked" ]; then fail "worker profile includes coordinator UI apps:$leaked"; else pass "worker profile has no coordinator UI apps"; fi
for app in granola slack zoom microsoft-teams discord obs screen-studio spotify google-chrome firefox notion superhuman figma bartender rescuetime; do
    entries "$ROOT/Brewfile.coordinator" | grep -qx "cask $app" || fail "Brewfile.coordinator is missing $app"
done
pass "coordinator profile has the interactive desktop apps"

# Brewfile is a loader for base + coordinator; check it with a stand-in for brew's DSL.
if command -v ruby >/dev/null 2>&1; then
    loader=$(cd / && ruby -e '
        class Dsl
          attr_reader :entries
          def initialize(path); @entries = []; instance_eval(File.read(path), path); end
          %w[tap brew cask mas uv].each { |k| define_method(k) { |name, *_args, **_opts| @entries << "#{k} #{name}" } }
        end
        puts Dsl.new(ARGV[0]).entries' "$ROOT/Brewfile" | sort)
    expected=$(cd "$ROOT" && entries Brewfile.base Brewfile.coordinator | sort)
    if [ "$loader" = "$expected" ]; then pass "Brewfile loads base + coordinator"; else fail "Brewfile does not load exactly base + coordinator"; fi
else
    echo "  SKIP: ruby not installed, cannot check the Brewfile loader"
fi

# Check each profile's combined Brewfile with brew bundle
if command -v brew &>/dev/null; then
    for profile in worker coordinator; do
        combined=$(mktemp)
        cat "$ROOT/Brewfile.base" "$ROOT/Brewfile.$profile" > "$combined"
        if brew bundle list --file="$combined" --all >/dev/null; then
            pass "$profile profile Brewfile syntax is valid"
        else
            fail "$profile profile Brewfile could not be parsed"
        fi
        rm -f "$combined"
    done
else
    echo "  SKIP: brew not installed, cannot validate Brewfile syntax"
fi

echo ""
echo "=== Validating script references ==="

# Check that every script called in run.sh exists
run_sh="$INSTALL_DIR/run.sh"
scripts_called=$(grep -E "^[[:space:]]*bash " "$run_sh" | awk '{sub(/^install\//,"",$2); print $2}')
for script in $scripts_called; do
    if [ -f "$INSTALL_DIR/$script" ]; then
        pass "$script exists"
    else
        fail "$script referenced in run.sh but not found"
    fi
done

echo ""
if [ $errors -gt 0 ]; then
    echo "=== $errors validation error(s) found ==="
    exit 1
else
    echo "=== All validations PASSED ==="
fi
