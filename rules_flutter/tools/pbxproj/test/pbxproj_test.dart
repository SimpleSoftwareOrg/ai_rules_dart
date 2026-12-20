import 'package:pbxproj/pbxproj.dart';
import 'package:test/test.dart';

void main() {
  test('reads iOS bundle id, device families, and deployment target', () {
    const pbx = r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objects = {
    TEST_TGT = {
      isa = PBXNativeTarget;
      buildConfigurationList = TEST_CFG_LIST;
      name = RunnerTests;
      productType = "com.apple.product-type.bundle.unit-test";
    };
    APP_TGT = {
      isa = PBXNativeTarget;
      buildConfigurationList = APP_CFG_LIST;
      name = Runner;
      productType = "com.apple.product-type.application";
    };
    EXT_TGT = {
      isa = PBXNativeTarget;
      buildConfigurationList = EXT_CFG_LIST;
      name = NotificationService;
      productType = "com.apple.product-type.app-extension";
    };
    PROJ = {
      isa = PBXProject;
      buildConfigurationList = PROJ_CFG_LIST;
      targets = (
        APP_TGT,
        TEST_TGT,
        EXT_TGT,
      );
    };
    PROJ_CFG_LIST = {
      isa = XCConfigurationList;
      buildConfigurations = (PROJ_DBG, PROJ_REL);
    };
    PROJ_DBG = {
      isa = XCBuildConfiguration;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 16.0;
        TARGETED_DEVICE_FAMILY = "1,2";
      };
      name = Debug;
    };
    PROJ_REL = {
      isa = XCBuildConfiguration;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 16.0;
        TARGETED_DEVICE_FAMILY = "1,2";
      };
      name = Release;
    };
    APP_CFG_LIST = {
      isa = XCConfigurationList;
      buildConfigurations = (APP_DBG, APP_REL);
    };
    APP_DBG = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.example.myApp;
        PRODUCT_NAME = "$(TARGET_NAME)";
      };
      name = Debug;
    };
    APP_REL = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.example.myApp;
        PRODUCT_NAME = "$(TARGET_NAME)";
      };
      name = Release;
    };
    TEST_CFG_LIST = {
      isa = XCConfigurationList;
      buildConfigurations = (TEST_DBG);
    };
    TEST_DBG = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.example.myApp.RunnerTests;
      };
      name = Debug;
    };
  };
  rootObject = PROJ;
}
''';

    final PbxProjectSummary summary = readPbxproj(pbx, platform: 'ios');
    expect(summary.hasAppTarget, isTrue);
    expect(summary.bundleId, 'com.example.myApp');
    expect(summary.bundleIdIssue, isNull);
    expect(summary.families, <String>['iphone', 'ipad']);
    expect(summary.familiesIssue, isNull);
    expect(summary.minimumOsVersion, '16.0');
    expect(summary.minimumOsVersionIssue, isNull);
    expect(summary.productName, 'Runner');
    expect(summary.extensionTargets, <String>['NotificationService']);
  });

  test('resolves macOS settings through AppInfo.xcconfig', () {
    const pbx = '''
{
  objects = {
    APP_INFO_REF = {isa = PBXFileReference; path = Runner/Configs/AppInfo.xcconfig;};
    APP_TGT = {
      isa = PBXNativeTarget;
      buildConfigurationList = APP_CFG_LIST;
      name = Runner;
      productType = "com.apple.product-type.application";
    };
    PROJ = {
      isa = PBXProject;
      buildConfigurationList = PROJ_CFG_LIST;
      targets = (APP_TGT);
    };
    PROJ_CFG_LIST = {
      isa = XCConfigurationList;
      buildConfigurations = (PROJ_REL);
    };
    PROJ_REL = {
      isa = XCBuildConfiguration;
      buildSettings = {
        MACOSX_DEPLOYMENT_TARGET = 13.5;
      };
      name = Release;
    };
    APP_CFG_LIST = {
      isa = XCConfigurationList;
      buildConfigurations = (APP_REL);
    };
    APP_REL = {
      isa = XCBuildConfiguration;
      baseConfigurationReference = APP_INFO_REF;
      buildSettings = {};
      name = Release;
    };
  };
}
''';
    final Map<String, String> xcconfig = parseXcconfig('''
// App settings
PRODUCT_NAME = my_macos_app
PRODUCT_BUNDLE_IDENTIFIER = dev.example.macApp
PRODUCT_COPYRIGHT = Copyright © 2026
''');

    final PbxProjectSummary summary = readPbxproj(
      pbx,
      platform: 'macos',
      xcconfigsByName: <String, Map<String, String>>{
        'AppInfo.xcconfig': xcconfig,
      },
    );
    expect(summary.hasAppTarget, isTrue);
    expect(summary.bundleId, 'dev.example.macApp');
    expect(summary.minimumOsVersion, '13.5');
    expect(summary.productName, 'my_macos_app');
  });

  test('reports conflicting bundle ids and unresolved build variables', () {
    const conflictPbx = r'''
{
  objects = {
    APP_TGT = {
      isa = PBXNativeTarget;
      buildConfigurationList = APP_CFG_LIST;
      name = Runner;
      productType = "com.apple.product-type.application";
    };
    PROJ = {
      isa = PBXProject;
      buildConfigurationList = PROJ_CFG_LIST;
      targets = (APP_TGT);
    };
    PROJ_CFG_LIST = {isa = XCConfigurationList; buildConfigurations = ();};
    APP_CFG_LIST = {
      isa = XCConfigurationList;
      buildConfigurations = (APP_DBG, APP_REL);
    };
    APP_DBG = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = "com.example.app.dev";
        TARGETED_DEVICE_FAMILY = "1";
      };
      name = Debug;
    };
    APP_REL = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = "$(CUSTOM_BUNDLE_ID)";
        TARGETED_DEVICE_FAMILY = "1";
      };
      name = Release;
    };
  };
}
''';
    final PbxProjectSummary s1 = readPbxproj(conflictPbx, platform: 'ios');
    expect(s1.bundleId, isNull);
    expect(s1.bundleIdIssue, contains('CUSTOM_BUNDLE_ID'));
    expect(s1.families, <String>['iphone']);

    final String multiPbx = conflictPbx.replaceAll(
      r'"$(CUSTOM_BUNDLE_ID)"',
      'com.example.app',
    );
    final PbxProjectSummary s2 = readPbxproj(multiPbx, platform: 'ios');
    expect(s2.bundleId, isNull);
    expect(s2.bundleIdIssue, contains('differs across configurations'));
  });

  test('leaves inherited and modified build variables unresolved', () {
    const pbx = r'''
{
  objects = {
    APP_TGT = {
      isa = PBXNativeTarget;
      buildConfigurationList = APP_CFG_LIST;
      name = Runner;
      productType = "com.apple.product-type.application";
    };
    PROJ = {
      isa = PBXProject;
      buildConfigurationList = PROJ_CFG_LIST;
      targets = (APP_TGT);
    };
    PROJ_CFG_LIST = {
      isa = XCConfigurationList;
      buildConfigurations = (PROJ_REL);
    };
    PROJ_REL = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = "com.example.base";
        IPHONEOS_DEPLOYMENT_TARGET = 16.0;
      };
      name = Release;
    };
    APP_CFG_LIST = {
      isa = XCConfigurationList;
      buildConfigurations = (APP_REL);
    };
    APP_REL = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_NAME = "my_app";
        PRODUCT_BUNDLE_IDENTIFIER = "$(inherited).dev";
        IPHONEOS_DEPLOYMENT_TARGET = "$(inherited)";
      };
      name = Release;
    };
  };
}
''';
    final PbxProjectSummary s1 = readPbxproj(pbx, platform: 'ios');
    expect(s1.bundleId, isNull);
    expect(s1.bundleIdIssue, contains('inherited'));
    expect(s1.minimumOsVersion, isNull);
    expect(s1.minimumOsVersionIssue, contains('inherited'));

    final String modPbx = pbx.replaceAll(
      r'"$(inherited).dev"',
      r'"com.example.$(PRODUCT_NAME:rfc1034identifier)"',
    );
    final PbxProjectSummary s2 = readPbxproj(modPbx, platform: 'ios');
    expect(s2.bundleId, isNull);
    expect(s2.bundleIdIssue, contains('rfc1034identifier'));
  });
}
