// SPDX-License-Identifier: GPL-3.0-or-later
#import "CCEngine.h"
#import "WQAccess.h"
#import "hotd0g.h"
#import <dlfcn.h>
#import <CommonCrypto/CommonDigest.h>
#import <errno.h>
#import <fcntl.h>
#import <objc/message.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *const CCIdentifier = @"com.apple.CarPlayWallpaper";
static NSString *const CCParent = @"/private/var/mobile/Containers/Data/Application";
static BOOL CCAllowFullScan;
static NSMutableSet<NSString *> *CCRoots;
static WQScanCancellation *CCScan;
static BOOL CCConfirm(NSString *what, int64_t ids, double seconds) {
    wq_log(@"CarVista scan: %@, %lld ids, estimate %.0f seconds", what, ids, seconds);
    return CCAllowFullScan;
}
static void CCProgress(int64_t done, int64_t total, BOOL finished) {
    if (finished) wq_log(@"CarVista container scan finished: %lld/%lld", done, total);
}
static NSDictionary *CCFail(NSString *text) { return @{@"ok": @NO, @"message": text ?: @"操作失败"}; }
static NSString *const CCSuppressWallpaperFillKey = @"CarVistaSuppressWallpaperFillUntil";
static NSString *const CCResumedWallpaperCopiesKey = @"CarVistaResumedWallpaperCopies";
static NSString *const CCCustomWallpaperChoicesKey = @"CarVistaCustomWallpaperChoices";
static BOOL CCWallpaperFillSuppressed(void) {
    return [NSUserDefaults.standardUserDefaults doubleForKey:CCSuppressWallpaperFillKey] > [NSDate date].timeIntervalSince1970;
}
static NSString *CCCanonical(NSString *path) {
    NSString *p = path.stringByStandardizingPath;
    if ([p hasPrefix:@"/var/"]) p = [@"/private" stringByAppendingString:p];
    return p;
}
static void CCSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CCRoots = NSMutableSet.new;
        wq_set_container_label_resolver(wq_bundle_id_for_container);
        wq_set_container_list_provider(wq_ls_container_paths);
        wq_set_full_scan_ui(CCConfirm, CCProgress);
    });
}
static NSString *CCWallpaperDirectory(NSString *root);
static BOOL CCNoteConfirms(NSString *root);
// The deepest cache folder is only ever created inside the CarPlay wallpaper
// container, so holding it identifies the container by its contents. iOS drops
// that folder now and then, which is exactly why the remembered path and the
// note matter: they survive a cleared cache and let the folder be rebuilt.
static BOOL CCShapeConfirms(NSString *path) {
    struct stat st;
    NSString *dir = CCWallpaperDirectory(path);
    // Plain lstat on purpose: proving the shape must never cost a chain round
    // trip. Sweeping a few hundred candidate containers with wq_stat would ask
    // for an extension per container and exhaust the grant cache.
    return lstat(dir.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode) && !S_ISLNK(st.st_mode);
}
// A container verified earlier is still ours when its identifier can no longer be
// read: 27.3 has no query channel, and reading the xattr needs an extension that
// may not be available. A label that reads and disagrees is different — that
// container belongs to someone else, whatever the defaults say.
static BOOL CCRootTrusted(NSString *path) {
    NSString *p = CCCanonical(path);
    // Only the CarPlay container holds that cache folder, so its presence is
    // proof enough and costs one stat instead of a label round trip.
    if (CCShapeConfirms(p)) return YES;
    NSString *label = wq_container_label(p);
    if (label.length) return [label isEqualToString:CCIdentifier];
    NSString *remembered = [NSUserDefaults.standardUserDefaults stringForKey:@"CCContainer"];
    if (remembered.length && [CCCanonical(remembered) isEqualToString:p]) return YES;
    if (CCNoteConfirms(p)) return YES;
    return NO;
}
static BOOL CCRegisterRoot(NSString *path) {
    NSString *p = CCCanonical(path);
    if (![p.stringByDeletingLastPathComponent isEqualToString:CCParent]) return NO;
    if (![[NSUUID alloc] initWithUUIDString:p.lastPathComponent]) return NO;
    if (!CCRootTrusted(p)) return NO;
    @synchronized (CCRoots) { [CCRoots addObject:p]; }
    return YES;
}
static NSString *CCKeptDirectory(NSString *root);
static NSString *const CCWallpaperDirectoryRecordsKey = @"CarVistaWallpaperDirectories";
static NSDictionary<NSString *, NSString *> *CCWallpaperDirectoryRecords(void) {
    NSDictionary *stored = [NSUserDefaults.standardUserDefaults dictionaryForKey:CCWallpaperDirectoryRecordsKey];
    return [stored isKindOfClass:NSDictionary.class] ? stored : @{};
}
static NSString *CCRememberedWallpaperDirectory(NSString *root) {
    NSString *path = CCWallpaperDirectoryRecords()[root];
    return [path isKindOfClass:NSString.class] ? path : @"";
}
static void CCRememberWallpaperDirectory(NSString *root, NSString *path) {
    if (!root.length || !path.length) return;
    NSMutableDictionary *records = [CCWallpaperDirectoryRecords() mutableCopy];
    if ([records[root] isEqual:path]) return;
    records[root] = path;
    [NSUserDefaults.standardUserDefaults setObject:records forKey:CCWallpaperDirectoryRecordsKey];
}
// Plain lstat: naming the folder must never cost a chain round trip.
static BOOL CCDirectoryExists(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode) && !S_ISLNK(st.st_mode);
}
static NSString *CCDefaultWallpaperDirectory(NSString *root) {
    return [CCCanonical(root) stringByAppendingPathComponent:@"Library/Caches/MappedImageCache/com.apple.CarPlayApp.wallpaper-images"];
}
// The cache namespace has not always carried this exact name, and iOS deletes the
// folder whenever it rebuilds the cache. Prefer whatever actually exists under
// MappedImageCache, and fall back to the canonical name so repair can recreate it.
static NSString *CCWallpaperDirectory(NSString *root) {
    NSString *canonical = CCCanonical(root);
    NSString *remembered = CCRememberedWallpaperDirectory(canonical);
    if (remembered.length && CCDirectoryExists(remembered)) return remembered;
    NSString *fixed = CCDefaultWallpaperDirectory(canonical);
    if (CCDirectoryExists(fixed)) {
        CCRememberWallpaperDirectory(canonical, fixed);
        return fixed;
    }
    NSString *mapped = [canonical stringByAppendingPathComponent:@"Library/Caches/MappedImageCache"];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:mapped error:nil]) {
        if (![name.lowercaseString hasSuffix:@"wallpaper-images"]) continue;
        NSString *candidate = [mapped stringByAppendingPathComponent:name];
        if (!CCDirectoryExists(candidate)) continue;
        CCRememberWallpaperDirectory(canonical, candidate);
        return candidate;
    }
    return fixed;
}
// Ask the channel for the grant the write path actually uses, not for the
// containers root above it. iOS clears the wallpaper cache now and then and the
// deepest folders go with it, so walk up from the remembered cache folder to the
// first directory that still exists — Library/Caches is the last one a cleared
// cache leaves behind.
static NSString *CCHotd0gProbeTarget(void) {
    NSString *root = [NSUserDefaults.standardUserDefaults stringForKey:@"CCContainer"];
    if (root.length) {
        NSString *canonical = CCCanonical(root);
        NSString *mapped = [canonical stringByAppendingPathComponent:@"Library/Caches/MappedImageCache"];
        NSString *caches = [canonical stringByAppendingPathComponent:@"Library/Caches"];
        for (NSString *candidate in @[CCWallpaperDirectory(canonical), mapped, caches, canonical]) {
            if (CCDirectoryExists(candidate)) return candidate;
        }
    }
    return @"/private/var/mobile/Containers";
}
// Recreate only the fixed cache hierarchy in an identity-checked container.
// Validate top-down so an unavailable parent or symlink is never followed.
static BOOL CCEnsureWallpaperDirectory(NSString *root, NSString **errorText) {
    if (!CCRegisterRoot(root)) {
        if (errorText) *errorText = @"壁纸容器身份无法确认。";
        return NO;
    }
    NSString *cursor = CCCanonical(root);
    // A renamed cache folder that already exists is the folder the system reads;
    // rebuilding the canonical one beside it would only add a second, unused copy.
    if (CCDirectoryExists(CCWallpaperDirectory(root))) return YES;
    NSArray *parts = @[@"", @"Library", @"Caches", @"MappedImageCache", @"com.apple.CarPlayApp.wallpaper-images"];
    for (NSString *part in parts) {
        if (part.length) cursor = [cursor stringByAppendingPathComponent:part];
        struct stat st;
        errno = 0;
        if (!wq_stat(cursor, &st)) {
            if (!part.length || errno != ENOENT) {
                if (errorText) *errorText = @"壁纸缓存目录无法访问，未重建。";
                return NO;
            }
            BOOL created = wq_create_dir(cursor, errorText);
            // Another process may have created it. Recheck its type either way.
            if (!wq_stat(cursor, &st)) return NO;
            if (!created && errorText) *errorText = nil;
        }
        if (!S_ISDIR(st.st_mode) || S_ISLNK(st.st_mode)) {
            if (errorText) *errorText = @"壁纸缓存路径不是普通目录，未重建。";
            return NO;
        }
    }
    return YES;
}
// The cache names change shape between releases: "CARWallpaperBlue-Dark-1" on one
// generation, "CARWallpaper2024BlueDynamic-Dark-11" on another, and no trailing
// number at all on others ("CARWallpaper2022ColorDynamic-Dark"). Parse from the
// right — prefix, group (may contain dashes), appearance, optional version — so a
// new group vocabulary never needs a code change.
static BOOL CCWallpaperParseName(NSString *name, NSString **groupOut, NSString **appearanceOut, NSInteger *versionOut) {
    if (![name isKindOfClass:NSString.class] || ![name.pathExtension.lowercaseString isEqualToString:@"cpbitmap"]) return NO;
    NSString *base = name.stringByDeletingPathExtension;
    if (![base.lowercaseString hasPrefix:@"carwallpaper"]) return NO;
    NSString *rest = [base substringFromIndex:[@"CARWallpaper" length]];
    NSArray<NSString *> *parts = [rest componentsSeparatedByString:@"-"];
    if (parts.count < 2) return NO;
    NSUInteger end = parts.count;
    NSInteger version = 0;
    NSString *tail = parts.lastObject;
    if (tail.length && [tail rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound) {
        version = tail.integerValue;
        if (version <= 0 || parts.count < 3) return NO;
        end = parts.count - 1;
    }
    NSString *appearance = parts[end - 1];
    if (![appearance.lowercaseString isEqualToString:@"dark"] && ![appearance.lowercaseString isEqualToString:@"light"]) return NO;
    NSString *group = [[parts subarrayWithRange:NSMakeRange(0, end - 1)] componentsJoinedByString:@"-"];
    if (!group.length) return NO;
    if (groupOut) *groupOut = group;
    if (appearanceOut) *appearanceOut = appearance;
    if (versionOut) *versionOut = version;
    return YES;
}
static BOOL CCWallpaperName(NSString *name) {
    return CCWallpaperParseName(name, NULL, NULL, NULL);
}

// A new Dark/Light sibling may be created beside an existing cache file.
// The file itself must not exist yet; every parent must be a real directory.
static BOOL CCCreateWallpaperDestination(NSString *path) {
    NSString *p = CCCanonical(path);
    if (!CCWallpaperName(p.lastPathComponent)) return NO;
    NSArray *roots;
    @synchronized (CCRoots) { roots = CCRoots.allObjects; }
    for (NSString *root in roots) {
        if (![p.stringByDeletingLastPathComponent isEqualToString:CCWallpaperDirectory(root)] || !CCRootTrusted(root)) continue;
        NSString *cursor = p.stringByDeletingLastPathComponent;
        while ([cursor hasPrefix:[root stringByAppendingString:@"/"]] || [cursor isEqualToString:CCCanonical(root)]) {
            struct stat st;
            if (!wq_stat(cursor, &st) || !S_ISDIR(st.st_mode) || S_ISLNK(st.st_mode)) return NO;
            if ([cursor isEqualToString:CCCanonical(root)]) return YES;
            cursor = cursor.stringByDeletingLastPathComponent;
        }
    }
    return NO;
}
static BOOL CCAllowed(NSString *path) {
    NSString *p = CCCanonical(path);
    if (!CCWallpaperName(p.lastPathComponent)) return NO;
    NSArray *roots;
    @synchronized (CCRoots) { roots = CCRoots.allObjects; }
    for (NSString *root in roots) {
        // Recheck identity on every mutation; never accept an arbitrary path.
        if (![p.stringByDeletingLastPathComponent isEqualToString:CCWallpaperDirectory(root)] || !CCRootTrusted(root)) continue;
        NSString *cursor = p;
        while ([cursor hasPrefix:[root stringByAppendingString:@"/"]]) {
            struct stat st;
            if (!wq_stat(cursor, &st) || S_ISLNK(st.st_mode)) return NO;
            cursor = cursor.stringByDeletingLastPathComponent;
        }
        return YES;
    }
    return NO;
}
static UIImage *CCDecode(NSData *data) {
    if (!data.length) return nil;
    typedef CFArrayRef (*Decoder)(CFDataRef, void *, int, void *);
    static Decoder decode;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/AppSupport.framework/AppSupport", RTLD_LAZY);
        if (handle) {
            decode = (Decoder)dlsym(handle, "CPBitmapCreateImagesFromData");
            if (!decode) decode = (Decoder)dlsym(handle, "_CPBitmapCreateImagesFromData");
        }
        if (!decode) decode = (Decoder)dlsym(RTLD_DEFAULT, "CPBitmapCreateImagesFromData");
        if (!decode) decode = (Decoder)dlsym(RTLD_DEFAULT, "_CPBitmapCreateImagesFromData");
    });
    if (!decode) return nil;
    CFArrayRef array = decode((__bridge CFDataRef)data, NULL, 1, NULL);
    if (!array) return nil;
    UIImage *image = nil;
    if (CFGetTypeID(array) == CFArrayGetTypeID() && CFArrayGetCount(array)) {
        CFTypeRef first = CFArrayGetValueAtIndex(array, 0);
        if (first && CFGetTypeID(first) == CGImageGetTypeID()) image = [UIImage imageWithCGImage:(CGImageRef)first];
    }
    CFRelease(array);
    return image;
}
static NSString *CCNotePath(NSString *root) {
    return [root stringByAppendingPathComponent:@"Library/Caches/CarVista.note"];
}
// The note lives in the CarPlay container, which is not removed when CarVista is
// reinstalled. UserDefaults is wiped by a reinstall, so the note is what lets
// the next install choose the same wallpaper container.
static BOOL CCNoteConfirms(NSString *root) {
    NSData *data = wq_read(CCNotePath(root), 1024, NULL);
    if (!data.length) return NO;
    NSString *saved = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return [CCCanonical(saved) isEqualToString:CCCanonical(root)];
}
static void CCRemember(NSString *root) {
    NSString *canonical = CCCanonical(root);
    [NSUserDefaults.standardUserDefaults setObject:canonical forKey:@"CCContainer"];
    NSData *data = [canonical dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return;
    NSString *note = CCNotePath(canonical);
    if (!wq_write(note, data, NULL)) wq_create_file(note, data, NULL);
}
static NSString *CCKeptDirectory(NSString *root) {
    return [root stringByAppendingPathComponent:@"Documents/CarVista"];
}
static NSArray *CCWalkFrom(NSString *root, NSString *start, NSString *skip, NSMutableArray *issues, WQScanCancellation *scan) {
    NSMutableArray *queue = [NSMutableArray arrayWithObject:start];
    NSMutableArray *files = NSMutableArray.new;
    NSMutableSet *seen = NSMutableSet.new;
    NSUInteger count = 0;
    while (queue.count && count < 20000 && !scan.isCancelled) {
        @autoreleasepool {
        NSString *dir = queue.lastObject;
        [queue removeLastObject];
        NSString *error = nil;
        NSArray *names = wq_list(dir, &error);
        if (!names) { [issues addObject:[NSString stringWithFormat:@"%@: %@", dir, error ?: @"无法列出目录"]]; continue; }
        for (NSString *listed in names) {
            NSString *name = listed;
            if (scan.isCancelled) break;
            if (++count > 20000) break;
            if ([name isEqualToString:@"."] || [name isEqualToString:@".."] || [name containsString:@"/"]) continue;
            NSString *path = [dir stringByAppendingPathComponent:name];
            if (skip.length && [CCCanonical(path) hasPrefix:skip]) continue;
            struct stat st;
            if (!wq_stat(path, &st)) { [issues addObject:[NSString stringWithFormat:@"无法检查 %@", path]]; continue; }
            if (S_ISLNK(st.st_mode)) {
                char link[1024];
                ssize_t n = readlink(path.fileSystemRepresentation, link, sizeof(link) - 1);
                if (n <= 0) continue;
                link[n] = 0;
                NSString *target = [NSString stringWithUTF8String:link];
                if (![target hasPrefix:@"/"]) target = [dir stringByAppendingPathComponent:target];
                target = CCCanonical(target);
                if (![target hasPrefix:[CCCanonical(root) stringByAppendingString:@"/"]]) continue;
                path = target;
                name = path.lastPathComponent;
                if (!wq_stat(path, &st) || !S_ISREG(st.st_mode)) continue;
            }
            if (S_ISDIR(st.st_mode)) {
                if (path.pathComponents.count - start.pathComponents.count < 10) [queue addObject:path];
                else [issues addObject:[NSString stringWithFormat:@"达到目录深度限制：%@", path]];
            } else if (S_ISREG(st.st_mode) && [name.pathExtension.lowercaseString isEqualToString:@"cpbitmap"]) {
                @autoreleasepool {
                if (files.count >= 200) { [issues addObject:@"达到 200 个缓存文件上限"]; return files; }
                path = CCCanonical(path);
                if ([seen containsObject:path]) continue;
                [seen addObject:path];
                NSDictionary *version = wq_file_version(path);
                if (!version) continue;
                UIImage *image = CCDecode(wq_read(path, 0, &error));
                NSString *mode = [name.lowercaseString containsString:@"dark"] ? @"深色" : [name.lowercaseString containsString:@"light"] ? @"浅色" : @"未知";
                [files addObject:@{@"path":path, @"name":name, @"mode":mode, @"bytes":@(st.st_size),
                    @"width":@(image.CGImage ? CGImageGetWidth(image.CGImage) : 0),
                    @"height":@(image.CGImage ? CGImageGetHeight(image.CGImage) : 0), @"version":version}];
                if (!image) [issues addObject:[NSString stringWithFormat:@"无法解码 %@，已禁止替换", name]];
                }
            }
        }
        }
    }
    if (queue.count || count > 20000) [issues addObject:@"达到 20000 个目录项上限，扫描不完整"];
    return files;
}
// A listing of MappedImageCache is one chain round trip, which is why the resolver
// above stays on plain lstat and only this fallback — reached once per chosen
// container — asks the channel to name the folder.
static NSString *CCResolveWallpaperDirectory(NSString *root) {
    NSString *mapped = [CCCanonical(root) stringByAppendingPathComponent:@"Library/Caches/MappedImageCache"];
    for (NSString *name in wq_list(mapped, NULL)) {
        if (![name.lowercaseString hasSuffix:@"wallpaper-images"]) continue;
        NSString *candidate = [mapped stringByAppendingPathComponent:name];
        struct stat st;
        if (!wq_stat(candidate, &st) || !S_ISDIR(st.st_mode)) continue;
        CCRememberWallpaperDirectory(CCCanonical(root), candidate);
        wq_log(@"CarVista: wallpaper cache folder is %@", candidate);
        return candidate;
    }
    return nil;
}
static NSArray *CCWalkContainer(NSString *root, NSMutableArray *issues, WQScanCancellation *scan) {
    NSString *directory = CCWallpaperDirectory(root);
    struct stat st;
    BOOL directoryExists = wq_stat(directory, &st) && S_ISDIR(st.st_mode);
    if (!directoryExists) {
        NSString *resolved = CCResolveWallpaperDirectory(root);
        if (resolved.length) {
            directory = resolved;
            directoryExists = YES;
        }
    }
    if (!directoryExists) {
        [issues addObject:@"未找到车机壁纸图片缓存目录"];
        NSString *caches = [CCCanonical(root) stringByAppendingPathComponent:@"Library/Caches"];
        NSUInteger misplaced = 0;
        for (NSString *name in wq_list(caches, NULL)) {
            if (!CCWallpaperName(name)) continue;
            struct stat candidate;
            NSString *path = [caches stringByAppendingPathComponent:name];
            if (wq_stat(path, &candidate) && S_ISREG(candidate.st_mode) && !S_ISLNK(candidate.st_mode)) misplaced++;
        }
        if (misplaced) {
            NSString *message = [NSString stringWithFormat:@"Caches 根目录发现 %lu 个壁纸文件，但 CarPlay 图片缓存目录不可用；请使用本机修复副本补回原目录。", (unsigned long)misplaced];
            [issues addObject:message];
            wq_log(@"CarVista: %@ (%@)", message, caches);
        }
        return @[];
    }
    NSArray *files = CCWalkFrom(root, directory, nil, issues, scan);
    NSPredicate *valid = [NSPredicate predicateWithBlock:^BOOL(NSDictionary *file, NSDictionary *bindings) {
        NSString *path = file[@"path"];
        return [path.stringByDeletingLastPathComponent isEqualToString:directory] && CCWallpaperName(path.lastPathComponent) && CCAllowed(path);
    }];
    return [files filteredArrayUsingPredicate:valid];
}

static void CCKeepWallpapers(NSString *root, NSArray *files);
static BOOL CCKeepData(NSString *root, NSString *path, NSData *data);
static NSArray *CCIncludeKnownTargets(NSString *root, NSArray *files);
static NSString *CCRootForPath(NSString *path);

@implementation CCEngine
+ (NSString *)appGroup { CCSetup(); return wq_app_group() ?: @""; }
+ (BOOL)accessAvailable { CCSetup(); return wq_access_available(); }
+ (BOOL)worseQuerySupported { return wq_worse_query_supported(); }
+ (BOOL)hotd0gCarrierRequiredForMajor:(NSInteger)major {
    return hd_carrier_required_for_major(major);
}
+ (NSString *)accessChannel {
    CCSetup();
    if (wq_app_group().length && wq_worse_query_supported()) return @"App Group + worse_query";
    if (wq_access_available()) return @"Hotd0g";
    return @"无可用通道";
}
+ (NSDictionary *)hotd0gProbe:(BOOL)force {
    CCSetup();
    return wq_hotd0g_probe(CCHotd0gProbeTarget(), force);
}
+ (NSDictionary *)signingInfo { CCSetup(); return wq_hotd0g_signing(); }
+ (NSString *)hotd0gFailure { CCSetup(); return wq_hotd0g_last_failure(); }
+ (NSString *)logs { return wq_log_text(); }
+ (void)cancelScan {
    @synchronized (CCEngine.class) { [CCScan cancel]; }
    wq_full_scan_stop();
}
+ (NSDictionary *)discover:(BOOL)allowFullScan {
    CCSetup();
    WQScanCancellation *scan = WQScanCancellation.new;
    @synchronized (CCEngine.class) { CCScan = scan; }
    if (!wq_access_available()) return CCFail(@"当前安装既没有可用的 App Group，也没有可用的 Hotd0g 通道。请换用提供 App Group 的签名方式，或根据自检中的 Hotd0g 失败原因处理后重试。");
    CCAllowFullScan = allowFullScan;
    @synchronized (CCRoots) { [CCRoots removeAllObjects]; }
    NSString *remembered = [NSUserDefaults.standardUserDefaults stringForKey:@"CCContainer"];
    if (remembered.length && CCRegisterRoot(remembered)) {
        NSString *root = CCCanonical(remembered);
        NSMutableArray *issues = [NSMutableArray new];
        NSArray *files = CCWalkContainer(root, issues, scan);
        if (scan.isCancelled) return CCFail(@"已停止查找，可随时重试。");
        if (files.count) {
            CCAllowFullScan = NO;
            CCRemember(root);
            CCKeepWallpapers(root, files);
            files = CCIncludeKnownTargets(root, files);
            return @{@"ok":@YES, @"root":root, @"files":files, @"issues":issues,
                @"message":@"已找到壁纸缓存；请选择单个目标进行替换。"};
        }
    }
    NSMutableArray<NSString *> *candidates = [NSMutableArray new];
    wq_display_names_reset_miss();
    // One extension on the parent covers every child read below — xattr, stat and
    // list — so naming the containers costs a single chain round trip. Asking per
    // container instead floods siriactionsd, gets the channel refused, and leaves
    // every candidate unnamed. Only needed when worse_query cannot carry it.
    BOOL parentGrant = NO;
    if (!(wq_app_group().length && wq_worse_query_supported())) parentGrant = wq_grant(CCParent);
    NSArray *paths = wq_ls_container_paths(nil);
    for (NSString *path in paths) {
        // The label is one proof, the cache folder is the other. On releases where
        // the cache moved to another container the label never names ours, and a
        // label-only filter here would have hidden the container that does hold it.
        if (![wq_bundle_id_for_container(path) isEqualToString:CCIdentifier] &&
            !CCShapeConfirms(CCCanonical(path))) continue;
        if (!CCRegisterRoot(path)) continue;
        NSString *canonical = CCCanonical(path);
        if ([canonical isEqualToString:CCCanonical(remembered)]) continue;
        if (CCNoteConfirms(canonical)) [candidates insertObject:canonical atIndex:0];
        else [candidates addObject:canonical];
    }
    // Clearing Library/Caches also deletes the one folder that proved the
    // container's shape, and 27.3 has no query channel left to name it, so both
    // cheap proofs above miss on a container that is still there. The container's
    // own com.apple.containermanager.identifier xattr still answers; read it only
    // after every other proof has failed, and stop at the first match so a normal
    // locate never pays for a per-container round trip.
    if (!candidates.count && !CCRoots.count) {
        for (NSString *path in paths) {
            if (![wq_container_label(path) isEqualToString:CCIdentifier]) continue;
            if (!CCRegisterRoot(path)) continue;
            [candidates addObject:CCCanonical(path)];
            wq_log(@"scan: container %@ identified by its identifier attribute", path.lastPathComponent);
            break;
        }
    }
    if (!candidates.count && !CCRoots.count) {
        NSArray *names = wq_list(CCParent, NULL);
        wq_log(@"scan: %@ listed %lu children (parent grant %@)", CCParent,
               (unsigned long)names.count, parentGrant ? @"ok" : @"no");
        NSArray *containers = nil;
        if (names) {
            // wq_list answers with names; the walk below wants paths.
            NSMutableArray *joined = [NSMutableArray new];
            for (NSString *name in names) [joined addObject:[CCParent stringByAppendingPathComponent:name]];
            containers = joined;
        } else {
            containers = wq_enumerate(CCParent, 0, scan, nil);
            wq_log(@"scan: %lu containers from the volume scan", (unsigned long)containers.count);
        }
        wq_load_display_names();
        for (NSString *path in containers) {
            if (scan.isCancelled) break;
            NSString *canonical = CCCanonical(path);
            if ([canonical isEqualToString:CCCanonical(remembered)] || !CCShapeConfirms(canonical)) continue;
            if (!CCRegisterRoot(canonical)) continue;
            [candidates insertObject:canonical atIndex:0];
            break;
        }
        for (NSString *path in containers) {
            if (scan.isCancelled || candidates.count) break;
            if (!CCRegisterRoot(path)) continue;
            [candidates addObject:CCCanonical(path)];
        }
    }
    CCAllowFullScan = NO;
    if (scan.isCancelled) return CCFail(@"已停止查找，可随时重试。");
    if (!candidates.count && !CCRoots.count) return CCFail(allowFullScan ? @"未能确认 CarPlayWallpaper 容器。请导出日志；可能是签名、访问被拒绝或系统结构变化。" : @"快速定位未找到容器。若系统清理过壁纸缓存，请先在车机上切换一次壁纸再重试，或改用完整扫描。");
    NSString *root = remembered.length ? CCCanonical(remembered) : nil;
    NSArray *files = @[];
    NSMutableArray *issues = [NSMutableArray new];
    for (NSString *candidate in candidates) {
        NSMutableArray *foundIssues = [NSMutableArray new];
        NSArray *found = CCWalkContainer(candidate, foundIssues, scan);
        if (scan.isCancelled) return CCFail(@"已停止查找，可随时重试。");
        if (!root) root = candidate;
        if (found.count) {
            root = candidate;
            files = found;
            issues = foundIssues;
            break;
        }
        if (!remembered.length) { root = candidate; issues = foundIssues; }
    }
    if (!root) return CCFail(@"未能确认 CarPlayWallpaper 容器。请导出日志；可能是签名、访问被拒绝或系统结构变化。");
    @synchronized (CCRoots) { [CCRoots removeAllObjects]; }
    CCRegisterRoot(root);
    if (!files.count) {
        issues = [NSMutableArray new];
        files = CCWalkContainer(root, issues, scan);
    }
    if (scan.isCancelled) return CCFail(@"已停止查找，可随时重试。");
    if (files.count) {
        CCRemember(root);
        CCKeepWallpapers(root, files);
    }
    files = CCIncludeKnownTargets(root, files);
    NSString *message = files.count
        ? @"已读取壁纸位置；深色与浅色的状态分别显示。"
        : @"容器已找到，但没有可识别的 CPBitmap。请先在车机切换内置壁纸后重试；也可能是格式变化。";
    return @{@"ok":@YES, @"root":root, @"files":files, @"issues":issues, @"message":message};
}
+ (UIImage *)decodeBitmap:(NSData *)data { return CCDecode(data); }
+ (UIImage *)preview:(NSString *)path {
    if (!CCAllowed(path)) return nil;
    return CCDecode(wq_read(path, 0, NULL));
}
+ (NSDictionary *)encode:(UIImage *)image to:(NSString *)path {
    if (!image.CGImage || image.size.width < 1 || image.size.height < 1) return CCFail(@"图片无效");
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (![path.stringByStandardizingPath hasPrefix:[documents stringByAppendingString:@"/"]]) return CCFail(@"导出路径必须在本应用内");
    SEL selector = NSSelectorFromString(@"writeToCPBitmapFile:flags:");
    if (![image respondsToSelector:selector]) return CCFail(@"当前系统不提供 CPBitmap 编码接口");
    BOOL ok = ((BOOL(*)(id, SEL, NSString *, int))objc_msgSend)(image, selector, path, 0);
    UIImage *decoded = ok ? CCDecode([NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil]) : nil;
    if (!decoded.CGImage || CGImageGetWidth(decoded.CGImage) != CGImageGetWidth(image.CGImage) || CGImageGetHeight(decoded.CGImage) != CGImageGetHeight(image.CGImage)) {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        return CCFail(@"CPBitmap 回读尺寸校验失败，未写入系统缓存");
    }
    return @{@"ok":@YES, @"path":path};
}
static NSString *CCOriginalsDirectory(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"Originals"];
}
static BOOL CCOriginalName(NSString *name) {
    if (name.length < 10 || name.length > 120 || ![name.lowercaseString hasSuffix:@".cpbitmap"]) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"];
    return [name rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}
static NSString *CCRootForPath(NSString *path) {
    NSString *canonical = CCCanonical(path);
    NSArray *roots;
    @synchronized (CCRoots) { roots = CCRoots.allObjects; }
    for (NSString *root in roots) {
        NSString *prefix = [CCCanonical(root) stringByAppendingString:@"/"];
        if ([canonical hasPrefix:prefix]) return CCCanonical(root);
    }
    return nil;
}
// Repair records use full canonical paths, never a basename guessed into Caches.
// Kept separately from original-wallpaper backups; scanning never writes system files.
static NSString *CCRepairDirectory(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"CacheRepairs"];
}
static NSMutableDictionary *CCRepairRecords(void) {
    NSData *json = [NSData dataWithContentsOfFile:[CCRepairDirectory() stringByAppendingPathComponent:@"index.json"]];
    id records = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
    return [records isKindOfClass:NSDictionary.class] ? [records mutableCopy] : NSMutableDictionary.new;
}
static NSString *CCDigest(NSData *data) {
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    for (NSUInteger offset = 0; offset < data.length;) {
        CC_LONG count = (CC_LONG)MIN(data.length - offset, (NSUInteger)65536);
        CC_SHA256_Update(&context, (const uint8_t *)data.bytes + offset, count);
        offset += count;
    }
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(bytes, &context);
    NSMutableString *digest = NSMutableString.new;
    for (NSUInteger i = 0; i < sizeof(bytes); i++) [digest appendFormat:@"%02x", bytes[i]];
    return digest;
}
static NSData *CCRepairData(NSDictionary *record) {
    if (![record isKindOfClass:NSDictionary.class]) return nil;
    NSString *key = record[@"key"];
    if (![key isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:key]) return nil;
    NSData *data = [NSData dataWithContentsOfFile:[CCRepairDirectory() stringByAppendingPathComponent:key]];
    return data.length && [CCDigest(data) isEqual:record[@"digest"]] && CCDecode(data) ? data : nil;
}
static NSString *CCWallpaperSlot(NSString *path) {
    NSString *group = nil, *appearance = nil;
    if (!CCWallpaperParseName(path.lastPathComponent, &group, &appearance, NULL)) return nil;
    // Colour group + appearance only. The numeric suffix, when a system has one,
    // is the cache version and must not make two appearances look like one slot.
    return [NSString stringWithFormat:@"CARWallpaper%@-%@", group, appearance];
}
// Names already in the image cache for one colour and appearance, such as
// A durable per-slot guard keeps an older copy from returning after a newer
// cache write whose recovery copy could not be saved.
static NSString *CCRecoveryWriteGuardsPath(void) {
    return [CCRepairDirectory() stringByAppendingPathComponent:@"replacement-guards.plist"];
}
static NSDictionary *CCRecoveryWriteGuards(void) {
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfFile:CCRecoveryWriteGuardsPath() options:0 error:&error];
    if (!data) return [error.domain isEqual:NSCocoaErrorDomain] &&
        (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) ? @{} : nil;
    id value = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    if (![value isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *guards = value;
    for (id key in guards) {
        if (![key isKindOfClass:NSString.class] || ![guards[key] isKindOfClass:NSNumber.class]) return nil;
    }
    return guards;
}
static NSString *CCRecoveryGuardKey(NSString *path) {
    NSString *slot = CCWallpaperSlot(path);
    return slot ? [CCCanonical(path).stringByDeletingLastPathComponent stringByAppendingPathComponent:slot] : nil;
}
static BOOL CCSetRecoveryWriteGuard(NSString *path, BOOL enabled) {
    NSString *key = CCRecoveryGuardKey(path);
    NSMutableDictionary *guards = [CCRecoveryWriteGuards() mutableCopy];
    if (!key || !guards) return NO;
    if (enabled == [guards[key] boolValue]) return YES;
    if (enabled) guards[key] = @YES;
    else [guards removeObjectForKey:key];
    if (![NSFileManager.defaultManager createDirectoryAtPath:CCRepairDirectory()
                                  withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    return [guards writeToFile:CCRecoveryWriteGuardsPath() atomically:YES];
}
static NSDictionary *CCEligibleRepairRecords(void) {
    NSDictionary *guards = CCRecoveryWriteGuards();
    if (!guards) return @{};
    NSMutableDictionary *records = CCRepairRecords();
    for (NSString *path in records.allKeys) {
        NSString *key = CCRecoveryGuardKey(path);
        if (!key || [guards[key] boolValue]) [records removeObjectForKey:path];
    }
    return records;
}

static NSString *CCSlotNamesPath(void) {
    return [CCRepairDirectory() stringByAppendingPathComponent:@"slot-names.json"];
}
static NSDictionary *CCSlotNameRecords(void) {
    NSData *json = [NSData dataWithContentsOfFile:CCSlotNamesPath()];
    id records = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
    return [records isKindOfClass:NSDictionary.class] ? records : @{};
}
// Twelve names already seen in this container: six colours, each with Dark and Light, one suffix.
static NSArray<NSString *> *CCValidSlotNames(NSArray *names) {
    if (names.count < 2) return nil;
    NSMutableSet *slots = NSMutableSet.new;
    NSMutableSet *versions = NSMutableSet.new;
    NSMutableSet *unique = NSMutableSet.new;
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *appearances = NSMutableDictionary.new;
    for (NSString *name in names) {
        if (![name isKindOfClass:NSString.class] || [unique containsObject:name]) return nil;
        [unique addObject:name];
        NSString *group = nil, *appearance = nil;
        NSInteger version = 0;
        if (!CCWallpaperParseName(name, &group, &appearance, &version)) return nil;
        NSString *slot = CCWallpaperSlot(name);
        if (!slot || [slots containsObject:slot]) return nil;
        [slots addObject:slot];
        NSString *key = group.lowercaseString;
        NSMutableSet *seen = appearances[key] ?: [NSMutableSet set];
        [seen addObject:appearance.lowercaseString];
        appearances[key] = seen;
        [versions addObject:@(version)];
    }
    // What this check guards is a half-covered set, not a fixed 6 groups / 12 files:
    // one group carrying both appearances is enough to remember the slot names, and
    // a cache that only has the selected group must still be repairable.
    NSUInteger complete = 0;
    for (NSMutableSet *seen in appearances.allValues) if (seen.count >= 2) complete++;
    if (!complete) return nil;
    if (versions.count != 1) return nil;
    return [unique.allObjects sortedArrayUsingSelector:@selector(compare:)];
}
static void CCRememberSlotNames(NSString *root, NSArray<NSString *> *names) {
    NSArray *valid = CCValidSlotNames(names);
    if (!valid) return;
    NSMutableDictionary *records = [CCSlotNameRecords() mutableCopy];
    if ([records[root] isEqual:valid]) return;
    records[root] = valid;
    NSData *json = [NSJSONSerialization dataWithJSONObject:records options:NSJSONWritingSortedKeys error:nil];
    NSString *directory = CCRepairDirectory();
    if (![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil]) return;
    [json writeToFile:CCSlotNamesPath() options:NSDataWritingAtomic error:nil];
}
static NSArray<NSString *> *CCRememberedSlotNames(NSString *root) {
    return CCValidSlotNames(CCSlotNameRecords()[root]);
}
static NSArray<NSString *> *CCResumedWallpaperNames(NSDictionary *replacements, NSDictionary *records, NSString *root) {
    NSString *directory = CCWallpaperDirectory(root);
    NSMutableArray *names = NSMutableArray.new;
    for (NSString *path in replacements) {
        if (![path isKindOfClass:NSString.class] || ![path.stringByDeletingLastPathComponent isEqualToString:directory] ||
            !CCWallpaperName(path.lastPathComponent)) continue;
        NSDictionary *record = records[path];
        NSString *digest = replacements[path];
        if ([digest isKindOfClass:NSString.class] && digest.length &&
            [record isKindOfClass:NSDictionary.class] && [record[@"root"] isEqual:root] &&
            [record[@"digest"] isEqual:digest]) {
            [names addObject:path.lastPathComponent];
        }
    }
    return [names sortedArrayUsingSelector:@selector(compare:)];
}

static void CCRecordVerifiedReplacement(NSString *root, NSString *path, NSData *data, BOOL saved) {
    if (!CCWallpaperFillSuppressed() || !root.length) return;
    path = CCCanonical(path);
    NSString *directory = CCWallpaperDirectory(root);
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *replacements = [[defaults dictionaryForKey:CCResumedWallpaperCopiesKey] mutableCopy] ?: NSMutableDictionary.new;
    NSString *slot = CCWallpaperSlot(path);
    for (NSString *oldPath in replacements.allKeys) {
        if ([oldPath.stringByDeletingLastPathComponent isEqualToString:directory] &&
            [CCWallpaperSlot(oldPath) isEqual:slot]) [replacements removeObjectForKey:oldPath];
    }
    if (saved) replacements[path] = CCDigest(data);
    [defaults setObject:replacements forKey:CCResumedWallpaperCopiesKey];
    if (!saved) return;

    NSDictionary *records = CCEligibleRepairRecords();
    NSArray *names = CCValidSlotNames(CCResumedWallpaperNames(replacements, records, root));
    if (!names) return;
    for (NSString *name in names) {
        if (!CCRepairData(records[[directory stringByAppendingPathComponent:name]])) return;
    }
    CCRememberSlotNames(root, names);
    if (![CCRememberedSlotNames(root) isEqual:names]) return;
    [defaults removeObjectForKey:CCSuppressWallpaperFillKey];
    [defaults removeObjectForKey:CCResumedWallpaperCopiesKey];
    wq_log(@"CarVista automatic repair: %lu wallpaper copies verified; pause cleared", (unsigned long)names.count);
}

static BOOL CCKeepData(NSString *root, NSString *path, NSData *data) {
    path = CCCanonical(path);
    if (!root.length || !CCRootTrusted(root) ||
        ![path.stringByDeletingLastPathComponent isEqualToString:CCWallpaperDirectory(root)] ||
        !CCWallpaperName(path.lastPathComponent) || !data.length || !CCDecode(data)) return NO;
    NSMutableDictionary *records = CCRepairRecords();
    NSDictionary *old = records[path];
    NSString *digest = CCDigest(data);
    if ([old isKindOfClass:NSDictionary.class] && [old[@"digest"] isEqual:digest] && CCRepairData(old)) return YES;
    NSString *directory = CCRepairDirectory();
    if (![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    NSString *key = NSUUID.UUID.UUIDString;
    NSString *copy = [directory stringByAppendingPathComponent:key];
    if (![data writeToFile:copy options:NSDataWritingAtomic error:nil]) return NO;
    if (![[NSData dataWithContentsOfFile:copy] isEqualToData:data]) return NO;
    records[path] = @{@"root":CCCanonical(root), @"key":key, @"digest":digest};
    NSData *json = [NSJSONSerialization dataWithJSONObject:records options:NSJSONWritingSortedKeys error:nil];
    BOOL saved = [json writeToFile:[directory stringByAppendingPathComponent:@"index.json"] options:NSDataWritingAtomic error:nil];
    if (saved && [old isKindOfClass:NSDictionary.class]) {
        NSString *oldKey = old[@"key"];
        if ([oldKey isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:oldKey])
            [NSFileManager.defaultManager removeItemAtPath:[directory stringByAppendingPathComponent:oldKey] error:nil];
    }
    return saved;
}
static BOOL CCSaveVerifiedRecoveryCopy(NSString *root, NSString *path, NSData *data) {
    if (!CCKeepData(root, path, data) || !CCSetRecoveryWriteGuard(path, NO)) {
        wq_log(@"CarVista automatic repair: replacement copy unavailable, keeping recovery paused for the slot");
        return NO;
    }
    return YES;
}

static void CCKeepWallpapers(NSString *root, NSArray *files) {
    for (NSDictionary *file in files) {
        NSString *path = file[@"path"];
        NSDictionary *record = CCRepairRecords()[path];
        if ([record[@"root"] isEqual:CCCanonical(root)] && CCRepairData(record)) continue;
        NSDictionary *before = wq_file_version(path);
        if ([file[@"version"] isKindOfClass:NSDictionary.class] && ![file[@"version"] isEqual:before]) continue;
        NSData *data = wq_read(path, 0, NULL);
        if (before && [before isEqual:wq_file_version(path)] && !CCKeepData(root, path, data))
            wq_log(@"CarVista: could not preserve repair copy for %@", path);
    }
}
static NSArray *CCIncludeKnownTargets(NSString *root, NSArray *files) {
    // Upgrade existing installations using their exact saved target paths. Never
    // infer missing filenames from a colour or a sibling's system-version suffix.
    NSDictionary *known = CCRepairRecords();
    NSString *originals = CCOriginalsDirectory();
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:originals error:nil]) {
        if (![name hasSuffix:@".cpbitmap.json"]) continue;
        NSData *json = [NSData dataWithContentsOfFile:[originals stringByAppendingPathComponent:name]];
        id item = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
        if (![item isKindOfClass:NSDictionary.class] || ![item[@"target"] isKindOfClass:NSString.class]) continue;
        NSString *path = CCCanonical(item[@"target"]);
        if (known[path] || ![path.lastPathComponent isEqualToString:name.stringByDeletingPathExtension]) continue;
        BOOL hasSlot = NO;
        for (NSString *savedPath in known) {
            NSDictionary *record = known[savedPath];
            if ([record isKindOfClass:NSDictionary.class] && [record[@"root"] isEqual:CCCanonical(root)] &&
                [CCWallpaperSlot(savedPath) isEqual:CCWallpaperSlot(path)]) { hasSlot = YES; break; }
        }
        if (hasSlot) continue;
        NSData *original = [NSData dataWithContentsOfFile:[originals stringByAppendingPathComponent:name.stringByDeletingPathExtension]];
        CCKeepData(root, path, original);
    }
    NSMutableArray *result = [files mutableCopy];
    NSMutableSet *seen = NSMutableSet.new;
    for (NSDictionary *file in files) [seen addObject:CCCanonical(file[@"path"])];
    NSDictionary *records = CCRepairRecords();
    NSDictionary *eligibleRecords = CCEligibleRepairRecords();
    for (NSString *path in records) {
        NSDictionary *record = records[path];
        if (![record isKindOfClass:NSDictionary.class] || ![record[@"root"] isEqual:CCCanonical(root)] ||
            ![path.stringByDeletingLastPathComponent isEqualToString:CCWallpaperDirectory(root)] || !CCWallpaperName(path.lastPathComponent) || [seen containsObject:path]) continue;
        struct stat st;
        errno = 0;
        BOOL exists = wq_stat(path, &st);
        BOOL missing = !exists && errno == ENOENT;
        BOOL repairable = missing && CCRepairData(eligibleRecords[path]) != nil;
        NSString *name = path.lastPathComponent;
        NSString *mode = [name.lowercaseString containsString:@"dark"] ? @"深色" : [name.lowercaseString containsString:@"light"] ? @"浅色" : @"未知";
        [result addObject:@{@"path":path, @"name":name, @"mode":mode, @"width":@0, @"height":@0,
            @"missing":@(missing), @"repairable":@(repairable),
            @"status":missing ? (repairable ? @"文件暂缺，可从本机副本补回" : @"文件暂缺，尚无可用的修复副本") : @"本次未能读取此位置，请重新查找"}];
    }
    return result;
}
static NSString *CCOriginalDisplayName(NSString *filename) {
    NSDictionary *colors = @{@"Blue": @"蓝色", @"Purple": @"紫色", @"Gray": @"灰色", @"Green": @"绿色",
        @"Brown": @"棕色", @"Red": @"红色", @"Black": @"黑色"};
    NSString *label = filename.stringByDeletingPathExtension;
    for (NSString *key in colors) {
        if ([label localizedCaseInsensitiveContainsString:key]) label = [label stringByReplacingOccurrencesOfString:key withString:colors[key]];
    }
    label = [label stringByReplacingOccurrencesOfString:@"-Light" withString:@" · 浅色" options:NSCaseInsensitiveSearch range:NSMakeRange(0, label.length)];
    label = [label stringByReplacingOccurrencesOfString:@"-Dark" withString:@" · 深色" options:NSCaseInsensitiveSearch range:NSMakeRange(0, label.length)];
    label = [label stringByReplacingOccurrencesOfString:@"CARWallpaper" withString:@"" options:NSCaseInsensitiveSearch range:NSMakeRange(0, label.length)];
    label = [label stringByReplacingOccurrencesOfString:@"-16" withString:@""];
    return [NSString stringWithFormat:@"原始壁纸 · %@", label];
}
static NSString *CCOriginalPath(NSString *filename) {
    return [CCOriginalsDirectory() stringByAppendingPathComponent:filename];
}
static void CCSetCustomWallpaperChoice(NSString *path, NSData *data) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *choices = [[defaults dictionaryForKey:CCCustomWallpaperChoicesKey] mutableCopy] ?: NSMutableDictionary.new;
    NSString *canonical = CCCanonical(path);
    if (data) choices[canonical] = CCDigest(data);
    else if (!choices[canonical]) return;
    else [choices removeObjectForKey:canonical];
    [defaults setObject:choices forKey:CCCustomWallpaperChoicesKey];
}

static BOOL CCCanReplaceRegeneratedWallpaper(NSData *current, NSData *original, NSData *custom) {
    return current.length && custom.length && [current isEqualToData:original] &&
        ![current isEqualToData:custom];
}

static void CCRecoverRegeneratedWallpapers(NSString *root, NSArray<NSString *> *present, NSMutableDictionary *result,
                                           BOOL (^cancelled)(void)) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *choices = [defaults dictionaryForKey:CCCustomWallpaperChoicesKey];
    if (!choices.count || !present.count) return;
    NSDictionary *records = CCEligibleRepairRecords();
    BOOL paused = CCWallpaperFillSuppressed();
    NSDictionary *resumed = paused ? [defaults dictionaryForKey:CCResumedWallpaperCopiesKey] : nil;
    NSString *directory = CCWallpaperDirectory(root);
    NSUInteger restored = 0, failed = 0;
    for (NSString *name in present) {
        if (cancelled()) break;
        @autoreleasepool {
            NSString *path = [directory stringByAppendingPathComponent:name];
            NSString *digest = choices[path];
            if (![digest isKindOfClass:NSString.class] || !digest.length || (paused && ![resumed[path] isEqual:digest])) continue;
            NSDictionary *record = records[path];
            if (![record isKindOfClass:NSDictionary.class] || ![record[@"root"] isEqual:root] ||
                ![record[@"digest"] isEqual:digest]) continue;
            struct stat st;
            if (!wq_stat(path, &st) || !S_ISREG(st.st_mode) || (st.st_flags & (UF_IMMUTABLE | UF_APPEND))) continue;
            if (!CCAllowed(path)) continue;

            NSString *originalPath = CCOriginalPath(name);
            NSData *metadata = [NSData dataWithContentsOfFile:[originalPath stringByAppendingPathExtension:@"json"]];
            id originalRecord = metadata ? [NSJSONSerialization JSONObjectWithData:metadata options:0 error:nil] : nil;
            if (![originalRecord isKindOfClass:NSDictionary.class] ||
                ![originalRecord[@"target"] isKindOfClass:NSString.class] ||
                ![CCCanonical(originalRecord[@"target"]) isEqual:path]) continue;
            NSData *original = [NSData dataWithContentsOfFile:originalPath];
            NSDictionary *version = wq_file_version(path);
            if (!original.length || !version) continue;
            NSData *current = wq_read(path, 0, NULL);
            if (![current isEqualToData:original] || ![version isEqual:wq_file_version(path)]) continue;
            NSData *custom = CCRepairData(record);
            if (!CCCanReplaceRegeneratedWallpaper(current, original, custom)) continue;

            if (cancelled()) break;
            NSString *error = nil;
            if (wq_write_if_unchanged_get_version(path, custom, version, NULL, &error)) {
                wq_set_user_immutable(path);
                restored++;
            } else {
                failed++;
                wq_log(@"CarVista automatic repair: original wallpaper changed or replacement failed: %@",
                       error ?: @"unknown error");
            }
        }
    }
    if (restored) result[@"regeneratedRestored"] = @(restored);
    if (failed) result[@"regeneratedFailed"] = @(failed);
}

static BOOL CCWriteExclusive(NSString *dest, NSData *data, NSString **errorText) {
    int fd = open(dest.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) {
        struct stat existing;
        if (errno == EEXIST && stat(dest.fileSystemRepresentation, &existing) == 0 && existing.st_size > 0) return YES;
        if (errorText) *errorText = @"无法创建原始壁纸备份";
        return NO;
    }
    const uint8_t *bytes = data.bytes;
    NSUInteger left = data.length;
    BOOL ok = YES;
    while (left > 0) {
        ssize_t wrote = write(fd, bytes, left);
        if (wrote < 0 && errno == EINTR) continue;
        if (wrote <= 0) { ok = NO; break; }
        bytes += wrote;
        left -= (NSUInteger)wrote;
    }
    if (ok && fsync(fd) != 0) ok = NO;
    if (close(fd) != 0) ok = NO;
    if (!ok) unlink(dest.fileSystemRepresentation);
    if (!ok && errorText) *errorText = @"保存原始壁纸失败";
    return ok;
}
static NSString *CCOldestBackup(NSString *filename) {
    NSString *base = wq_backup_root();
    NSDirectoryEnumerator *enumerator = [NSFileManager.defaultManager enumeratorAtPath:base];
    NSString *oldestPath = nil;
    NSDate *oldestDate = nil;
    for (NSString *relative in enumerator) {
        if (![relative.lastPathComponent isEqualToString:filename]) continue;
        NSString *path = [base stringByAppendingPathComponent:relative];
        if (!wq_backup_original_path(path)) continue;
        NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
        if (![attributes.fileType isEqualToString:NSFileTypeRegular] || attributes.fileSize == 0) continue;
        NSDate *date = attributes.fileCreationDate ?: attributes.fileModificationDate;
        if (!oldestDate || [date compare:oldestDate] == NSOrderedAscending) {
            oldestDate = date;
            oldestPath = path;
        }
    }
    return oldestPath;
}
static NSString *CCCurrentTarget(NSString *filename, NSString *savedPath) {
    if (savedPath.length && CCAllowed(savedPath) && [savedPath.lastPathComponent isEqualToString:filename]) return savedPath;
    NSArray *roots;
    @synchronized (CCRoots) { roots = CCRoots.allObjects; }
    NSFileManager *files = NSFileManager.defaultManager;
    for (NSString *root in roots) {
        NSString *caches = [root stringByAppendingPathComponent:@"Library/Caches"];
        NSDirectoryEnumerator *enumerator = [files enumeratorAtPath:caches];
        for (NSString *relative in enumerator) {
            if (![relative.lastPathComponent isEqualToString:filename]) continue;
            NSString *full = [caches stringByAppendingPathComponent:relative];
            if (CCAllowed(full)) return full;
        }
    }
    return nil;
}
// The first bytes seen for a slot are the Apple wallpaper. Later replacements
// must not replace that file. An older rollback copy is preferred over the
// file now on disk, because the disk file may already have been replaced.
static BOOL CCPreserveOriginal(NSString *path, NSString **errorText) {
    NSString *filename = path.lastPathComponent;
    if (!CCOriginalName(filename)) {
        if (errorText) *errorText = @"壁纸文件名无法作为原始备份";
        return NO;
    }
    NSString *directory = CCOriginalsDirectory();
    NSString *dest = CCOriginalPath(filename);
    NSFileManager *files = NSFileManager.defaultManager;
    NSDictionary *existing = [files attributesOfItemAtPath:dest error:nil];
    if ([existing.fileType isEqualToString:NSFileTypeRegular] && existing.fileSize > 0) return YES;
    NSString *source = CCOldestBackup(filename) ?: path;
    NSData *data = [source isEqualToString:path] ? wq_read(path, 0, NULL)
        : [NSData dataWithContentsOfFile:source options:NSDataReadingMappedIfSafe error:nil];
    if (!data.length || !CCDecode(data)) {
        if (errorText) *errorText = @"无法读取苹果原始壁纸，已停止替换";
        return NO;
    }
    if (![files createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil]) {
        if (errorText) *errorText = @"无法创建原始壁纸目录";
        return NO;
    }
    if (!CCWriteExclusive(dest, data, errorText)) return NO;
    wq_set_user_immutable(dest);
    NSDictionary *record = @{@"target": path, @"name": filename};
    NSData *json = [NSJSONSerialization dataWithJSONObject:record options:0 error:nil];
    [json writeToFile:[dest stringByAppendingPathExtension:@"json"] atomically:YES];
    return YES;
}
static NSString *CCSnapshotRoot(void) {
    return [CCOriginalsDirectory().stringByDeletingLastPathComponent stringByAppendingPathComponent:@"ApplicationBackups"];
}
+ (NSArray<NSDictionary *> *)snapshots {
    NSMutableArray *items = NSMutableArray.new;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:CCSnapshotRoot() error:nil]) {
        if (![[NSUUID alloc] initWithUUIDString:name]) continue;
        NSString *folder = [CCSnapshotRoot() stringByAppendingPathComponent:name];
        NSDictionary *record = [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"manifest.plist"]];
        if (![record[@"files"] isKindOfClass:NSArray.class] || ![record[@"date"] isKindOfClass:NSDate.class]) continue;
        [items addObject:@{@"path":folder, @"name":[NSString stringWithFormat:@"应用前备份 · %lu 个文件", (unsigned long)[record[@"files"] count]], @"date":record[@"date"]}];
    }
    return [items sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[@"date"] compare:a[@"date"]]; }];
}
+ (NSDictionary *)saveSnapshot:(NSArray<NSDictionary *> *)targets {
    NSString *folder = [CCSnapshotRoot() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil]) return CCFail(@"无法保存应用前备份。");
    NSMutableArray *files = NSMutableArray.new;
    for (NSDictionary *target in targets) {
        NSString *path = target[@"path"];
        if (![path isKindOfClass:NSString.class] || !CCAllowed(path)) return CCFail(@"备份目标已变化，请重新查找。");
        NSDictionary *before = wq_file_version(path);
        if ([target[@"version"] isKindOfClass:NSDictionary.class] && ![target[@"version"] isEqual:before]) return CCFail(@"壁纸已变化，请重新查找后再应用。");
        NSData *data = wq_read(path, 0, NULL);
        if (!before || !data.length || ![before isEqual:wq_file_version(path)]) return CCFail(@"无法读取当前壁纸，未开始替换。");
        NSString *name = [NSString stringWithFormat:@"%lu.cpbitmap", (unsigned long)files.count];
        NSString *copy = [folder stringByAppendingPathComponent:name];
        if (![data writeToFile:copy options:NSDataWritingAtomic error:nil] || ![data isEqualToData:[NSData dataWithContentsOfFile:copy]]) return CCFail(@"备份校验失败，未开始替换。");
        [files addObject:@{@"target":path, @"file":name, @"digest":CCDigest(data)}];
    }
    if (![@{@"date":NSDate.date, @"files":files} writeToFile:[folder stringByAppendingPathComponent:@"manifest.plist"] atomically:YES]) return CCFail(@"无法保存备份记录。");
    NSArray *all = [self snapshots];
    for (NSUInteger i = 10; i < all.count; i++) {
        NSString *old = all[i][@"path"];
        if ([old.stringByDeletingLastPathComponent isEqualToString:CCSnapshotRoot()] && [[NSUUID alloc] initWithUUIDString:old.lastPathComponent]) [NSFileManager.defaultManager removeItemAtPath:old error:nil];
    }
    return @{@"ok":@YES};
}
+ (NSDictionary *)restoreDefaults:(NSDictionary<NSString *, NSData *> *)images {
    // Group names come from the backend, so only the shape is checked here: a
    // "<group>-<Dark|Light>" pair per image, any vocabulary.
    if (images.count < 2 || images.count % 2) return CCFail(@"默认壁纸不完整，请重新下载。");
    NSMutableSet *groups = NSMutableSet.new;
    for (NSString *key in images) {
        NSArray *parts = [key componentsSeparatedByString:@"-"];
        if (parts.count != 2 || ![(NSString *)parts[0] length] || ![@[@"Dark", @"Light"] containsObject:parts[1]]) return CCFail(@"默认壁纸配置无效。");
        [groups addObject:parts[0]];
    }
    if (!groups.count) return CCFail(@"默认壁纸配置无效。");
    NSDictionary *found = [self discover:YES];
    NSString *root = found[@"root"];
    if (![found[@"ok"] boolValue] || !root.length || !CCRegisterRoot(root)) return CCFail(found[@"message"] ?: @"未找到车机壁纸目录。");
    // Use the CarPlay wallpaper image cache, not unrelated files in Caches.
    NSString *directory = CCWallpaperDirectory(root);
    NSString *directoryError = nil;
    if (!CCEnsureWallpaperDirectory(root, &directoryError)) return CCFail(directoryError ?: @"无法创建壁纸缓存目录。");
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *filesByGroup = NSMutableDictionary.new;
    for (NSDictionary *file in found[@"files"]) {
        NSString *name = file[@"name"];
        NSString *group = nil;
        if (!file[@"version"] || !CCWallpaperParseName(name, &group, NULL, NULL)) continue;
        NSString *key = group.lowercaseString;
        if (!filesByGroup[key]) filesByGroup[key] = NSMutableArray.new;
        [filesByGroup[key] addObject:file];
    }
    NSArray<NSString *> *cacheGroups = [filesByGroup.allKeys sortedArrayUsingSelector:@selector(compare:)];
    if (!cacheGroups.count) return CCFail(@"当前没有可恢复的壁纸缓存。请先在车机的壁纸设置里选用一张内置壁纸。");
    NSMutableArray<NSString *> *sourceGroups = NSMutableArray.new;
    for (NSString *key in images) {
        NSString *group = [key componentsSeparatedByString:@"-"].firstObject;
        BOOL known = NO;
        for (NSString *seen in sourceGroups) if ([seen caseInsensitiveCompare:group] == NSOrderedSame) { known = YES; break; }
        if (!known) [sourceGroups addObject:group];
    }
    [sourceGroups sortUsingSelector:@selector(caseInsensitiveCompare:)];
    NSMutableDictionary *encoded = NSMutableDictionary.new;
    NSMutableDictionary *versions = NSMutableDictionary.new;
    NSMutableArray *existing = NSMutableArray.new;
    NSString *temp = [CCOriginalsDirectory().stringByDeletingLastPathComponent stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if (![NSFileManager.defaultManager createDirectoryAtPath:temp withIntermediateDirectories:YES attributes:nil error:nil])
        return CCFail(@"无法创建壁纸恢复临时目录。");
    @try {
        for (NSUInteger index = 0; index < cacheGroups.count; index++) {
            NSString *group = cacheGroups[index];
            NSString *source = nil;
            for (NSString *candidate in sourceGroups) {
                if ([candidate caseInsensitiveCompare:group] == NSOrderedSame) { source = candidate; break; }
            }
            if (!source) source = sourceGroups[index % sourceGroups.count];
            for (NSDictionary *file in filesByGroup[group]) {
                @autoreleasepool {
                    NSString *appearance = nil;
                    CCWallpaperParseName(file[@"name"], NULL, &appearance, NULL);
                    NSString *key = [NSString stringWithFormat:@"%@-%@", source,
                        [appearance.lowercaseString isEqualToString:@"dark"] ? @"Dark" : @"Light"];
                    NSString *target = file[@"path"];
                    NSDictionary *version = file[@"version"];
                    if (![target.stringByDeletingLastPathComponent isEqualToString:directory] ||
                        !CCAllowed(target) || ![version isEqual:wq_file_version(target)])
                        return CCFail(@"壁纸已变化，请重新查找后再恢复。");

                    NSString *originalPath = CCOriginalPath(file[@"name"]);
                    NSData *metadata = [NSData dataWithContentsOfFile:[originalPath stringByAppendingPathExtension:@"json"]];
                    id record = metadata ? [NSJSONSerialization JSONObjectWithData:metadata options:0 error:nil] : nil;
                    NSData *original = [record isKindOfClass:NSDictionary.class] && [record[@"target"] isEqual:target]
                        ? [NSData dataWithContentsOfFile:originalPath] : nil;
                    UIImage *bitmap = CCDecode(original);
                    NSUInteger width = [file[@"width"] unsignedIntegerValue];
                    NSUInteger height = [file[@"height"] unsignedIntegerValue];
                    if (!width || !height) return CCFail(@"无法读取当前壁纸尺寸，已停止恢复。");
                    if (bitmap.CGImage && CGImageGetWidth(bitmap.CGImage) == width &&
                        CGImageGetHeight(bitmap.CGImage) == height) {
                        encoded[target] = original;
                    } else {
                        UIImage *image = [UIImage imageWithData:images[key]];
                        if (!image.CGImage) return CCFail(@"默认壁纸配置缺少设备所需的深色或浅色图片。");
                        if (CGImageGetWidth(image.CGImage) != width || CGImageGetHeight(image.CGImage) != height) {
                            CGSize size = CGSizeMake(width, height);
                            CGFloat scale = MAX(size.width / image.size.width, size.height / image.size.height);
                            CGSize scaled = CGSizeMake(image.size.width * scale, image.size.height * scale);
                            CGRect crop = CGRectMake((size.width - scaled.width) / 2, (size.height - scaled.height) / 2,
                                                     scaled.width, scaled.height);
                            UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
                            format.scale = 1;
                            UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
                            image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
                                [image drawInRect:crop];
                            }];
                        }
                        NSString *output = [temp stringByAppendingPathComponent:file[@"name"]];
                        NSDictionary *result = [self encode:image to:output];
                        if (![result[@"ok"] boolValue]) return result;
                        NSData *data = [NSData dataWithContentsOfFile:output];
                        if (!data.length) return CCFail(@"无法读取已编码的默认壁纸。");
                        encoded[target] = data;
                    }
                    versions[target] = version;
                    [existing addObject:@{@"path":target, @"version":version}];
                }
            }
        }
        NSDictionary *saved = [self saveSnapshot:existing];
        if (![saved[@"ok"] boolValue]) return saved;
        NSUInteger completed = 0;
        for (NSString *target in [[encoded allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            NSData *data = encoded[target];
            NSDictionary *version = versions[target];
            NSString *error = nil;
            if (!CCSetRecoveryWriteGuard(target, YES)) return CCFail(@"无法保护旧恢复副本，已停止还原。");
            BOOL ok = wq_write_if_unchanged_get_version(target, data, version, NULL, &error);
            if (!ok || ![wq_read(target, 0, NULL) isEqualToData:data]) return CCFail([NSString stringWithFormat:@"已恢复 %lu/%lu 个文件。%@", (unsigned long)completed, (unsigned long)encoded.count, error ?: @"文件校验失败，可恢复应用前备份。"]);
            wq_set_user_immutable(target);
            CCSetCustomWallpaperChoice(target, nil);
            CCSaveVerifiedRecoveryCopy(root, target, data);
            completed++;
        }
        for (NSString *target in encoded) {
            if (![wq_read(target, 0, NULL) isEqualToData:encoded[target]]) return CCFail(@"恢复后复核未通过，请恢复应用前备份。");
        }
        return @{@"ok":@YES, @"message":@"默认壁纸已恢复。请重启 iPhone 后重新连接 CarPlay。"};
    } @finally {
        [NSFileManager.defaultManager removeItemAtPath:temp error:nil];
    }
}
+ (NSDictionary *)apply:(NSDictionary *)target source:(NSString *)source {
    NSString *path = target[@"path"];
    if ([path isKindOfClass:NSString.class]) {
        NSString *canonical = CCCanonical(path);
        struct stat existing;
        errno = 0;
        if (!wq_stat(canonical, &existing) && errno == ENOENT && CCCreateWallpaperDestination(canonical)) {
            NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
            if (![source.stringByStandardizingPath hasPrefix:[documents stringByAppendingString:@"/"]]) return CCFail(@"源文件不属于本应用");
            NSData *data = [NSData dataWithContentsOfFile:source options:NSDataReadingMappedIfSafe error:nil];
            if (!CCDecode(data)) return CCFail(@"源 CPBitmap 无法解码，未写入");
            NSString *error = nil;
            if (!CCSetRecoveryWriteGuard(canonical, YES)) return CCFail(@"无法保护旧恢复副本，已取消写入。");
            if (!wq_create_file(canonical, data, &error)) return CCFail(error ?: @"未能新建该壁纸缓存。");
            if (![wq_read(canonical, 0, NULL) isEqualToData:data]) return CCFail(@"新建后的内容未通过核对。");
            NSString *root = CCRootForPath(canonical);
            BOOL repairSaved = CCSaveVerifiedRecoveryCopy(root, canonical, data);
            CCRecordVerifiedReplacement(root, canonical, data, repairSaved);
            CCSetCustomWallpaperChoice(canonical, repairSaved ? data : nil);
            if (!wq_set_user_immutable(canonical)) {
                return @{@"ok":@YES, @"message":@"已按对应文件名新建缓存，但没能锁定文件。"};
            }
            return @{@"ok":@YES, @"message":@"已按对应文件名新建缓存并写入。"};
        }
    }
    if (![path isKindOfClass:NSString.class] || !CCAllowed(path)) return CCFail(@"目标不属于已确认的 CarPlayWallpaper 缓存，拒绝写入");
    NSDictionary *expected = target[@"version"];
    if (![expected isKindOfClass:NSDictionary.class] || ![expected isEqual:wq_file_version(path)]) return CCFail(@"缓存已发生变化，请重新扫描后再操作");
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (![source.stringByStandardizingPath hasPrefix:[documents stringByAppendingString:@"/"]]) return CCFail(@"源文件不属于本应用");
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:source error:nil];
    if (!attributes || ![attributes.fileType isEqualToString:NSFileTypeRegular] || attributes.fileSize == 0) return CCFail(@"源文件缺失或无效");
    NSData *data = [NSData dataWithContentsOfFile:source options:NSDataReadingMappedIfSafe error:nil];
    UIImage *newImage = CCDecode(data);
    // Intentionally accept different dimensions: write the source bytes as-is.
    if (!newImage.CGImage) return CCFail(@"源 CPBitmap 无法解码，未写入");
    NSString *error = nil;
    if (!CCPreserveOriginal(path, &error)) return CCFail(error ?: @"无法保存苹果原始壁纸，已停止替换");
    if (!CCSetRecoveryWriteGuard(path, YES)) return CCFail(@"无法保护旧恢复副本，已取消写入。");
    if (!wq_write_if_unchanged_get_version(path, data, expected, NULL, &error)) return CCFail(error);
    NSString *root = CCRootForPath(path);
    BOOL repairSaved = CCSaveVerifiedRecoveryCopy(root, path, data);
    CCRecordVerifiedReplacement(root, path, data, repairSaved);
    CCSetCustomWallpaperChoice(path, repairSaved ? data : nil);
    if (!wq_set_user_immutable(path)) {
        return @{@"ok":@YES, @"message":@"已备份并写入，但没能锁定文件。下次连接车机时，系统可能会把它恢复成默认壁纸。"};
    }
    return @{@"ok":@YES, @"message":repairSaved ? @"壁纸已写入并回读核对，原图与修复副本已保留。" : @"壁纸已写入并回读核对，但修复副本未能保存。请检查本机存储空间。"};
}
+ (NSDictionary *)verify:(NSDictionary *)target source:(NSString *)source {
    NSString *path = target[@"path"];
    if (![path isKindOfClass:NSString.class] || !CCAllowed(path)) return CCFail(@"壁纸位置已变化。");
    NSDictionary *before = wq_file_version(path);
    NSData *expected = [NSData dataWithContentsOfFile:source];
    NSData *actual = wq_read(path, 0, NULL);
    if (!before || !expected.length || ![expected isEqualToData:actual] || ![before isEqual:wq_file_version(path)])
        return CCFail(@"壁纸内容与本次写入不一致。");
    return @{@"ok":@YES};
}
+ (NSDictionary *)cacheRecoveryPlan:(NSDictionary *)records files:(NSArray *)files root:(NSString *)root {
    NSMutableSet *presentSlots = NSMutableSet.new;
    NSMutableSet *presentVersions = NSMutableSet.new;
    for (NSDictionary *file in files) {
        NSString *path = file[@"path"];
        if (![path isKindOfClass:NSString.class] || ![path.stringByDeletingLastPathComponent isEqualToString:CCWallpaperDirectory(root)]) continue;
        NSString *slot = CCWallpaperSlot(path);
        if (!slot) continue;
        [presentSlots addObject:slot];
        NSInteger version = 0;
        CCWallpaperParseName(path.lastPathComponent, NULL, NULL, &version);
        [presentVersions addObject:@(version)];
    }
    NSMutableDictionary *slots = NSMutableDictionary.new;
    NSMutableSet *ambiguous = NSMutableSet.new;
    for (NSString *path in records) {
        NSDictionary *record = records[path];
        NSString *slot = CCWallpaperSlot(path);
        if (!slot || ![record isKindOfClass:NSDictionary.class] || ![record[@"root"] isEqual:root] ||
            ![path.stringByDeletingLastPathComponent isEqualToString:CCWallpaperDirectory(root)]) continue;
        NSInteger version = 0;
        CCWallpaperParseName(path.lastPathComponent, NULL, NULL, &version);
        if (presentVersions.count && ![presentVersions containsObject:@(version)]) continue;
        if (slots[slot]) [ambiguous addObject:slot];
        slots[slot] = path;
    }
    NSMutableArray *paths = NSMutableArray.new;
    for (NSString *slot in [[slots allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        if (![presentSlots containsObject:slot] && ![ambiguous containsObject:slot]) [paths addObject:slots[slot]];
    }
    return @{@"paths":paths, @"saved":@(slots.count), @"ambiguous":@(ambiguous.count)};
}
// Read only direct regular wallpaper children of a validated container's Caches.
// Keep a stable version and identity for the later copy-verify-cleanup transaction.
static NSDictionary *CCLooseWallpaper(NSString *root, NSString *name) {
    if (!CCWallpaperName(name) || !CCRootTrusted(root)) return nil;
    NSString *cursor = root;
    for (NSString *part in @[@"", @"Library", @"Caches"]) {
        if (part.length) cursor = [cursor stringByAppendingPathComponent:part];
        struct stat st;
        if (!wq_stat(cursor, &st) || !S_ISDIR(st.st_mode) || S_ISLNK(st.st_mode)) return nil;
    }
    NSString *path = [cursor stringByAppendingPathComponent:name];
    NSDictionary *before = wq_file_version(path);
    struct stat st;
    if (!before || !wq_stat(path, &st) || !S_ISREG(st.st_mode) || S_ISLNK(st.st_mode)) return nil;
    NSData *data = wq_read(path, 0, NULL);
    if (!data.length || !CCDecode(data) || ![before isEqual:wq_file_version(path)]) return nil;
    return @{@"path":path, @"data":data, @"version":before, @"identity":wq_identity_for_stat(&st)};
}
static BOOL CCCleanupLooseWallpaper(NSString *root, NSDictionary *source, NSString *target, NSData *expected) {
    if (!source || ![source[@"data"] isEqual:expected] || !CCAllowed(target) ||
        ![source[@"path"] isEqual:[[root stringByAppendingPathComponent:@"Library/Caches"] stringByAppendingPathComponent:target.lastPathComponent]]) return NO;
    NSDictionary *current = CCLooseWallpaper(root, target.lastPathComponent);
    NSDictionary *targetVersion = wq_file_version(target);
    if (!current || ![current[@"version"] isEqual:source[@"version"]] ||
        ![current[@"identity"] isEqual:source[@"identity"]] || ![current[@"data"] isEqual:expected] ||
        !targetVersion || ![wq_read(target, 0, NULL) isEqual:expected] ||
        ![targetVersion isEqual:wq_file_version(target)]) return NO;
    // The WQ deletion API pins identity and backs up the source before unlinking.
    // Locked or concurrently changed files are left in place for a later retry.
    NSString *error = nil;
    BOOL removed = wq_delete_expecting(source[@"path"], source[@"identity"], &error);
    if (!removed) wq_log(@"CarVista loose wallpaper retained: %@: %@", source[@"path"], error);
    return removed;
}
+ (NSArray<NSString *> *)resumedWallpaperNames:(NSDictionary *)replacements records:(NSDictionary *)records root:(NSString *)root {
    return CCResumedWallpaperNames(replacements, records, CCCanonical(root));
}
+ (BOOL)canReplaceRegeneratedWallpaper:(NSData *)current original:(NSData *)original custom:(NSData *)custom {
    return CCCanReplaceRegeneratedWallpaper(current, original, custom);
}
+ (NSDictionary *)recoverySource:(NSData *)backup loose:(NSData *)loose {
    // Inputs have already passed CPBitmap decoding and stable-read checks.
    if (loose.length && (!backup.length || [loose isEqual:backup])) return @{@"source":@"loose", @"data":loose};
    if (backup.length) return @{@"source":@"backup", @"data":backup};
    return @{@"source":@"default"};
}
static NSString *CCDiagnosticDirectory(void) {
    return [CCRepairDirectory().stringByDeletingLastPathComponent stringByAppendingPathComponent:@"WallpaperDiagnostics"];
}
static NSDictionary *CCDirectoryEvidence(NSString *directory) {
    NSMutableDictionary *result = [@{@"path":directory} mutableCopy];
    struct stat dir;
    errno = 0;
    if (!wq_stat(directory, &dir)) { result[@"statErrno"] = @(errno); return result; }
    result[@"inode"] = @(dir.st_ino);
    result[@"flags"] = @(dir.st_flags);
    if (!S_ISDIR(dir.st_mode) || S_ISLNK(dir.st_mode)) { result[@"invalidDirectory"] = @YES; return result; }
    NSString *error = nil;
    NSArray *names = wq_list(directory, &error);
    result[@"listingSucceeded"] = @(names != nil);
    if (error) result[@"listingError"] = error;
    NSMutableArray *items = NSMutableArray.new;
    for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)]) {
        if ([name containsString:@"/"] || [name isEqual:@"."] || [name isEqual:@".."]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSMutableDictionary *item = [@{@"name":name, @"wallpaper":@(CCWallpaperName(name))} mutableCopy];
        struct stat st;
        errno = 0;
        if (!wq_stat(path, &st)) { item[@"statErrno"] = @(errno); [items addObject:item]; continue; }
        item[@"inode"] = @(st.st_ino); item[@"device"] = @(st.st_dev);
        item[@"bytes"] = @(st.st_size); item[@"mode"] = @(st.st_mode);
        item[@"uid"] = @(st.st_uid); item[@"gid"] = @(st.st_gid);
        item[@"flags"] = @(st.st_flags); item[@"immutable"] = @((st.st_flags & UF_IMMUTABLE) != 0);
        item[@"modifiedSeconds"] = @(st.st_mtimespec.tv_sec); item[@"modifiedNanoseconds"] = @(st.st_mtimespec.tv_nsec);
        item[@"changedSeconds"] = @(st.st_ctimespec.tv_sec); item[@"changedNanoseconds"] = @(st.st_ctimespec.tv_nsec);
        item[@"createdSeconds"] = @(st.st_birthtimespec.tv_sec); item[@"createdNanoseconds"] = @(st.st_birthtimespec.tv_nsec);
        if (CCWallpaperName(name) && S_ISREG(st.st_mode) && !S_ISLNK(st.st_mode)) {
            NSDictionary *version = wq_file_version(path);
            NSData *data = wq_read(path, 0, &error);
            item[@"stableRead"] = @(version && [version isEqual:wq_file_version(path)]);
            if (data) { item[@"sha256"] = CCDigest(data); item[@"decodable"] = @(CCDecode(data) != nil); }
            else if (error) item[@"readError"] = error;
        }
        [items addObject:item];
    }
    result[@"files"] = items;
    return result;
}
static NSDictionary *CCWallpaperEvidence(NSString *root) {
    NSDictionary *loose = CCDirectoryEvidence([root stringByAppendingPathComponent:@"Library/Caches"]);
    NSDictionary *mapped = CCDirectoryEvidence(CCWallpaperDirectory(root));
    NSMutableDictionary *a = NSMutableDictionary.new, *b = NSMutableDictionary.new;
    for (NSDictionary *item in loose[@"files"]) if ([item[@"wallpaper"] boolValue]) a[item[@"name"]] = item;
    for (NSDictionary *item in mapped[@"files"]) if ([item[@"wallpaper"] boolValue]) b[item[@"name"]] = item;
    NSMutableSet *names = [NSMutableSet setWithArray:a.allKeys]; [names addObjectsFromArray:b.allKeys];
    NSMutableArray *comparison = NSMutableArray.new;
    for (NSString *name in [[names allObjects] sortedArrayUsingSelector:@selector(compare:)]) {
        NSDictionary *x = a[name], *y = b[name];
        [comparison addObject:@{@"name":name, @"inCaches":@(x != nil), @"inMappedCache":@(y != nil),
            @"sameSHA256":@(x[@"sha256"] && [x[@"sha256"] isEqual:y[@"sha256"]]),
            @"sameInode":@(x && y && [x[@"inode"] isEqual:y[@"inode"]] && [x[@"device"] isEqual:y[@"device"]])}];
    }
    return @{@"capturedAtEpoch":@(NSDate.date.timeIntervalSince1970), @"root":root,
        @"caches":loose, @"mappedCache":mapped, @"comparison":comparison};
}
static void CCSaveWallpaperEvidence(NSDictionary *record) {
    NSString *directory = CCDiagnosticDirectory();
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *name = [NSString stringWithFormat:@"%.6f-%@.json", NSDate.date.timeIntervalSince1970, NSUUID.UUID.UUIDString];
    NSData *data = [NSJSONSerialization dataWithJSONObject:record options:NSJSONWritingSortedKeys error:nil];
    if (![data writeToFile:[directory stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:nil]) wq_log(@"CarVista: diagnostic evidence could not be saved");
    NSArray *names = [[fm contentsOfDirectoryAtPath:directory error:nil] sortedArrayUsingSelector:@selector(compare:)];
    for (NSUInteger i = 0; names.count > 20 && i < names.count - 20; i++) [fm removeItemAtPath:[directory stringByAppendingPathComponent:names[i]] error:nil];
}
+ (NSDictionary *)selfCheck {
    CCSetup();
    // Probe before discovery, and force it: walking the candidate containers
    // issues chain grants, and one refusal stands the channel down for 30 s. A
    // probe placed after that walk reports the walk's damage, not the handshake.
    NSDictionary *handshake = (wq_app_group().length && wq_worse_query_supported())
        ? nil : [self hotd0gProbe:YES];
    NSDictionary *scan = [self discover:NO];
    NSString *root = scan[@"root"];
    NSMutableDictionary *result = [scan mutableCopy];
    if (root.length && CCRegisterRoot(root)) {
        // Keep the verified location even when CarPlay has not generated wallpaper files yet.
        [NSUserDefaults.standardUserDefaults setObject:CCCanonical(root) forKey:@"CCContainer"];
        result[@"evidence"] = CCWallpaperEvidence(root);
    }
    NSUInteger copies = 0;
    NSDictionary *records = CCRepairRecords();
    for (NSString *path in records) {
        NSDictionary *record = records[path];
        if ([record isKindOfClass:NSDictionary.class] && [record[@"root"] isEqual:root] && CCRepairData(record)) copies++;
    }
    result[@"validRepairCopies"] = @(copies);
    result[@"accessChannel"] = [self accessChannel];
    // The bridge refuses nothing on its own, but the service compares signing
    // identities, so a re-signed build with a foreign App ID fails at connect.
    // Reading the signature costs nothing and makes that case self-evident.
    result[@"signing"] = [self signingInfo];
    if (handshake) result[@"hotd0g"] = handshake;
    // Read after discovery: the walk's own grants are the ones that fail when
    // the container cannot be reached, and their stage is the explanation.
    NSString *grantFailure = [self hotd0gFailure];
    if (grantFailure.length) result[@"hotd0gFailure"] = grantFailure;
    return result;
}
// Read only current mapped cache files; never perform a full container scan.
+ (NSArray<NSDictionary *> *)availableWallpaperFiles {
    if (!wq_access_available()) return nil;
    CCSetup();
    NSString *root = [NSUserDefaults.standardUserDefaults stringForKey:@"CCContainer"];
    if (!root.length || !CCRegisterRoot(root)) {
        root = nil;
        for (NSString *candidate in wq_ls_container_paths(nil)) {
            if (!CCRegisterRoot(candidate)) continue;
            root = candidate;
            break;
        }
    }
    if (!root.length) return nil;

    NSString *directory = CCWallpaperDirectory(root);
    struct stat info;
    errno = 0;
    if (!wq_stat(directory, &info)) {
        int failure = errno;
        directory = CCResolveWallpaperDirectory(root);
        if (!directory) return failure == ENOENT ? @[] : nil;
        if (!wq_stat(directory, &info)) return nil;
    }
    if (!S_ISDIR(info.st_mode)) return nil;
    NSArray *names = wq_list(directory, NULL);
    if (!names) return nil;

    NSMutableArray *files = NSMutableArray.new;
    NSUInteger inspected = 0;
    for (NSString *name in names) {
        if (!CCWallpaperName(name)) continue;
        if (++inspected > 200) break;
        @autoreleasepool {
            NSString *path = [directory stringByAppendingPathComponent:name];
            if (!CCAllowed(path)) continue;
            NSDictionary *version = wq_file_version(path);
            if (!version) continue;
            UIImage *image = CCDecode(wq_read(path, 0, NULL));
            if (!image.CGImage || ![version isEqual:wq_file_version(path)]) continue;
            [files addObject:@{@"name":name, @"width":@(CGImageGetWidth(image.CGImage)),
                @"height":@(CGImageGetHeight(image.CGImage))}];
        }
    }
    return files;
}
+ (NSArray *)wallpaperDiagnosticHistory {
    NSMutableArray *records = NSMutableArray.new;
    NSString *directory = CCDiagnosticDirectory();
    NSArray *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *name in names) {
        NSData *data = [NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:name]];
        id record = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if ([record isKindOfClass:NSDictionary.class]) [records addObject:record];
    }
    return records;
}
static NSArray<NSString *> *CCRecoveryCandidateNames(NSString *root, NSDictionary *records, NSArray *present) {
    NSMutableDictionary *bySlot = NSMutableDictionary.new;
    for (NSString *name in CCRememberedSlotNames(root)) bySlot[CCWallpaperSlot(name)] = name;
    // An individually confirmed copy is sufficient even if CarPlay has never generated all twelve files.
    NSString *directory = CCWallpaperDirectory(root);
    NSMutableArray *files = NSMutableArray.new;
    for (NSString *name in present) [files addObject:@{@"path":[directory stringByAppendingPathComponent:name]}];
    NSDictionary *plan = [CCEngine cacheRecoveryPlan:records files:files root:root];
    NSDictionary *choices = [NSUserDefaults.standardUserDefaults dictionaryForKey:CCCustomWallpaperChoicesKey];
    for (NSString *path in plan[@"paths"]) {
        NSString *slot = CCWallpaperSlot(path);
        BOOL explicitlyApplied = [choices[path] isEqual:records[path][@"digest"]];
        if (slot && (present.count || !bySlot[slot] || explicitlyApplied)) bySlot[slot] = path.lastPathComponent;
    }
    return [bySlot.allValues sortedArrayUsingSelector:@selector(compare:)];
}
+ (BOOL)hasWallpaperRecoveryCopies {
    NSString *root = [NSUserDefaults.standardUserDefaults stringForKey:@"CCContainer"];
    if (!root.length) return NO;
    root = CCCanonical(root);
    NSDictionary *records = CCEligibleRepairRecords();
    NSString *directory = CCWallpaperDirectory(root);
    for (NSString *name in CCRecoveryCandidateNames(root, records, @[])) {
        NSDictionary *record = records[[directory stringByAppendingPathComponent:name]];
        if ([record isKindOfClass:NSDictionary.class] && [record[@"root"] isEqual:root] &&
            CCRepairData(record)) return YES;
    }
    return NO;
}
+ (NSDictionary *)maintainWallpaperCache:(NSDictionary<NSString *, NSData *> *)defaults {
    (void)defaults;
    return [self maintainWallpaperCacheInBackground:NO cancelled:^BOOL{ return NO; }];
}
+ (NSDictionary *)maintainWallpaperCacheInBackground:(BOOL)background cancelled:(BOOL (^)(void))cancelled {
    NSMutableDictionary *result = [@{@"ok":@NO, @"skipped":@YES} mutableCopy];
    if (cancelled()) { result[@"status"] = @"expired"; return result; }
    CCSetup();
    NSString *root = [NSUserDefaults.standardUserDefaults stringForKey:@"CCContainer"];
    if (!root.length) { result[@"status"] = @"no_target"; return result; }
    if (!wq_access_available()) {
        result[@"status"] = @"backend_unavailable";
        return result;
    }
    if (!CCRegisterRoot(root)) { result[@"status"] = @"target_unavailable"; return result; }
    root = CCCanonical(root);
    NSString *directory = CCWallpaperDirectory(root);
    struct stat directoryStat;
    errno = 0;
    BOOL directoryExists = wq_stat(directory, &directoryStat);
    int directoryError = errno;
    if (!directoryExists) {
        NSString *resolved = CCResolveWallpaperDirectory(root);
        if (resolved) {
            directory = resolved;
            directoryExists = wq_stat(directory, &directoryStat);
            directoryError = errno;
        }
    }
    NSArray *listed = nil;
    if (directoryExists && S_ISDIR(directoryStat.st_mode)) listed = wq_list(directory, NULL);
    else if (!directoryExists && directoryError == ENOENT) listed = @[];
    if (!listed) { result[@"status"] = @"cache_unreadable"; return result; }

    // Background scheduling needs only the mapped slots and recovery outcomes.
    NSDictionary *beforeEvidence = background ? nil : CCWallpaperEvidence(root);
    if (beforeEvidence) CCSaveWallpaperEvidence(@{@"stage":@"beforeAutomaticRecovery", @"snapshot":beforeEvidence});
    @try {
        NSMutableArray *present = NSMutableArray.new;
        for (NSString *name in listed) {
            if (!CCWallpaperName(name)) continue;
            NSString *path = [directory stringByAppendingPathComponent:name];
            struct stat st;
            errno = 0;
            if (wq_stat(path, &st)) {
                // An existing file or non-regular entry still occupies the slot.
                [present addObject:name];
            } else if (errno != ENOENT) {
                result[@"status"] = @"cache_unreadable";
                return result;
            }
        }
        result[@"present"] = @(present.count);
        CCRecoverRegeneratedWallpapers(root, present, result, cancelled);
        if (cancelled()) { result[@"status"] = @"expired"; return result; }

        if (!background && present.count) {
            NSArray *files = CCWalkContainer(root, NSMutableArray.new, nil);
            CCKeepWallpapers(root, files);
        }
        BOOL paused = CCWallpaperFillSuppressed();
        NSDictionary *records = CCEligibleRepairRecords();
        NSArray<NSString *> *names = CCRecoveryCandidateNames(root, records, present);
        NSSet *resumedNames = nil;
        if (paused) {
            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
            result[@"pauseUntilEpoch"] = @([defaults doubleForKey:CCSuppressWallpaperFillKey]);
            NSDictionary *replacements = [defaults dictionaryForKey:CCResumedWallpaperCopiesKey];
            NSArray *resumed = CCResumedWallpaperNames(replacements, records, root);
            resumedNames = [NSSet setWithArray:resumed];
            if (resumed.count) {
                // A re-applied slot may have a newer filename than the remembered set.
                NSMutableDictionary *bySlot = NSMutableDictionary.new;
                for (NSString *name in names) bySlot[CCWallpaperSlot(name)] = name;
                for (NSString *name in resumed) bySlot[CCWallpaperSlot(name)] = name;
                names = bySlot.allValues;
            }
        }
        if (!names.count) {
            result[@"ok"] = @(paused || present.count > 0);
            result[@"status"] = paused ? @"suppressed" : present.count ? @"complete" : @"no_backup";
            return result;
        }

        NSMutableSet *presentSlots = NSMutableSet.new;
        NSMutableSet *presentVersions = NSMutableSet.new;
        NSSet *presentNames = [NSSet setWithArray:present];
        for (NSString *name in present) {
            [presentSlots addObject:CCWallpaperSlot(name)];
            NSInteger version = 0;
            CCWallpaperParseName(name, NULL, NULL, &version);
            [presentVersions addObject:@(version)];
        }
        NSMutableArray *missing = NSMutableArray.new;
        NSUInteger occupied = 0, pausedSlots = 0;
        for (NSString *name in names) {
            if ([presentNames containsObject:name]) continue;
            NSString *slot = CCWallpaperSlot(name);
            NSInteger version = 0;
            CCWallpaperParseName(name, NULL, NULL, &version);
            if ([presentSlots containsObject:slot] ||
                (presentVersions.count && ![presentVersions containsObject:@(version)])) { occupied++; continue; }
            if (paused && ![resumedNames containsObject:name]) { pausedSlots++; continue; }
            [missing addObject:name];
        }
        result[@"missing"] = @(missing.count);
        result[@"occupied"] = @(occupied);
        result[@"missingSlots"] = missing;
        if (pausedSlots) result[@"pausedSlots"] = @(pausedSlots);
        NSMutableDictionary *prepared = NSMutableDictionary.new;
        for (NSString *name in missing) {
            if (cancelled()) { result[@"status"] = @"expired"; return result; }
            NSString *path = [directory stringByAppendingPathComponent:name];
            NSDictionary *record = records[path];
            if (![record isKindOfClass:NSDictionary.class] || ![record[@"root"] isEqual:root]) continue;
            NSData *data = CCRepairData(record);
            if (data) prepared[path] = data;
        }
        result[@"available"] = @(prepared.count);
        if (!missing.count) {
            result[@"ok"] = @YES;
            result[@"status"] = pausedSlots ? @"suppressed" : occupied ? @"slots_changed" : @"complete";
            return result;
        }
        if (!prepared.count) { result[@"status"] = @"no_backup"; return result; }
        if (cancelled()) { result[@"status"] = @"expired"; return result; }

        if (!CCEnsureWallpaperDirectory(root, NULL)) { result[@"status"] = @"directory_failed"; return result; }
        for (NSString *path in prepared) {
            if (cancelled()) { result[@"status"] = @"expired"; return result; }
            if (!CCKeepData(root, path, prepared[path])) { result[@"status"] = @"backup_failed"; return result; }
        }
        NSDictionary *customChoices = [NSUserDefaults.standardUserDefaults dictionaryForKey:CCCustomWallpaperChoicesKey];
        NSUInteger repaired = 0, customRestored = 0, failed = 0, attempted = 0, unlocked = 0;
        BOOL expired = NO;
        NSMutableDictionary<NSString *, NSNumber *> *reasons = NSMutableDictionary.new;
        for (NSString *path in [[prepared allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            if (cancelled()) { expired = YES; break; }
            NSArray *currentNames = wq_list(directory, NULL);
            NSString *slot = CCWallpaperSlot(path);
            BOOL occupiedNow = NO;
            for (NSString *name in currentNames) {
                if ([CCWallpaperSlot(name) isEqual:slot]) { occupiedNow = YES; break; }
            }
            NSString *reason = nil;
            if (!currentNames) reason = @"cache_unreadable";
            else if (occupiedNow) reason = @"slot_occupied";
            else {
                if (cancelled()) { expired = YES; break; }
                attempted++;
                NSDictionary *repair = [self repairCache:@{@"path":path}];
                if ([repair[@"ok"] boolValue]) {
                    repaired++;
                    NSString *customDigest = customChoices[path];
                    if (customDigest && [customDigest isEqual:CCDigest(prepared[path])]) customRestored++;
                    if (![repair[@"locked"] boolValue]) unlocked++;
                } else {
                    reason = repair[@"reason"] ?: @"repair_preflight_failed";
                    wq_log(@"CarVista automatic repair: %@: %@", path, repair[@"message"]);
                }
            }
            if (reason) {
                failed++;
                reasons[reason] = @([reasons[reason] unsignedIntegerValue] + 1);
            }
        }
        result[@"ok"] = @(!expired && repaired == missing.count);
        result[@"skipped"] = @NO;
        result[@"status"] = expired ? @"expired" : repaired == missing.count ? @"restored" : repaired ? @"partial" : @"write_failed";
        result[@"attempted"] = @(attempted);
        result[@"repaired"] = @(repaired);
        if (customRestored) result[@"customRestored"] = @(customRestored);
        result[@"failed"] = @(failed);
        result[@"failureReasons"] = reasons;
        result[@"unlockedAfterRepair"] = @(unlocked);
        return result;
    } @finally {
        if (beforeEvidence) CCSaveWallpaperEvidence(@{@"stage":@"afterAutomaticRecovery", @"beforeCapturedAtEpoch":beforeEvidence[@"capturedAtEpoch"], @"snapshot":CCWallpaperEvidence(root)});
    }
}
+ (NSDictionary *)repairCache:(NSDictionary *)target {
    NSString *path = target[@"path"];
    if (![path isKindOfClass:NSString.class]) return CCFail(@"壁纸位置无效，请重新查找。");
    path = CCCanonical(path);
    NSString *root = CCRootForPath(path);
    NSDictionary *record = CCEligibleRepairRecords()[path];
    if (!root || ![record isKindOfClass:NSDictionary.class] || ![record[@"root"] isEqual:root] ||
        !CCRootTrusted(root) || !CCOriginalName(path.lastPathComponent))
        return CCFail(@"此位置尚未经过本机确认，未执行补回。");
    if (![path.stringByDeletingLastPathComponent isEqualToString:CCWallpaperDirectory(root)] ||
        !CCWallpaperName(path.lastPathComponent))
        return CCFail(@"该记录不属于 CarPlay 图片缓存目录，未执行补回。");
    NSData *data = CCRepairData(record);
    if (!data) return CCFail(@"修复副本未通过完整性检查，未写入系统。");
    NSString *error = nil;
    if (!CCEnsureWallpaperDirectory(root, &error)) return CCFail(error ?: @"无法重建壁纸缓存目录。");
    struct stat st;
    errno = 0;
    if (wq_stat(path, &st) || errno != ENOENT)
        return @{@"ok":@NO, @"reason":@"slot_unavailable", @"message":@"此位置已存在文件或暂时无法访问，未覆盖现有内容。请刷新列表。"};
    // Exclusive creation: a file appearing concurrently must never be overwritten.
    if (!wq_create_file(path, data, &error)) return @{@"ok":@NO, @"reason":@"create_failed", @"message":error ?: @"未能补回该壁纸。"};
    NSDictionary *writtenVersion = wq_file_version(path);
    if (!writtenVersion || !CCAllowed(path) || ![wq_read(path, 0, &error) isEqualToData:data] ||
        ![writtenVersion isEqual:wq_file_version(path)])
        return @{@"ok":@NO, @"reason":@"verification_failed", @"message":@"补回后的内容未通过核对，请保留诊断报告后重试。"};
    BOOL locked = wq_set_user_immutable(path);
    return @{@"ok":@YES, @"locked":@(locked), @"message":locked ? @"已重建原缓存位置并从本机副本补回壁纸，内容核对通过。请重新连接 CarPlay 检查效果。" : @"壁纸已补回并核对，但未能锁定；系统之后可能重新生成缓存。"};
}
+ (NSDictionary *)unlockWallpapers {
    NSDictionary *found = [self discover:NO];
    if (![found[@"ok"] boolValue]) return found;
    NSArray *files = found[@"files"];
    NSInteger cleared = 0, failed = 0;
    for (NSDictionary *file in files) {
        if ([file[@"missing"] boolValue]) continue;
        NSString *path = file[@"path"];
        if (![path isKindOfClass:NSString.class] || !CCAllowed(path) || !wq_clear_user_immutable(path)) failed++;
        else cleared++;
    }
    if (cleared == 0) return CCFail(failed ? @"没能解除壁纸锁定。" : @"没有可解锁的车机壁纸。请先在车机切换内置壁纸后再试。");
    if (failed) return @{@"ok":@NO, @"unlocked":@(cleared), @"message":[NSString stringWithFormat:@"已解除 %ld 个，%ld 个未能解除。", (long)cleared, (long)failed]};
    return @{@"ok":@YES, @"unlocked":@(cleared), @"message":[NSString stringWithFormat:@"已解除 %ld 个壁纸文件的锁定。其他软件现在可以替换。", (long)cleared]};
}
static void CCAdoptExistingOriginals(void) {
    NSString *base = wq_backup_root();
    NSDirectoryEnumerator *enumerator = [NSFileManager.defaultManager enumeratorAtPath:base];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *relative in enumerator) {
        if (![relative.pathExtension.lowercaseString isEqualToString:@"cpbitmap"]) continue;
        NSString *backup = [base stringByAppendingPathComponent:relative];
        NSString *target = wq_backup_original_path(backup);
        if (!CCOriginalName(target.lastPathComponent) || [seen containsObject:target.lastPathComponent]) continue;
        [seen addObject:target.lastPathComponent];
        CCPreserveOriginal(target, NULL);
    }
}
+ (NSArray<NSDictionary *> *)backups {
    CCAdoptExistingOriginals();
    NSMutableArray *items = NSMutableArray.new;
    NSString *base = CCOriginalsDirectory();
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:base error:nil];
    for (NSString *name in names) {
        if (!CCOriginalName(name)) continue;
        NSString *path = [base stringByAppendingPathComponent:name];
        NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
        if (![attributes.fileType isEqualToString:NSFileTypeRegular] || attributes.fileSize == 0) continue;
        NSData *json = [NSData dataWithContentsOfFile:[path stringByAppendingPathExtension:@"json"]];
        NSDictionary *record = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
        NSString *target = [record[@"target"] isKindOfClass:NSString.class] ? record[@"target"] : @"";
        [items addObject:@{@"path":path, @"original":target, @"name":CCOriginalDisplayName(name),
            @"date":attributes.fileCreationDate ?: attributes.fileModificationDate ?: NSDate.distantPast,
            @"bytes":@(attributes.fileSize), @"originalWallpaper":@YES}];
    }
    return [items sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] compare:b[@"name"]];
    }];
}
+ (NSDictionary *)restore:(NSString *)backup {
    CCSetup();
    if ([backup.stringByDeletingLastPathComponent isEqualToString:CCSnapshotRoot()] && [[NSUUID alloc] initWithUUIDString:backup.lastPathComponent]) {
        [self discover:YES];
        NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfFile:[backup stringByAppendingPathComponent:@"manifest.plist"]];
        NSArray *files = manifest[@"files"];
        if (![files isKindOfClass:NSArray.class] || !files.count) return CCFail(@"此备份没有可恢复的文件。");
        NSMutableArray *targets = NSMutableArray.new;
        NSMutableDictionary *contents = NSMutableDictionary.new;
        for (NSDictionary *item in files) {
            NSString *file = item[@"file"], *target = item[@"target"];
            if (![file isKindOfClass:NSString.class] || ![file.lastPathComponent isEqualToString:file] || !CCAllowed(target)) return CCFail(@"备份目标不可用。");
            NSData *data = [NSData dataWithContentsOfFile:[backup stringByAppendingPathComponent:file]];
            if (!data.length || ![CCDigest(data) isEqual:item[@"digest"]]) return CCFail(@"备份完整性检查失败。");
            contents[target] = data;
            [targets addObject:@{@"path":target}];
        }
        NSDictionary *snapshot = [self saveSnapshot:targets];
        if (![snapshot[@"ok"] boolValue]) return snapshot;
        for (NSDictionary *item in files) {
            NSData *data = contents[item[@"target"]];
            NSString *target = item[@"target"], *error = nil;
            if (!CCSetRecoveryWriteGuard(target, YES)) return CCFail(@"无法保护旧恢复副本，已停止还原。");
            if (!wq_write_if_unchanged_get_version(target, data, wq_file_version(target), NULL, &error)) return CCFail(error);
            CCSetCustomWallpaperChoice(target, nil);
            CCSaveVerifiedRecoveryCopy(CCRootForPath(target), target, data);
            wq_set_user_immutable(target);
        }
        return @{@"ok":@YES, @"message":@"备份已恢复，请重新连接 CarPlay 查看效果。"};
    }
    NSString *original = nil;
    NSString *originalRoot = [CCCanonical(CCOriginalsDirectory()) stringByAppendingString:@"/"];
    if ([CCCanonical(backup) hasPrefix:originalRoot]) {
        NSData *json = [NSData dataWithContentsOfFile:[backup stringByAppendingPathExtension:@"json"]];
        NSDictionary *record = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
        NSString *saved = [record[@"target"] isKindOfClass:NSString.class] ? record[@"target"] : nil;
        original = CCCurrentTarget(backup.lastPathComponent, saved);
    }
    if (!original) original = wq_backup_original_path(backup);
    if (!original || !CCAllowed(original)) return CCFail(@"请先扫描并确认原壁纸容器。只允许恢复仍存在的同一目标文件。");
    NSDictionary *expected = wq_file_version(original);
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:backup error:nil];
    if (!expected || ![attributes.fileType isEqualToString:NSFileTypeRegular] || attributes.fileSize == 0) return CCFail(@"目标或备份文件无效");
    NSData *data = [NSData dataWithContentsOfFile:backup options:NSDataReadingMappedIfSafe error:nil];
    if (!CCDecode(data)) return CCFail(@"备份无法解码，拒绝恢复");
    NSString *error = nil;
    NSDictionary *snapshot = [self saveSnapshot:@[@{@"path":original, @"version":expected}]];
    if (![snapshot[@"ok"] boolValue]) return snapshot;
    if (!CCSetRecoveryWriteGuard(original, YES)) return CCFail(@"无法保护旧恢复副本，已停止还原。");
    if (!wq_write_if_unchanged_get_version(original, data, expected, NULL, &error)) return CCFail(error);
    CCSetCustomWallpaperChoice(original, nil);
    CCSaveVerifiedRecoveryCopy(CCRootForPath(original), original, data);
    if (!wq_set_user_immutable(original)) {
        return @{@"ok":@YES, @"message":@"恢复完成，但没能锁定文件。下次连接车机时，系统可能会把它恢复成默认壁纸。"};
    }
    return @{@"ok":@YES, @"message":@"恢复完成，并已锁定。请重启 iPhone 后连接 CarPlay 检查效果。"};
}

+ (NSDictionary *)clearWallpaperImages {
    NSDictionary *found = [self discover:NO];
    if (![found[@"ok"] boolValue]) return found;
    NSArray *roots;
    @synchronized (CCRoots) { roots = CCRoots.allObjects; }
    if (!roots.count) return CCFail(@"未找到车机壁纸缓存。");
    NSUInteger removed = 0, failed = 0;
    for (NSString *root in roots) {
        if (!CCRootTrusted(root)) continue;
        NSString *directory = CCWallpaperDirectory(root);
        struct stat dir;
        if (!wq_stat(directory, &dir) || !S_ISDIR(dir.st_mode) || S_ISLNK(dir.st_mode)) continue;
        NSString *error = nil;
        NSArray *names = wq_list(directory, &error);
        if (!names) return CCFail(error ?: @"无法读取壁纸缓存目录。");
        for (NSString *name in names) {
            if (!name.length || [name containsString:@"/"] || [name isEqual:@"."] || [name isEqual:@".."]) continue;
            NSString *path = [directory stringByAppendingPathComponent:name];
            struct stat st;
            if (!wq_stat(path, &st) || S_ISLNK(st.st_mode) || !S_ISREG(st.st_mode) || !CCAllowed(path)) continue;
            if ((st.st_flags & (UF_IMMUTABLE | UF_APPEND)) && !wq_clear_user_immutable(path)) { failed++; continue; }
            if (!wq_stat(path, &st) || S_ISLNK(st.st_mode) || !S_ISREG(st.st_mode)) { failed++; continue; }
            NSString *deleteError = nil;
            if (wq_delete_expecting(path, wq_identity_for_stat(&st), &deleteError)) removed++;
            else failed++;
        }
    }
    if (removed == 0 && failed > 0) return CCFail(@"壁纸缓存未能清空，请稍后重试。");
    [NSUserDefaults.standardUserDefaults removeObjectForKey:CCResumedWallpaperCopiesKey];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:CCCustomWallpaperChoicesKey];
    [NSUserDefaults.standardUserDefaults setDouble:[NSDate date].timeIntervalSince1970 + 24 * 60 * 60 forKey:CCSuppressWallpaperFillKey];
    return @{@"ok":@YES, @"removed":@(removed),
        @"message":[NSString stringWithFormat:@"已清空 %lu 个壁纸缓存文件。请在车机的壁纸设置中重新选择内置壁纸。", (unsigned long)removed]};
}

@end
