# An app with code assets keeps its own kernel per ABI: the same bytes as on main.
for s in BASE HEAD; do cd "${!s}/rules_flutter/e2e/build_hooks"; bz build -c opt --platforms=@rules_flutter//flutter/platforms:android_arm64 //:app_flutter
  echo "$s: $(cd -L bazel-bin/ && sha256sum app_flutter*.dill app_flutter*.so app_flutter*native_assets.json 2>/dev/null | cut -c1-16,65- | tr '\n' ' ')" | sum; done
