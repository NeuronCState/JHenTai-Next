#if __has_include("flutter_onnxruntime_objc/SessionOptionsHelper.h")
#import "flutter_onnxruntime_objc/SessionOptionsHelper.h"
#else
#import "SessionOptionsHelper.h"
#endif
#import "ort_session_internal.h"
#import "cxx_api.h"

#include <cstdint>
#include <cstring>
#include <exception>

// `CXXAPIOrtSessionOptions` comes from a private header of onnxruntime-objc,
// vendored for exactly the versions pinned by this plugin: 1.23.0 (CocoaPods)
// and 1.28.0 (Swift Package Manager tag 1.28.1). A different pin must fail the
// build until vendor/ort_session_internal.h has been re-diffed.
static_assert(ORT_API_VERSION == 23 || ORT_API_VERSION == 28,
              "Unverified onnxruntime version: re-diff vendor/ort_session_internal.h and update SessionOptionsHelper.mm");

// The linked runtime must also match, or the private method is not called.
static BOOL JHOrtPrivateApiAvailable(void) {
    const char *version = OrtGetApiBase()->GetVersionString();
    return (strcmp(version, "1.23.0") == 0 || strcmp(version, "1.28.0") == 0) &&
           [ORTSessionOptions instancesRespondToSelector:@selector(CXXAPIOrtSessionOptions)];
}

@implementation SessionOptionsHelper

+ (BOOL)addFreeDimensionOverridesByName:(NSDictionary<NSString *, NSNumber *> *)overrides
                       toSessionOptions:(ORTSessionOptions *)sessionOptions
                                  error:(NSError **)error {
    if (!JHOrtPrivateApiAvailable()) {
        // Overrides are an optimization for fixed-size tiles: the session is
        // still valid without them.
        NSLog(@"flutter_onnxruntime: onnxruntime %s is not a verified version; "
              @"freeDimensionOverrides disabled",
              OrtGetApiBase()->GetVersionString());
        return YES;
    }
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
