# The Linux arm64 image that builds debug apps for the iOS simulator, Android and the web with rules_flutter (docs/flutter-container.md).
# Neither Apple's software nor the Android SDK is in it: `flutter-container` mounts the Mac's own, read-only.

FROM --platform=linux/arm64 swift:6.4.4-noble@sha256:bebbd782deedca01bba833c13bc9c59fdedfe021d6ef297d257e2ea316998a64 AS image

ENV LANG=C.UTF-8 \
    APPIMAGE_EXTRACT_AND_RUN=1 \
    XTL_XCODE_APP=/opt/Xcode.app \
    PATH=/opt/llvm-darwin/bin:/usr/local/bin:$PATH \
    BAZELISK_HOME=/opt/bazelisk \
    USE_BAZEL_FALLBACK_VERSION=9.3.0 \
    HOME=/home/builder \
    USER=builder \
    CC=/usr/bin/clang

# xtool 2.0.0-beta.6, its matching LLVM toolset v1.4.0 (ld64.lld, llvm-lib,
# lipo, dsymutil, llvm-objcopy), Bazelisk v1.31.0 and Bazel 9.3.0.
ADD --checksum=sha256:fbd985cf947f6b1bbd90603bce507a2401caaebb78d64999dbca904c7b726f09 \
    https://github.com/xtool-org/xtool/releases/download/2.0.0-beta.6/xtool-aarch64.AppImage /tmp/xtool.AppImage
ADD --checksum=sha256:70c33f11284084b57d61b7072eb55795bf511aba8e8f6e15b1609e040f49a8a5 \
    https://github.com/xtool-org/darwin-tools-linux-llvm/releases/download/v1.4.0/toolset-aarch64.tar.gz /tmp/toolset.tar.gz
ADD --checksum=sha256:202bd85dfd6b427187ffa0cf4892dbae7796ddd37a66f69c75519260492c4aaf \
    https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-linux-arm64 /tmp/bazelisk
ADD --checksum=sha256:615cc2509819047e4930fe6643c5f01ebd705ccadf75e8f0b85f9b83cc6a6ca0 \
    https://github.com/bazelbuild/bazel/releases/download/9.3.0/bazel-9.3.0-linux-arm64 /tmp/bazel
# CMake 3.31.6 and Ninja 1.12.1, for Android plugins with C or C++ sources.
ADD --checksum=sha256:b4cc788d63112b2749b40627e719eb5d3b8ed8f00c36d77189f4019cfe64bc9e \
    https://github.com/Kitware/CMake/releases/download/v3.31.6/cmake-3.31.6-linux-aarch64.tar.gz /tmp/cmake.tar.gz
ADD --checksum=sha256:5c25c6570b0155e95fce5918cb95f1ad9870df5768653afe128db822301a05a1 \
    https://github.com/ninja-build/ninja/releases/download/v1.12.1/ninja-linux-aarch64.zip /tmp/ninja.zip

RUN set -eux; \
    BAZEL_FILE=bazel-9.3.0-linux-arm64; BAZEL_SHA=615cc2509819047e4930fe6643c5f01ebd705ccadf75e8f0b85f9b83cc6a6ca0; \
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
    mkdir -p "$HOME/.config/xtool/components" /cache; \
    ln -s "$tc" "$HOME/.config/xtool/components/darwin-toolchain"; \
    # It runs as any user: the launcher gives it the one of the Mac, whose files it writes. Bazelisk adds other Bazels.
    chmod -R a+rX /opt; \
    swiftc --version; \
    ld64.lld --version; \
    xtool --version; \
    bazel --version; \
    find "$HOME" /opt/bazelisk -type d -exec chmod 0777 {} +; \
    chmod 1777 /cache

# The commands of macOS and Xcode that the Apple rules call (mac_tools/mac_tool.py), and the zip that packs the .ipa. The x86-64 C
# library is for Android's aapt2, which Google has for no other Linux. From Ubuntu's snapshot of one day (named as a
# source: the ARM mirror does not know apt's --snapshot), which now and then serves half an update: hence the retries.
RUN set -eux; \
    s=https://snapshot.ubuntu.com/ubuntu/20261215T000000Z; k=/usr/share/keyrings/ubuntu-archive-keyring.gpg; \
    for d in noble noble-updates noble-security; do echo "deb [arch=arm64,amd64 signed-by=$k] $s $d main"; done > /tmp/day.list; \
    apt="apt-get -o Dir::Etc::sourcelist=/tmp/day.list -o Dir::Etc::sourceparts=- -o Acquire::Check-Valid-Until=false"; \
    dpkg --add-architecture amd64; \
    n=0; until $apt -o APT::Update::Error-Mode=any update; do n=$((n + 1)); [ "$n" -lt 5 ]; rm -rf /var/lib/apt/lists/*; sleep 20; done; \
    $apt install -y --no-install-recommends python3-minimal libpython3-stdlib zip libc6:amd64 libstdc++6:amd64 zlib1g:amd64; \
    rm -rf /var/lib/apt/lists/* /tmp/day.list
COPY flutter-container image/container.py /opt/flutter_container/
COPY image/bazel/toolchains.bzl /opt/flutter_container/bazel/
# Under another name in this repository, where its labels mean nothing.
COPY image/bazel/BUILD.image /opt/flutter_container/bazel/BUILD.bazel
COPY image/bazel/ios/BUILD.image /opt/flutter_container/bazel/ios/BUILD.bazel
COPY image/bazel/macos/BUILD.image /opt/flutter_container/bazel/macos/BUILD.bazel
COPY image/bazel.bazelrc /etc/bazel.bazelrc
COPY image/mac_tools /opt/mac_tools
COPY image/ndk /opt/ndk
RUN set -eux; \
    # Bazel does not see these programs: their fingerprint in each step's environment makes a new image build anew.
    find /opt/mac_tools /opt/llvm-darwin/bin /opt/xtool/usr/bin "$(realpath /usr/bin/clang)" -type f -print0 \
      | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | cut -c1-16 > /opt/flutter_container/fingerprint; \
    ln -s /opt/flutter_container/container.py /usr/local/bin/container; \
    # A mounted project can belong to another user id than the one in the container.
    git config --system safe.directory '*'; \
    mkdir -p /opt/cmake; \
    tar -xzf /tmp/cmake.tar.gz -C /opt/cmake --strip-components=1 --exclude='*/doc' --exclude='*/man'; \
    python3 -m zipfile -e /tmp/ninja.zip /opt/cmake/bin; \
    chmod 0755 /opt/cmake/bin/ninja; \
    rm /tmp/cmake.tar.gz /tmp/ninja.zip; \
    # What an NDK has in bin (`container` puts it there).
    ln -s clang /opt/ndk/clang++; \
    for t in ld.lld lld llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-profdata llvm-ranlib llvm-symbolizer llvm-cov; do ln -s /usr/bin/$t /opt/ndk/$t; done; \
    ln -s /usr/bin/llvm-objcopy /opt/ndk/llvm-strip; \
    test -d /usr/lib/clang/21/include; \
    mkdir -p /opt/mac_tools/bin /usr/libexec; \
    ln -s /opt/mac_tools/mac_tool.py /opt/mac_tools/bin/swiftc; \
    ln -s /opt/mac_tools/mac_tool.py /usr/libexec/PlistBuddy; \
    for t in xcrun codesign derq ditto lipo otool plutil strip sw_vers xcode-select; do \
      ln -sf /opt/mac_tools/mac_tool.py /usr/bin/$t; \
    done

USER 1000:1000
WORKDIR /home/builder
CMD ["bash"]
