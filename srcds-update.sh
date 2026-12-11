#!/bin/bash
# =============================================================================
# srcds-update — update a Source dedicated server with DepotDownloader,
#                skipping stock maps that are not in a whitelist.
#
# SteamCMD's app_update cannot exclude files, so any stock map you delete is
# re-downloaded. DepotDownloader's -filelist can: stock .bsp files not listed in
# maps.txt are never downloaded, never deleted and never checked. Everything
# else (binaries, VPKs, configs) updates normally. Custom maps you upload are
# not in Valve's manifest, so they are never touched.
#
# Usage:
#   srcds-update            update $SRCDS_APPID into the server dir (default)
#   srcds-update --prune    delete stock maps that are NOT in maps.txt
#   srcds-update --list     print every stock map name in the current build
#
# Environment:
#   SRCDS_APPID      app to update (required)
#   SERVER_DIR       server root                       (default: /home/container)
#   MAPS_FILE        whitelist, one map per line       (default: $SERVER_DIR/maps.txt)
#   SRCDS_BETAID     branch                            (-> -branch)
#   SRCDS_BETAPASS   branch password                   (-> -branchpassword)
#   WINDOWS_INSTALL  1 = Windows depots                (-> -os windows)
#   VALIDATE         1 = checksum every INCLUDED file  (-> -validate)
#   DD_BIN           DepotDownloader binary            (default: /opt/depotdownloader/DepotDownloader)
#   DD_EXTRA_ARGS    extra DepotDownloader arguments
#
# Logs in anonymously (fine for dedicated servers such as TF2, app 232250).
# =============================================================================
set -uo pipefail
# Send errors (ours and DepotDownloader's) to stdout so they show up in the Pelican console.
exec 2>&1

SERVER_DIR="${SERVER_DIR:-/home/container}"
MAPS_FILE="${MAPS_FILE:-$SERVER_DIR/maps.txt}"
DD_BIN="${DD_BIN:-/opt/depotdownloader/DepotDownloader}"
DD_EXTRA_ARGS="${DD_EXTRA_ARGS:-}"
STATE_DIR="$SERVER_DIR/.depotdownloader"
FILELIST="$STATE_DIR/filelist.txt"

log()  { echo -e "\033[1;36m[srcds-update]\033[0m $*"; }
warn() { echo -e "\033[1;33m[srcds-update] WARNING:\033[0m $*"; }
die()  { echo -e "\033[1;31m[srcds-update] ERROR:\033[0m $*"; exit 1; }

export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
export DOTNET_CLI_HOME="$STATE_DIR"
export DOTNET_BUNDLE_EXTRACT_BASE_DIR="$STATE_DIR/.bundle"

log "srcds-update starting (app ${SRCDS_APPID:-unset}, whitelist $MAPS_FILE)"
[ -n "${SRCDS_APPID:-}" ] || die "SRCDS_APPID is not set"
[ -x "$DD_BIN" ] || die "DepotDownloader not found at $DD_BIN"
mkdir -p "$STATE_DIR" || die "cannot create $STATE_DIR"

# Arguments shared by every DepotDownloader call (branch, platform, extras).
dd_common_args() {
    local a=(-app "$SRCDS_APPID")
    [ -n "${SRCDS_BETAID:-}" ]   && a+=(-branch "$SRCDS_BETAID")
    [ -n "${SRCDS_BETAPASS:-}" ] && a+=(-branchpassword "$SRCDS_BETAPASS")
    [ "${WINDOWS_INSTALL:-}" = "1" ] && a+=(-os windows)
    printf '%s\n' "${a[@]}"
}

# Runs DepotDownloader from STATE_DIR so its account.config stays out of the server root.
run_dd() {
    local args=()
    mapfile -t args < <(dd_common_args)
    # shellcheck disable=SC2086
    (cd "$STATE_DIR" && "$DD_BIN" "${args[@]}" "$@" $DD_EXTRA_ARGS)
}

# Cleaned map names from maps.txt: no comments, no path, no .bsp.
# Accepts one map per line or several separated by spaces/commas/semicolons, and
# files saved on Windows (CRLF, UTF-8 BOM, or UTF-16 "Unicode" from Notepad).
# Prints nothing (but never fails) if there are no names; callers report that.
read_whitelist() {
    [ -f "$MAPS_FILE" ] || die "whitelist not found: $MAPS_FILE"
    [ -r "$MAPS_FILE" ] || die "whitelist is not readable: $MAPS_FILE"
    LC_ALL=C tr -d '\000\376\377\r' < "$MAPS_FILE" \
        | LC_ALL=C sed -e '1s/^\xEF\xBB\xBF//' -e 's/#.*//' \
        | tr -s ' \t,;' '\n' \
        | sed -e 's/\.bsp$//I' -e 's#^.*/##' \
        | { grep -v '^$' || true; } | sort -fu
}

build_filelist() {
    local maps name count=0
    maps="$(read_whitelist)" || exit 1
    {
        # Everything EXCEPT loose .bsp files in a <game>/maps/ folder (tf/maps, cstrike/maps, ...).
        # DepotDownloader matches this .NET regex case-insensitively against paths like "tf/maps/x.bsp".
        echo 'regex:^(?![^/]+/maps/[^/]+\.bsp$)'
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            if ! [[ "$name" =~ ^[A-Za-z0-9_.+-]+$ ]]; then
                warn "skipping invalid map name in $(basename "$MAPS_FILE"): '$name'"
                continue
            fi
            # Escape regex metacharacters allowed in names (. and +), then whitelist it.
            echo "regex:^[^/]+/maps/$(sed -e 's/[.+]/\\&/g' <<< "$name")\\.bsp\$"
            count=$((count + 1))
        done <<< "$maps"
    } > "$FILELIST"
    if [ "$count" -eq 0 ]; then
        log "Map whitelist: $(basename "$MAPS_FILE") lists no maps, so no stock maps will be downloaded (custom maps are unaffected)"
    else
        log "Map whitelist: $count map(s) from $(basename "$MAPS_FILE")"
    fi
}

# Every stock .bsp name in the current build (nothing is downloaded).
list_stock_maps() {
    local tmp
    tmp="$(mktemp -d "$STATE_DIR/manifest.XXXXXX")" || die "mktemp failed"
    if ! run_dd -dir "$tmp" -manifest-only >/dev/null; then
        rm -rf "$tmp"; die "DepotDownloader -manifest-only failed"
    fi
    grep -rhoiE '[^/[:space:]]+/maps/[^/[:space:]]+\.bsp' "$tmp" \
        | sed -E 's#^.*/##; s/\.bsp$//I' | sort -fu
    rm -rf "$tmp"
}

do_update() {
    build_filelist
    local extra=()
    [ "${VALIDATE:-}" = "1" ] && extra+=(-validate)
    log "Updating app $SRCDS_APPID (stock maps not in $(basename "$MAPS_FILE") are skipped)..."
    run_dd -dir "$SERVER_DIR" -filelist "$FILELIST" "${extra[@]}"
}

do_prune() {
    local keep stock name f n=0 freed=0 size
    keep="$(read_whitelist | tr '[:upper:]' '[:lower:]')" || exit 1
    [ -n "$keep" ] || log "Whitelist is empty: pruning ALL stock maps (custom maps are kept)"
    stock="$(list_stock_maps)" || exit 1
    [ -n "$stock" ] || die "could not read the stock map list; refusing to prune"
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        grep -qxF "$(tr '[:upper:]' '[:lower:]' <<< "$name")" <<< "$keep" && continue
        # The .bsp and its .nav, in any <game>/maps/ folder, matched case-insensitively.
        while IFS= read -r -d '' f; do
            size=$(stat -c %s "$f" 2>/dev/null || echo 0)
            rm -f -- "$f" && { freed=$((freed + size)); n=$((n + 1)); echo "  removed ${f#"$SERVER_DIR"/}"; }
        done < <(find "$SERVER_DIR" -mindepth 3 -maxdepth 3 -type f -path '*/maps/*' \
                    \( -iname "$name.bsp" -o -iname "$name.nav" \) -print0 2>/dev/null)
    done <<< "$stock"
    log "Pruned $n file(s), freed $((freed / 1024 / 1024)) MiB. Custom maps were not touched."
}

case "${1:-update}" in
    update|--update) do_update ;;
    --prune|prune)   do_prune ;;
    --list|list)     list_stock_maps ;;
    -h|--help|help)  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) die "unknown option: $1 (use --help)" ;;
esac
