// The executable of `//link_app:app`. It names no plugin: the link passes `-ObjC`, which loads every
// object of the plugins' archives that defines an Objective-C class, so a symbol one of them leaves
// undefined fails the link.
#import <UIKit/UIKit.h>

int main(int argc, char *argv[]) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, nil);
  }
}
