#if __has_include("flutter_onnxruntime_objc/SessionOptionsHelper.h")
#import "flutter_onnxruntime_objc/SessionOptionsHelper.h"
#else
#import "SessionOptionsHelper.h"
#endif
#import "ort_session_internal.h"
#import "cxx_api.h"

#include <cstdint>
#include <exception>

@implementation SessionOptionsHelper

+ (BOOL)addFreeDimensionOverridesByName:(NSDictionary<NSString *, NSNumber *> *)overrides
                       toSessionOptions:(ORTSessionOptions *)sessionOptions
                                  error:(NSError **)error {
    try {
        Ort::SessionOptions &cxxOptions = [sessionOptions CXXAPIOrtSessionOptions];
        for (NSString *dimName in overrides) {
            NSNumber *dimValueNumber = overrides[dimName];
            int64_t dimValue = dimValueNumber.longLongValue;
            if (dimName.length == 0 || dimValue <= 0) {
                if (error) {
                    *error = [NSError errorWithDomain:@"com.masicai.flutter_onnxruntime"
                                                 code:-2
                                             userInfo:@{
                                                 NSLocalizedDescriptionKey:
                                                     @"freeDimensionOverrides must map non-empty names to positive integers"
                                             }];
                }
                return NO;
            }
            cxxOptions.AddFreeDimensionOverrideByName(dimName.UTF8String, dimValue);
        }
        return YES;
    } catch (const std::exception &e) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.masicai.flutter_onnxruntime"
                                         code:-1
                                     userInfo:@{
                                         NSLocalizedDescriptionKey: [NSString stringWithUTF8String:e.what()]
                                     }];
        }
        return NO;
    }
}

@end
