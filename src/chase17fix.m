#import <Foundation/Foundation.h>
#include <errno.h>
#include <pwd.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// In libSystem, but the iOS SDK ships no header for them.
extern int proc_listallpids(void *buffer, int buffersize);
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

enum { kOK = 0, kFailed = 1, kUsage = 2, kNotReady = 3 };

static NSString *const kConfigPath = @"Library/Caches/MON/mobileConfig_Chase_Prod.json";
static NSString *const kResponseDir = @"Library/Caches/JPMobileNetworkPersistentCache/fsCachedData";

#pragma mark - Chase

static NSString *findChaseDataDir(void) {
    NSString *appsRoot = @"/var/mobile/Containers/Data/Application";
    for (NSString *entry in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:appsRoot error:nil]) {
        NSString *dir = [appsRoot stringByAppendingPathComponent:entry];
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:
            [dir stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"]];
        if ([plist[@"MCMMetadataIdentifier"] isEqual:@"com.chase"]) return dir;
    }
    return nil;
}

// Chase could rewrite its config while we patch it, and keeps the old one in memory.
static void closeChase(void) {
    pid_t pids[4096];
    int count = proc_listallpids(pids, sizeof(pids));
    for (int i = 0; i < count; i++) {
        char path[4096];
        if (pids[i] <= 1 || proc_pidpath(pids[i], path, sizeof(path)) <= 0) continue;
        NSString *bundle = [@(path) stringByDeletingLastPathComponent];
        if (![bundle.pathExtension isEqualToString:@"app"]) continue;
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
            [bundle stringByAppendingPathComponent:@"Info.plist"]];
        if (![info[@"CFBundleIdentifier"] isEqual:@"com.chase"]) continue;

        if (kill(pids[i], SIGKILL) != 0) continue;
        for (int n = 0; n < 20 && kill(pids[i], 0) == 0; n++) usleep(100000);
        printf("Closed Chase\n");
    }
}

#pragma mark - Files

static BOOL isLocked(NSString *path) {
    struct stat st;
    return stat(path.fileSystemRepresentation, &st) == 0 && (st.st_flags & UF_IMMUTABLE);
}

static BOOL reportErrno(const char *action, NSString *path) {
    fprintf(stderr, "chase17fix: %s failed for %s: %s\n", action, path.fileSystemRepresentation, strerror(errno));
    return NO;
}

static BOOL unlockFile(NSString *path) {
    const char *p = path.fileSystemRepresentation;
    if (chflags(p, 0) != 0) return reportErrno("chflags", path);
    if (chmod(p, 0644) != 0) return reportErrno("chmod", path);
    return YES;
}

static BOOL lockFile(NSString *path) {
    const char *p = path.fileSystemRepresentation;
    struct passwd *pw = getpwnam("mobile");
    if (pw && chown(p, pw->pw_uid, pw->pw_gid) != 0) return reportErrno("chown", path);
    if (chmod(p, 0444) != 0) return reportErrno("chmod", path);
    if (chflags(p, UF_IMMUTABLE) != 0) return reportErrno("chflags", path);
    if (!isLocked(path)) {
        fprintf(stderr, "chase17fix: %s did not stay locked\n", p);
        return NO;
    }
    return YES;
}

// Takes finished contents, so the file is only unlocked for the write itself.
static BOOL replaceAndLock(NSString *path, NSData *contents) {
    BOOL wasLocked = isLocked(path);
    if (!unlockFile(path)) {
        if (wasLocked) lockFile(path);
        return NO;
    }
    NSError *err = nil;
    if (![contents writeToFile:path options:NSDataWritingAtomic error:&err]) {
        fprintf(stderr, "chase17fix: failed to write %s: %s\n",
                path.fileSystemRepresentation, err.localizedDescription.UTF8String);
        if (wasLocked) lockFile(path);
        return NO;
    }
    return lockFile(path);
}

#pragma mark - Config

static NSDictionary *wantedUpdateCheck(void) {
    return @{
        @"BlockOSVersionsBelow": @"16.0",
        @"NagOSVersionsBelow": @"16.0",
        @"BlockVersionsAtOrBelow": @"1.0.0",
        @"NagVersionsAtOrBelow": @"1.0.0",
        @"DoNotBlockVersions": @[@"4.750", @"4.750.49644"],
        @"DoNotNagVersions": @[@"4.750", @"4.750.49644"],
    };
}

static id parseMutableJSON(NSData *data) {
    if (!data) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    return [obj isKindOfClass:[NSMutableDictionary class]] ? obj : nil;
}

// The config is JSON whose "dict" value is more JSON, base64-encoded.
static NSMutableDictionary *readConfig(NSString *path, NSMutableDictionary **outerOut) {
    NSMutableDictionary *outer = parseMutableJSON([NSData dataWithContentsOfFile:path]);
    if (![outer[@"dict"] isKindOfClass:[NSString class]]) return nil;
    if (outerOut) *outerOut = outer;
    return parseMutableJSON([[NSData alloc] initWithBase64EncodedString:outer[@"dict"] options:0]);
}

static BOOL isConfigPatched(NSString *path) {
    NSDictionary *data = readConfig(path, NULL)[@"Data"];
    if (![data isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *check = data[@"updateCheck"];
    if (![check isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *wanted = wantedUpdateCheck();
    for (NSString *key in wanted) {
        if (![check[key] isEqual:wanted[key]]) return NO;
    }
    return YES;
}

static BOOL patchConfig(NSString *path) {
    NSMutableDictionary *outer = nil;
    NSMutableDictionary *inner = readConfig(path, &outer);
    if (!inner) {
        fprintf(stderr, "chase17fix: could not read %s (unexpected format)\n", path.fileSystemRepresentation);
        return NO;
    }

    inner[@"CacheDuration"] = @(52560000);
    if (![inner[@"Data"] isKindOfClass:[NSMutableDictionary class]]) inner[@"Data"] = [NSMutableDictionary dictionary];
    NSMutableDictionary *data = inner[@"Data"];
    if (![data[@"updateCheck"] isKindOfClass:[NSMutableDictionary class]]) data[@"updateCheck"] = [NSMutableDictionary dictionary];
    [data[@"updateCheck"] addEntriesFromDictionary:wantedUpdateCheck()];

    NSData *innerJSON = [NSJSONSerialization dataWithJSONObject:inner options:0 error:nil];
    outer[@"dict"] = [innerJSON base64EncodedStringWithOptions:0];
    NSData *outerJSON = [NSJSONSerialization dataWithJSONObject:outer options:0 error:nil];
    return replaceAndLock(path, outerJSON);
}

#pragma mark - Cached responses

// Rewrites whatever version is set, keeping the byte length the same by padding
// with spaces after the closing quote. Returns nil if there is nothing to patch.
static NSData *patchedResponse(NSData *original) {
    // Latin-1 maps every byte to one character, so offsets match and nothing is lost.
    NSString *text = [[NSString alloc] initWithData:original encoding:NSISOLatin1StringEncoding];
    if (![text containsString:@"\"BlockOSVersionsBelow\""]) return nil;

    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:
        @"\"(?:Block|Nag)(OSVersionsBelow|VersionsAtOrBelow)\"\\s*:\\s*\"([^\"\\\\]+)\"" options:0 error:nil];
    NSMutableData *result = [original mutableCopy];
    for (NSTextCheckingResult *m in [re matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSRange value = [m rangeAtIndex:2];
        BOOL isOS = [[text substringWithRange:[m rangeAtIndex:1]] hasPrefix:@"OS"];
        NSString *version = isOS ? @"16.0" : @"1.0.0";
        if (version.length > value.length) version = @"0";
        NSString *padded = [[version stringByAppendingString:@"\""]
            stringByPaddingToLength:value.length + 1 withString:@" " startingAtIndex:0];
        [result replaceBytesInRange:NSMakeRange(value.location, value.length + 1)
                          withBytes:padded.UTF8String];
    }
    return result;
}

static NSArray<NSString *> *responsePaths(NSString *chaseDir) {
    NSString *dir = [chaseDir stringByAppendingPathComponent:kResponseDir];
    NSMutableArray *paths = [NSMutableArray array];
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil]) {
        NSString *path = [dir stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode)) [paths addObject:path];
    }
    return paths;
}

#pragma mark - Commands

static int cmdLock(void) {
    NSString *chaseDir = findChaseDataDir();
    NSString *config = [chaseDir stringByAppendingPathComponent:kConfigPath];
    if (!config || ![[NSFileManager defaultManager] fileExistsAtPath:config]) {
        fprintf(stderr, "chase17fix: %s\n", chaseDir ? "Chase has not saved its settings yet. Open it once first." : "Chase is not installed.");
        return kNotReady;
    }

    closeChase();
    if (!patchConfig(config)) return kFailed;
    printf("Locked %s\n", config.fileSystemRepresentation);

    int result = kOK;
    for (NSString *path in responsePaths(chaseDir)) {
        NSData *original = [NSData dataWithContentsOfFile:path];
        NSData *patched = original ? patchedResponse(original) : nil;
        if (!patched || (isLocked(path) && [patched isEqualToData:original])) continue;
        if (replaceAndLock(path, patched)) {
            printf("Locked cached response %s\n", path.fileSystemRepresentation);
        } else {
            result = kFailed;
        }
    }
    return result;
}

// Deletes the edited files rather than just unlocking them, so Chase downloads
// fresh ones instead of trusting our edits (and their long CacheDuration).
static int cmdUnlock(void) {
    NSString *chaseDir = findChaseDataDir();
    if (!chaseDir) {
        printf("Chase is not installed; nothing to undo.\n");
        return kOK;
    }
    closeChase();

    NSString *config = [chaseDir stringByAppendingPathComponent:kConfigPath];
    int result = kOK;
    for (NSString *path in [@[config] arrayByAddingObjectsFromArray:responsePaths(chaseDir)]) {
        // Only touch files we changed.
        if (!isLocked(path) && !([path isEqualToString:config] && isConfigPatched(path))) continue;
        if (!unlockFile(path)) {
            result = kFailed;
        } else if (unlink(path.fileSystemRepresentation) != 0) {
            reportErrno("unlink", path);
            result = kFailed;
        } else {
            printf("Removed %s\n", path.fileSystemRepresentation);
        }
    }
    return result;
}

static int cmdStatus(void) {
    NSString *chaseDir = findChaseDataDir();
    NSString *config = [chaseDir stringByAppendingPathComponent:kConfigPath];
    BOOL exists = config && [[NSFileManager defaultManager] fileExistsAtPath:config];
    BOOL patched = exists && isConfigPatched(config);
    BOOL locked = exists && isLocked(config);

    printf("Chase data: %s\n", chaseDir ? "found" : "not found");
    printf("Config:     %s\n", exists ? "found" : "not found (open Chase once)");
    printf("Patched:    %s\n", patched ? "yes" : "no");
    printf("Locked:     %s\n", locked ? "yes" : "no");
    if (patched && locked) return kOK;
    return exists ? kFailed : kNotReady;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        const char *cmd = argc == 2 ? argv[1] : "";
        if (strcmp(cmd, "lock") == 0) return cmdLock();
        if (strcmp(cmd, "unlock") == 0) return cmdUnlock();
        if (strcmp(cmd, "status") == 0) return cmdStatus();
        fprintf(stderr, "Usage: chase17fix <lock|unlock|status>\n");
        return kUsage;
    }
}
