"""What the 16 KB page check of `flutter_android_app` is when `page_size_check` is not set."""

# From this targetSdk on, Google Play requires 16 KB page support of 64-bit native libraries.
PLAY_16KB_TARGET_SDK = 35

def page_size_level(page_size_check, mode, target_sdk):
    """The level of the 16 KB page check of one app variant.

    Args:
      page_size_check: the attribute as the user set it: "warn", "error", "off", or None when unset.
      mode: the Flutter mode of the variant: "debug", "profile" or "release".
      target_sdk: the variant's targetSdk (an int; its minSdk when the pin has none, as Android reads it).

    Returns:
      "warn", "error" or "off". Unset, a release build that targets API level 35 or higher is checked
      as an error (Google Play refuses such an app), every other build warns.
    """
    if page_size_check != None:
        if page_size_check not in ("warn", "error", "off"):
            fail("android_model: `page_size_check` is \"warn\", \"error\" or \"off\", not %s" % repr(page_size_check))
        return page_size_check
    if mode == "release" and target_sdk >= PLAY_16KB_TARGET_SDK:
        return "error"
    return "warn"
