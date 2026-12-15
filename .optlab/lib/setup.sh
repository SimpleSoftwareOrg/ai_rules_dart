# Android packages, Maven mirror, and one output base per checkout.
export NDK_VERSION=28.2.13676358 PACKAGES="platforms;android-34 platforms;android-35 platforms;android-36 build-tools;36.0.0" ATTEMPT_SECONDS=600 ATTEMPTS=3
bash "$HEAD/rules_flutter/.github/actions/android-ndk/install.sh" >/tmp/sdk.log 2>&1 || { tail -50 /tmp/sdk.log; exit 1; }
echo "common --downloader_config=$HEAD/rules_flutter/.github/actions/android-ndk/maven-mirror.cfg" | sudo tee -a /etc/bazel.bazelrc >/dev/null
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/$NDK_VERSION"
cat >> ~/.bazelrc <<R
common --repo_env=ANDROID_HOME=$ANDROID_HOME
common --repository_cache=$RUNNER_TEMP/repo-cache
common --http_timeout_scaling=2
common --noshow_progress
common --color=no
R
sum() { tee -a "$GITHUB_STEP_SUMMARY"; }
