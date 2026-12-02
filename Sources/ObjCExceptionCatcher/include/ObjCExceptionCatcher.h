#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Bridges an Objective-C `@try/@catch` to Swift. Swift cannot catch
/// `NSException`s thrown by system frameworks (e.g. CoreText raising a
/// nil-insert during text layout); this runs `tryBlock` inside an ObjC
/// exception handler so such a failure is reported instead of aborting.
@interface ObjCExceptionCatcher : NSObject

/// Runs `block` inside an ObjC exception handler. Returns `nil` on success,
/// or the caught exception's reason (name, if no reason) on failure.
+ (nullable NSString *)catchException:(NS_NOESCAPE void (^)(void))block;

@end

NS_ASSUME_NONNULL_END
