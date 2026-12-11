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

FROM        --platform=$TARGETOS/$TARGETARCH ubuntu:24.04

LABEL       author="Matthew Penner" maintainer="matthew@pterodactyl.io"

LABEL       org.opencontainers.image.source="https://github.com/pterodactyl/yolks"
LABEL       org.opencontainers.image.licenses=MIT

ENV         DEBIAN_FRONTEND=noninteractive

RUN         dpkg --add-architecture i386 \
            && apt-get update \
            && apt-get upgrade -y \
            && apt-get install -y \
                curl \
                g++ \
                gcc \
                gdb \
                iproute2 \
                locales \
                net-tools \
                netcat-traditional \
                tar \
                telnet \
                tini \
                tzdata \
                unzip \
                wget \
                ca-certificates \
                lib32gcc-s1 \
                lib32stdc++6 \
                lib32z1 \
                libcurl4t64:i386 \
                libcurl4-openssl-dev:i386 \
                libfontconfig1 \
                libncurses6:i386 \
                libncursesw6:i386 \
                libsdl2-2.0-0:i386 \
                libssl-dev:i386 \
                libtinfo6:i386

# Install libtinfo5/libncurses5 (removed from Ubuntu 24.04, so we grab them from Jammy 22.04):
#   i386  - SteamCMD and the 32-bit srcds_linux (readline)
#   amd64 - the 64-bit server: bin/linux64/dedicated_srv.so dlopen()s libtinfo.so.5 /
#           libncurses.so.5 for console readline. Its warning says "32-bit", but a 64-bit
#           process can only load the amd64 build (the i386 one fails with ELFCLASS32).
# apt picks the newest patched version, so Ubuntu replacing an old .deb can't break the build.
# The Jammy repo is only used for these downloads and removed again afterwards.
RUN         printf '%s\n' \
                "deb [arch=amd64,i386 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] http://archive.ubuntu.com/ubuntu jammy main universe" \
                "deb [arch=amd64,i386 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] http://archive.ubuntu.com/ubuntu jammy-updates main universe" \
                "deb [arch=amd64,i386 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] http://security.ubuntu.com/ubuntu jammy-security main universe" \
                > /etc/apt/sources.list.d/jammy-ncurses5.list \
            && apt-get update \
            && mkdir -p /tmp/ncurses5 && cd /tmp/ncurses5 \
            && apt-get download libtinfo5:i386 libncurses5:i386 libtinfo5:amd64 libncurses5:amd64 \
            && dpkg -i /tmp/ncurses5/*.deb \
            && cd / && rm -rf /tmp/ncurses5 /etc/apt/sources.list.d/jammy-ncurses5.list \
            && apt-get update \
            && ldconfig -p | grep -E 'lib(tinfo|ncurses)\.so\.5 '

# Install rcon
RUN         cd /tmp/ \
            && curl -sSL https://github.com/gorcon/rcon-cli/releases/download/v0.10.3/rcon-0.10.3-amd64_linux.tar.gz > rcon.tar.gz \
            && tar xvf rcon.tar.gz \
            && mv rcon-0.10.3-amd64_linux/rcon /usr/local/bin/

# Install DepotDownloader (used by srcds-update for map-whitelisted updates).
# "latest", or a release tag such as DepotDownloader_3.4.0 to pin it.
ARG         TARGETARCH
ARG         DEPOTDOWNLOADER_VERSION=latest
RUN         case "${TARGETARCH:-amd64}" in \
                amd64) DD_ASSET=DepotDownloader-linux-x64.zip ;; \
                arm64) DD_ASSET=DepotDownloader-linux-arm64.zip ;; \
                *) echo "unsupported arch: ${TARGETARCH}" >&2; exit 1 ;; \
            esac \
            && if [ "${DEPOTDOWNLOADER_VERSION}" = "latest" ]; then \
                DD_URL="https://github.com/SteamRE/DepotDownloader/releases/latest/download/${DD_ASSET}"; \
            else \
                DD_URL="https://github.com/SteamRE/DepotDownloader/releases/download/${DEPOTDOWNLOADER_VERSION}/${DD_ASSET}"; \
            fi \
            && curl -fsSL --retry 3 -o /tmp/dd.zip "${DD_URL}" \
            && mkdir -p /opt/depotdownloader \
            && unzip -oq /tmp/dd.zip -d /opt/depotdownloader \
            && rm -f /tmp/dd.zip \
            && chmod 755 /opt/depotdownloader/DepotDownloader \
            && DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 /opt/depotdownloader/DepotDownloader --version

COPY        ./srcds-update.sh /usr/local/bin/srcds-update
RUN         sed -i 's/\r$//' /usr/local/bin/srcds-update && chmod 755 /usr/local/bin/srcds-update

# Set the locale
RUN         sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && \
            locale-gen
ENV         LANG=en_US.UTF-8
ENV         LANGUAGE=en_US:en
ENV         LC_ALL=en_US.UTF-8

# Setup user and working directory
RUN         useradd -m -d /home/container -s /bin/bash container
USER        container
ENV         USER=container HOME=/home/container
WORKDIR     /home/container

STOPSIGNAL  SIGINT

COPY        --chown=container:container ./entrypoint.sh /entrypoint.sh
RUN         tr -d '\r' < /entrypoint.sh > /tmp/entrypoint.sh \
            && cat /tmp/entrypoint.sh > /entrypoint.sh && rm -f /tmp/entrypoint.sh \
            && chmod +x /entrypoint.sh
ENTRYPOINT  ["/usr/bin/tini", "-g", "--"]
CMD         ["/entrypoint.sh"]
