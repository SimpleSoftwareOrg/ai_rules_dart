#import <Foundation/Foundation.h>

@interface RunnerHelper : NSObject
+ (NSString *)greeting;
@end

@implementation RunnerHelper
+ (NSString *)greeting {
  return @"hello";
}
@end
