#import "CBMenuBarPrivate.h"

#import <AppKit/NSScreen.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <string.h>

static const char *const kFrameworkPath =
    "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore";

NS_ASSUME_NONNULL_BEGIN

// Shapes of the private classes, declared as protocols so that calls go through normal
// Objective-C dispatch and ARC applies its usual rules (an -init… that returns nil or
// another object must not be released twice, which a raw objc_msgSend cast would do).
@protocol CBAssessmentModeConfiguration <NSObject>
- (nullable instancetype)initWithAllowedSystemItems:(NSArray<NSNumber *> *)systemItems
                            allowedBundleIdentifiers:(NSArray<NSString *> *)bundleIdentifiers;
@end

@protocol CBAssessmentModeAssertion <NSObject>
- (void)activateWithConfiguration:(id<CBAssessmentModeConfiguration>)configuration
                completionHandler:(void (^)(NSError *_Nullable error))handler;
- (void)invalidate;
@end

@protocol CBCenterHUDScreen <NSObject>
- (CGRect)_centerHUDMinimalObstructionFrame;
@end

@protocol CBEventStream <NSObject>
- (nullable instancetype)initWithLiveSource:(NSObject *)source;
- (void)setFilterPredicate:(NSPredicate *)predicate;
- (void)setEventHandler:(void (^)(id))handler;
- (void)setInvalidationHandler:(void (^)(void))handler;
- (void)activate;
- (void)invalidate;
@end

@interface CBActivityObservation : NSObject
@property (nonatomic, strong) id<CBEventStream> stream;
@end

@implementation CBActivityObservation
- (void)dealloc { [_stream invalidate]; }
@end

NS_ASSUME_NONNULL_END

// Objective-C type encodings verified on macOS 27.2.1 (26B131). They pin argument and
// return kinds, not the block's parameters (`@?` is any block). If Apple changes one,
// the API is treated as unavailable instead of being called with the wrong ABI.
static BOOL HasMethod(Class cls, NSString *selector, const char *encoding) {
    Method method = class_getInstanceMethod(cls, NSSelectorFromString(selector));
    if (method == NULL) { return NO; }
    const char *actual = method_getTypeEncoding(method);
    return actual != NULL && strcmp(actual, encoding) == 0;
}

@implementation CBMenuBarPrivate

+ (BOOL)isAvailable {
    static BOOL available = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (dlopen(kFrameworkPath, RTLD_NOW | RTLD_LOCAL) == NULL) { return; }
        Class config = NSClassFromString(@"MBAssessmentModeConfiguration");
        Class assertion = NSClassFromString(@"MBAssessmentModeAssertion");
        available = config != Nil && assertion != Nil
            && HasMethod(config, @"initWithAllowedSystemItems:allowedBundleIdentifiers:", "@32@0:8@16@24")
            && HasMethod(assertion, @"init", "@16@0:8")
            && HasMethod(assertion, @"activateWithConfiguration:completionHandler:", "v32@0:8@16@?24")
            && HasMethod(assertion, @"invalidate", "v16@0:8");
    });
    return available;
}

+ (nullable NSObject *)activateAllowingBundleIdentifiers:(NSArray<NSString *> *)bundleIdentifiers
                                             systemItems:(NSArray<NSNumber *> *)systemItems
                                              completion:(void (^)(NSError *_Nullable))completion {
    if (!self.isAvailable) { return nil; }

    // The framework expects NSArray (an NSSet throws), so copy defensively.
    id<CBAssessmentModeConfiguration> config =
        [(id<CBAssessmentModeConfiguration>)[NSClassFromString(@"MBAssessmentModeConfiguration") alloc]
            initWithAllowedSystemItems:[systemItems copy]
              allowedBundleIdentifiers:[bundleIdentifiers copy]];
    if (config == nil) { return nil; }

    NSObject<CBAssessmentModeAssertion> *assertion =
        (NSObject<CBAssessmentModeAssertion> *)[[NSClassFromString(@"MBAssessmentModeAssertion") alloc] init];
    if (assertion == nil) { return nil; }

    [assertion activateWithConfiguration:config completionHandler:[completion copy]];
    return assertion;
}

+ (CGRect)centerHUDFrameForScreen:(NSScreen *)screen {
    // Verified on macOS 27.3. A fixed notch is not a center HUD.
    if (!HasMethod(screen.class, @"_centerHUDMinimalObstructionFrame",
                   "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8")) { return CGRectZero; }
    return [(id<CBCenterHUDScreen>)screen _centerHUDMinimalObstructionFrame];
}

+ (nullable NSObject *)observeActivityStartsForPID:(pid_t)pid
                                          handler:(void (^)(void))handler
                                      invalidated:(void (^)(void))invalidated {
    // This optional API is independent of the assertion. Filter on the constant
    // format string, never on the rendered message or its arguments.
    static Class sourceClass, streamClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!dlopen("/System/Library/PrivateFrameworks/LoggingSupport.framework/LoggingSupport",
                    RTLD_NOW | RTLD_LOCAL)) { return; }
        Class source = NSClassFromString(@"OSLogEventLiveSource");
        Class stream = NSClassFromString(@"OSLogEventLiveStream");
        if (source && stream && HasMethod(source, @"init", "@16@0:8")
            && HasMethod(stream, @"initWithLiveSource:", "@24@0:8@16")
            && HasMethod(stream, @"setFilterPredicate:", "v24@0:8@16")
            && HasMethod(stream, @"setEventHandler:", "v24@0:8@?16")
            && HasMethod(stream, @"setInvalidationHandler:", "v24@0:8@?16")
            && HasMethod(stream, @"activate", "v16@0:8")
            && HasMethod(stream, @"invalidate", "v16@0:8")) {
            sourceClass = source;
            streamClass = stream;
        }
    });
    if (!streamClass) { return nil; }
    NSObject *source = [[sourceClass alloc] init];
    if (!source) { return nil; }
    id<CBEventStream> stream = [(id<CBEventStream>)[streamClass alloc] initWithLiveSource:source];
    if (!stream) { return nil; }
    [stream setFilterPredicate:[NSPredicate predicateWithFormat:
        @"processIdentifier == %d AND subsystem == 'com.apple.menubar' AND category == 'liveActivities' "
         "AND formatString BEGINSWITH 'Create client element for Live Activity:'", pid]];
    [stream setEventHandler:^(id event) { handler(); }];
    [stream setInvalidationHandler:[invalidated copy]];
    CBActivityObservation *token = [CBActivityObservation new];
    token.stream = stream;
    [stream activate];
    return token;
}

+ (void)invalidate:(nullable NSObject *)assertion {
    if (assertion == nil || ![assertion respondsToSelector:@selector(invalidate)]) { return; }
    [(id<CBAssessmentModeAssertion>)assertion invalidate];
}

@end
