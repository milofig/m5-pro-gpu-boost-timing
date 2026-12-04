#import <WebKit/WebKit.h>

@interface NSObject (FeatureDescriptor)
- (NSString *)name;
- (NSString *)key;
@end

@interface WKPreferences (TestFeatureFlags)
+ (NSArray *)_features;
+ (NSArray *)_experimentalFeatures;
+ (NSArray *)_internalDebugFeatures;
- (void)_setEnabled:(BOOL)enabled forFeature:(id)feature;
- (BOOL)_isEnabledForFeature:(id)feature;
@end

// This affects only this WKWebView's in-memory configuration.
int preferDisplayRate(WKPreferences *preferences) {
    if (![preferences respondsToSelector:@selector(_setEnabled:forFeature:)] ||
        ![preferences respondsToSelector:@selector(_isEnabledForFeature:)]) return 0;
    NSMutableArray *features = [NSMutableArray array];
    if ([WKPreferences respondsToSelector:@selector(_features)]) [features addObjectsFromArray:[WKPreferences _features]];
    if ([WKPreferences respondsToSelector:@selector(_experimentalFeatures)]) [features addObjectsFromArray:[WKPreferences _experimentalFeatures]];
    if ([WKPreferences respondsToSelector:@selector(_internalDebugFeatures)]) [features addObjectsFromArray:[WKPreferences _internalDebugFeatures]];
    for (id feature in features) {
        if ([feature respondsToSelector:@selector(key)] &&
            [[feature key] rangeOfString:@"PreferPageRenderingUpdatesNear60FPS" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            [preferences _setEnabled:NO forFeature:feature];
            return ![preferences _isEnabledForFeature:feature];
        }
    }
    return 0;
}
