"""Wrapper around the pin's `flutter_android_app` that lists `:jni` in `native_built_elsewhere`."""

load("@android_model//:defs.bzl", _flutter_android_app = "flutter_android_app")

def flutter_android_app_with_jni(name, **kwargs):
    return _flutter_android_app(
        name = name,
        native_built_elsewhere = [":jni"],
        **kwargs
    )
