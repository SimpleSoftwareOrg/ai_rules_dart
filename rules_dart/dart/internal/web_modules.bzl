# Internal to rules_flutter. No promise; may change in any release.

"""Running programs of compiled web modules, for rules_flutter and the e2e tests."""

load("//dart/private:web_modules.bzl", _DartWebModuleSdkInfo = "DartWebModuleSdkInfo")
load("//dart/private:web_modules_test.bzl", _web_modules_test = "web_modules_test")

visibility("public")

DartWebModuleSdkInfo = _DartWebModuleSdkInfo
web_modules_test = _web_modules_test
