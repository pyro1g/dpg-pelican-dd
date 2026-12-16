#!/bin/bash

#
# Copyright (c) 2021 Matthew Penner
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#

# Wait for the container to fully initialize
sleep 1

# Default the TZ environment variable to UTC.
TZ=${TZ:-UTC}
export TZ

# Set environment variable that holds the Internal Docker IP
INTERNAL_IP=$(ip route get 1 | awk '{print $(NF-2);exit}')
export INTERNAL_IP

# Switch to the container's working directory
cd /home/container || exit 1


## just in case someone removed the defaults.
if [ "${STEAM_USER}" == "" ]; then
    echo -e "steam user is not set.\n"
    echo -e "Using anonymous user.\n"
    STEAM_USER=anonymous
    STEAM_PASS=""
    STEAM_AUTH=""
else
    echo -e "user set to ${STEAM_USER}"
fi

## Map whitelist: if this file exists, the game is updated with DepotDownloader
## and stock maps not listed in it are never re-downloaded (see srcds-update).
MAPS_FILE=${MAPS_FILE:-/home/container/maps.txt}
export MAPS_FILE
## Skip updating when free disk space is below this (MiB), so an update can't fill the disk.
MIN_FREE_MB=${MIN_FREE_MB:-2048}

## Steamworks SDK redist (app 1007: steamclient.so etc.). Always kept up to date via SteamCMD,
## even when the game itself is updated by DepotDownloader or skipped for low disk space.
## It's small and contains no maps. A stale SDK causes odd server problems, so failures are loud.
update_steamworks() {
    if [ ! -x ./steamcmd/steamcmd.sh ]; then
        echo -e "WARNING: SteamCMD not found at /home/container/steamcmd/steamcmd.sh: the Steamworks SDK (app 1007) was NOT updated."
        echo -e "WARNING: Reinstall SteamCMD into /home/container/steamcmd to fix this."
        return 1
    fi
    echo -e "Updating Steamworks SDK redist (app 1007)..."
    if ! ./steamcmd/steamcmd.sh +force_install_dir /home/container +login anonymous $( [[ "${WINDOWS_INSTALL}" == "1" ]] && printf %s '+@sSteamCmdForcePlatformType windows' ) +app_update 1007 +quit; then
        echo -e "WARNING: SteamCMD failed to update the Steamworks SDK (app 1007). Check the output above."
        return 1
    fi
}

## Permission repair, run on every boot after updating (FIX_PERMISSIONS=0 to skip).
## DepotDownloader rewrites a changed file as a new file with default permissions and only
## restores the execute bit if the file wasn't executable before, so an update to
## srcds_linux64/srcds_run_64 etc. leaves them non-executable and the server can't start.
## Sets every file and directory owned by the server user to FIX_PERMISSIONS_MODE (default 0775).
## The container already runs as the panel's user (Wings starts it as its pelican/pterodactyl
## system user), so that user owns everything it wrote. Files owned by anyone else (e.g. root,
## after a manual fix over SSH) can only be chowned from the host; those are reported instead.
FIX_PERMISSIONS=${FIX_PERMISSIONS:-1}
FIX_PERMISSIONS_MODE=${FIX_PERMISSIONS_MODE:-0775}
fix_permissions() {
    if [ "${FIX_PERMISSIONS}" != "1" ]; then
        echo -e "Skipping permission repair (FIX_PERMISSIONS=${FIX_PERMISSIONS})."
        return 0
    fi
    if ! [[ "${FIX_PERMISSIONS_MODE}" =~ ^0?[0-7]{3}$ ]]; then
        echo -e "WARNING: FIX_PERMISSIONS_MODE='${FIX_PERMISSIONS_MODE}' is not a mode like 0775; skipping permission repair."
        return 1
    fi
    local mode="${FIX_PERMISSIONS_MODE}" uid gid dirs files foreign
    uid=$(id -u); gid=$(id -g)
    echo -e "Repairing permissions in /home/container: mode ${mode}, owner $(id -un 2>/dev/null || echo "${uid}") (${uid}:${gid})..."
    # -xdev: stay off panel "mounts" (other filesystems). Symlinks are never touched (chmod would follow them).
    # Directories first, one at a time, so find can enter a directory whose own mode was broken.
    dirs=$(find /home/container -xdev -type d -user "${uid}" ! -perm "${mode}" -print -exec chmod "${mode}" {} \; 2>/dev/null | wc -l)
    files=$(find /home/container -xdev -type f -user "${uid}" ! -perm "${mode}" -print -exec chmod "${mode}" {} + 2>/dev/null | wc -l)
    echo -e "Permissions repaired: ${dirs} director(y/ies) and ${files} file(s) set to ${mode}."
    foreign=$(find /home/container -xdev ! -type l ! -user "${uid}" 2>/dev/null | wc -l)
    if [ "${foreign}" != "0" ]; then
        echo -e "WARNING: ${foreign} file(s) in /home/container are not owned by the server user (${uid}:${gid}), so they can't be fixed from inside the container. For example:"
        find /home/container -xdev ! -type l ! -user "${uid}" -printf '  %u:%g %m %P\n' 2>/dev/null | head -5
        echo -e "WARNING: Fix them on the node as root, then restart:"
        echo -e "  Pelican:     chown -R pelican:pelican /var/lib/pelican/volumes/${P_SERVER_UUID:-<server-uuid>}"
        echo -e "  Pterodactyl: chown -R pterodactyl:pterodactyl /var/lib/pterodactyl/volumes/${P_SERVER_UUID:-<server-uuid>}"
    fi
}

## if auto_update is not set or to 1 update
if [ -z ${AUTO_UPDATE} ] || [ "${AUTO_UPDATE}" == "1" ]; then
    FREE_MB=$(df -Pm /home/container 2>/dev/null | awk 'NR==2 {print $4}')
    if [ -z ${SRCDS_APPID} ]; then
        echo -e "No appid set. Starting Server"
    elif [ -n "${FREE_MB}" ] && [ "${FREE_MB}" -lt "${MIN_FREE_MB}" ]; then
        echo -e "WARNING: only ${FREE_MB} MiB free (MIN_FREE_MB=${MIN_FREE_MB}). Skipping the game update so the disk can't fill up."
        update_steamworks
        echo -e "Starting Server"
    elif [ -f "${MAPS_FILE}" ] && [ -z "${HLDS_GAME}" ]; then
        echo -e "Found $(basename "${MAPS_FILE}"): updating with DepotDownloader; stock maps not listed in it are skipped."
        update_steamworks
        # Never fall back to SteamCMD for the game itself: that would bring every map back.
        srcds-update 2>&1
        SRCDS_UPDATE_RC=$?
        if [ "${SRCDS_UPDATE_RC}" != "0" ]; then
            echo -e "WARNING: DepotDownloader update failed (exit code ${SRCDS_UPDATE_RC}); starting the server on the current files."
        elif [ "${MAPS_PRUNE}" == "1" ]; then
            srcds-update --prune
        fi
    else
        ./steamcmd/steamcmd.sh +force_install_dir /home/container +login ${STEAM_USER} ${STEAM_PASS} ${STEAM_AUTH} $( [[ "${WINDOWS_INSTALL}" == "1" ]] && printf %s '+@sSteamCmdForcePlatformType windows' ) +app_update 1007 +app_update ${SRCDS_APPID} $( [[ -z ${SRCDS_BETAID} ]] || printf %s "-beta ${SRCDS_BETAID}" ) $( [[ -z ${SRCDS_BETAPASS} ]] || printf %s "-betapassword ${SRCDS_BETAPASS}" ) $( [[ -z ${HLDS_GAME} ]] || printf %s "+app_set_config 90 mod ${HLDS_GAME}" ) $( [[ "${VALIDATE}" == "1" ]] && printf %s "validate" ) +quit
    fi

else
    echo -e "Not updating game server as auto update was set to 0. Starting Server"
fi

fix_permissions

# Replace Startup Variables
MODIFIED_STARTUP=$(echo ${STARTUP} | sed -e 's/{{/${/g' -e 's/}}/}/g')
echo -e ":/home/container$ ${MODIFIED_STARTUP}"

# Run the Server
eval ${MODIFIED_STARTUP}
