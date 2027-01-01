# Linux arm64/amd64 image for building simulator apps with xtool 2 beta.
# No Apple software is in this image: Xcode is mounted read-only by box.sh.

ARG TARGETARCH
FROM swift:6.4.4-noble@sha256:bebbd782deedca01bba833c13bc9c59fdedfe021d6ef297d257e2ea316998a64 AS base

ENV LANG=C.UTF-8 \
    APPIMAGE_EXTRACT_AND_RUN=1 \
    XTL_XCODE_APP=/opt/Xcode.app \
    PATH=/opt/llvm-darwin/bin:/usr/local/bin:$PATH \
    BAZELISK_HOME=/opt/bazelisk \
    USE_BAZEL_FALLBACK_VERSION=9.3.0 \
    BAZEL_REPO_CACHE=/root/.cache/bazel-repo \
    CC=/usr/bin/clang \
    OUT=/out

# xtool 2.0.0-beta.6, its matching LLVM toolset v1.4.0 (ld64.lld, llvm-lib,
# lipo, dsymutil, llvm-objcopy), Bazelisk v1.31.0 and Bazel 9.3.0.
FROM base AS arch-amd64
ADD --checksum=sha256:3a722e288c298378ca796495f5a50a27f0dc2f39690935d019073b5125a76f39 \
    https://github.com/xtool-org/xtool/releases/download/2.0.0-beta.6/xtool-x86_64.AppImage /tmp/xtool.AppImage
ADD --checksum=sha256:5abae4e4c74d1d9cef913ac5eb19069a05378fc79036bfc9b8e272d0670574a5 \
    https://github.com/xtool-org/darwin-tools-linux-llvm/releases/download/v1.4.0/toolset-x86_64.tar.gz /tmp/toolset.tar.gz
ADD --checksum=sha256:37c6c243a5a0d2cb6a16a74012c108c47ae9eb5c0455251881e66e7f393a4ce1 \
    https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-linux-amd64 /tmp/bazelisk
ADD --checksum=sha256:d302d22ed77ee5658b87857249baa579db84300ecebe0a1e9a357b5b20f80eb8 \
    https://github.com/bazelbuild/bazel/releases/download/9.3.0/bazel-9.3.0-linux-x86_64 /tmp/bazel

FROM base AS arch-arm64
ADD --checksum=sha256:fbd985cf947f6b1bbd90603bce507a2401caaebb78d64999dbca904c7b726f09 \
    https://github.com/xtool-org/xtool/releases/download/2.0.0-beta.6/xtool-aarch64.AppImage /tmp/xtool.AppImage
ADD --checksum=sha256:70c33f11284084b57d61b7072eb55795bf511aba8e8f6e15b1609e040f49a8a5 \
    https://github.com/xtool-org/darwin-tools-linux-llvm/releases/download/v1.4.0/toolset-aarch64.tar.gz /tmp/toolset.tar.gz
ADD --checksum=sha256:202bd85dfd6b427187ffa0cf4892dbae7796ddd37a66f69c75519260492c4aaf \
    https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-linux-arm64 /tmp/bazelisk
ADD --checksum=sha256:615cc2509819047e4930fe6643c5f01ebd705ccadf75e8f0b85f9b83cc6a6ca0 \
    https://github.com/bazelbuild/bazel/releases/download/9.3.0/bazel-9.3.0-linux-arm64 /tmp/bazel

FROM arch-${TARGETARCH} AS image
ARG TARGETARCH

RUN set -eux; \
    case "$TARGETARCH" in \
      amd64) BAZEL_FILE=bazel-9.3.0-linux-x86_64; BAZEL_SHA=d302d22ed77ee5658b87857249baa579db84300ecebe0a1e9a357b5b20f80eb8 ;; \
      arm64) BAZEL_FILE=bazel-9.3.0-linux-arm64; BAZEL_SHA=615cc2509819047e4930fe6643c5f01ebd705ccadf75e8f0b85f9b83cc6a6ca0 ;; \
      *) echo "unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    install -m 0755 /tmp/bazelisk /usr/local/bin/bazelisk; \
    ln -s /usr/local/bin/bazelisk /usr/local/bin/bazel; \
    mkdir -p /opt/bazelisk/downloads/sha256/"$BAZEL_SHA"/bin; \
    mv /tmp/bazel /opt/bazelisk/downloads/sha256/"$BAZEL_SHA"/bin/bazel; \
    chmod 0755 /opt/bazelisk/downloads/sha256/"$BAZEL_SHA"/bin/bazel; \
    mkdir -p /opt/bazelisk/downloads/metadata/bazelbuild; \
    printf '%s' "$BAZEL_SHA" > /opt/bazelisk/downloads/metadata/bazelbuild/"$BAZEL_FILE"; \
    mkdir -p /opt/llvm-darwin; \
    tar -xzf /tmp/toolset.tar.gz -C /opt/llvm-darwin; \
    test -x /opt/llvm-darwin/bin/ld64.lld; \
    chmod 0755 /tmp/xtool.AppImage; \
    mkdir -p /tmp/xtool-extract; \
    cd /tmp/xtool-extract; \
    /tmp/xtool.AppImage --appimage-extract >/dev/null; \
    mv /tmp/xtool-extract/squashfs-root /opt/xtool; \
    cd /; \
    rm -rf /tmp/xtool-extract /tmp/xtool.AppImage /tmp/toolset.tar.gz /tmp/bazelisk; \
    ln -s /opt/xtool/AppRun /usr/local/bin/xtool; \
    tc=$(find /opt/xtool -type d -name darwin-toolchain | head -n 1); \
    test -n "$tc"; \
    test -x "$tc/bin/OpenAppleMacrosServer"; \
    test -d "$tc/plugins"; \
    ln -s "$tc" /opt/xtool-darwin; \
    mkdir -p /root/.config/xtool/components /root/.cache/bazel /root/.cache/bazel-repo /out; \
    ln -s "$tc" /root/.config/xtool/components/darwin-toolchain; \
    swiftc --version; \
    ld64.lld --version; \
    xtool --version; \
    bazel --version

# The commands of macOS and Xcode that the Apple rules call (mac_tools/mac_tool.py), and the zip that packs the .ipa. Python and zip from Ubuntu's snapshot of one day
# (named as a source: the ARM mirror does not know apt's --snapshot).
RUN set -eux; \
    s=https://snapshot.ubuntu.com/ubuntu/20261215T000000Z; k=/usr/share/keyrings/ubuntu-archive-keyring.gpg; \
    for d in noble noble-updates noble-security; do echo "deb [signed-by=$k] $s $d main"; done > /tmp/day.list; \
    apt="apt-get -o Dir::Etc::sourcelist=/tmp/day.list -o Dir::Etc::sourceparts=- -o Acquire::Check-Valid-Until=false"; \
    $apt update; \
    $apt install -y --no-install-recommends python3-minimal libpython3-stdlib zip; \
    rm -rf /var/lib/apt/lists/* /tmp/day.list
COPY bazel/container.bazelrc /opt/ios_container.bazelrc
COPY mac_tools /opt/mac_tools
RUN set -eux; \
    # Bazel does not see these programs: their fingerprint in each step's environment makes a new image build anew.
    h=$(cat /opt/mac_tools/* /usr/local/bin/xtool "$(realpath /usr/bin/clang)" | sha256sum | cut -c1-16); \
    for f in action_env host_action_env; do echo "common:ios_container --$f=MAC_TOOLS=$h"; done >> /opt/ios_container.bazelrc; \
    mkdir -p /opt/mac_tools/bin /usr/libexec; \
    ln -s /opt/mac_tools/mac_tool.py /opt/mac_tools/bin/swiftc; \
    ln -s /opt/mac_tools/mac_tool.py /usr/libexec/PlistBuddy; \
    for t in xcrun codesign derq ditto lipo otool plutil strip sw_vers xcode-select; do \
      ln -sf /opt/mac_tools/mac_tool.py /usr/bin/$t; \
    done

WORKDIR /workspace
