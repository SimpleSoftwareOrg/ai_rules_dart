# Internal to rules_flutter. No promise; may change in any release.

"""Running programs of compiled web modules, for rules_flutter."""

load("//dart/private:web_modules.bzl", _DartWebModuleSdkInfo = "DartWebModuleSdkInfo")

visibility("public")

DartWebModuleSdkInfo = _DartWebModuleSdkInfo
