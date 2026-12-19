#import "UmbrellaPickerPlugin.h"

@implementation UmbrellaPickerPlugin

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  FlutterMethodChannel *channel = [FlutterMethodChannel methodChannelWithName:@"umbrella_picker"
                                                              binaryMessenger:[registrar messenger]];
  UmbrellaPickerPlugin *instance = [[UmbrellaPickerPlugin alloc] init];
  [registrar addMethodCallDelegate:instance channel:channel];
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  if ([@"line" isEqualToString:call.method]) {
    result(@"umbrella_picker objc: its own framework module map");
  } else {
    result(FlutterMethodNotImplemented);
  }
}

@end
