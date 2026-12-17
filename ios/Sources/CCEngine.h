// SPDX-License-Identifier: GPL-3.0-or-later
#import <UIKit/UIKit.h>
NS_ASSUME_NONNULL_BEGIN
@interface CCEngine : NSObject
+ (NSString *)appGroup;
// YES when this install can write at all: a working worse_query (App Group and
// a system it still answers on), or the built-in Hotd0g chain.
+ (BOOL)accessAvailable;
// Which channel is in use, for the self-check and diagnostics.
+ (NSString *)accessChannel;
// Whether worse_query can answer on this system at all: published on iOS 26 and
// gone from 27.3. Later builds use Hotd0g even with an App Group.
+ (BOOL)worseQuerySupported;
// Hotd0g 的纯版本载体策略；不会建立 XPC 连接。
+ (BOOL)hotd0gCarrierRequiredForMajor:(NSInteger)major;
// 缓存的 Hotd0g 握手与目标授权报告（ok、stage、detail、error、ms、
// carrierRequired、route）。
+ (NSDictionary *)hotd0gProbe:(BOOL)force;
// How this build is signed (bundleIdentifier, applicationIdentifier,
// matchesBundle, summary, …). A mismatch is why the service refuses a
// re-signed build before any bookmark is sent.
+ (NSDictionary *)signingInfo;
// Why the last Hotd0g grant was refused ("stage：message"), or an empty string.
// The stage names the step that failed, which is what tells a missing carrier
// apart from a refused socket.
+ (NSString *)hotd0gFailure;
+ (NSString *)logs;
+ (void)cancelScan;
+ (NSDictionary *)discover:(BOOL)allowFullScan;
+ (nullable UIImage *)decodeBitmap:(NSData *)data;
+ (nullable UIImage *)preview:(NSString *)path;
+ (NSDictionary *)encode:(UIImage *)image to:(NSString *)path;
+ (NSDictionary *)saveSnapshot:(NSArray<NSDictionary *> *)targets;
+ (NSArray<NSDictionary *> *)snapshots;
+ (NSDictionary *)restoreDefaults:(NSDictionary<NSString *, NSData *> *)images;
+ (NSDictionary *)clearWallpaperImages;
+ (NSDictionary *)apply:(NSDictionary *)target source:(NSString *)source;
+ (NSDictionary *)verify:(NSDictionary *)target source:(NSString *)source;
// Pure recovery selection, shared by startup maintenance and regression tests.
+ (NSDictionary *)cacheRecoveryPlan:(NSDictionary *)records files:(NSArray *)files root:(NSString *)root NS_SWIFT_NAME(cacheRecoveryPlan(records:files:root:));
+ (NSDictionary *)recoverySource:(nullable NSData *)backup loose:(nullable NSData *)loose NS_SWIFT_NAME(recoverySource(backup:loose:));
+ (NSArray<NSString *> *)resumedWallpaperNames:(NSDictionary *)replacements records:(NSDictionary *)records root:(NSString *)root
    NS_SWIFT_NAME(resumedWallpaperNames(replacements:records:root:));
+ (BOOL)canReplaceRegeneratedWallpaper:(NSData *)current original:(NSData *)original custom:(NSData *)custom
    NS_SWIFT_NAME(canReplaceRegeneratedWallpaper(current:original:custom:));
+ (NSArray *)wallpaperDiagnosticHistory;
+ (NSDictionary *)selfCheck;
+ (nullable NSArray<NSDictionary *> *)availableWallpaperFiles;
+ (NSDictionary *)maintainWallpaperCache:(NSDictionary<NSString *, NSData *> *)defaults;
+ (BOOL)hasWallpaperRecoveryCopies NS_SWIFT_NAME(hasWallpaperRecoveryCopies());
+ (NSDictionary *)maintainWallpaperCacheInBackground:(BOOL)background
                                           cancelled:(BOOL (^)(void))cancelled
    NS_SWIFT_NAME(maintainWallpaperCache(inBackground:cancelled:));
+ (NSDictionary *)repairCache:(NSDictionary *)target;
+ (NSDictionary *)unlockWallpapers;
+ (NSArray<NSDictionary *> *)backups;
+ (NSDictionary *)restore:(NSString *)backup;

@end
NS_ASSUME_NONNULL_END
