#import <Foundation/Foundation.h>
#if __has_include(<onnxruntime_objc/ort_session.h>)
#import <onnxruntime_objc/ort_session.h>
#else
#import "ort_session.h"
#endif

NS_ASSUME_NONNULL_BEGIN

/// Helper class exposing ORT C++ API `AddFreeDimensionOverrideByName` on
/// `ORTSessionOptions`, allowing CoreML/ANE to compile static graphs for
/// fixed-size tiled inference models.
@interface SessionOptionsHelper : NSObject

+ (BOOL)addFreeDimensionOverridesByName:(NSDictionary<NSString *, NSNumber *> *)overrides
                       toSessionOptions:(ORTSessionOptions *)sessionOptions
                                  error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
