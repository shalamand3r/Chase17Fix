#import <Foundation/Foundation.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *findChaseDataDir(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *appsRoot = @"/var/mobile/Containers/Data/Application";
    NSArray<NSString *> *dirs = [fm contentsOfDirectoryAtPath:appsRoot error:nil];
    for (NSString *entry in dirs) {
        NSString *metaPath = [[appsRoot stringByAppendingPathComponent:entry]
            stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:metaPath];
        if ([[plist objectForKey:@"MCMMetadataIdentifier"] isEqualToString:@"com.chase"]) {
            return [appsRoot stringByAppendingPathComponent:entry];
        }
    }
    return nil;
}

static void unlockFile(NSString *path, uid_t uid, gid_t gid) {
    const char *cpath = [path fileSystemRepresentation];
    chflags(cpath, 0);
    chmod(cpath, 0644);
    if (uid != (uid_t)-1) {
        chown(cpath, uid, gid);
    }
}

static void lockFile(NSString *path, uid_t uid, gid_t gid) {
    const char *cpath = [path fileSystemRepresentation];
    if (uid != (uid_t)-1) {
        chown(cpath, uid, gid);
    }
    chmod(cpath, 0444);
    chflags(cpath, UF_IMMUTABLE);
}

static int cmdLock(void) {
    NSString *chaseDir = findChaseDataDir();
    if (!chaseDir) {
        fprintf(stderr, "chase17fix: com.chase data container not found. Install Chase and open it once first.\n");
        return 1;
    }

    struct passwd *pw = getpwnam("mobile");
    uid_t uid = pw ? pw->pw_uid : (uid_t)-1;
    gid_t gid = pw ? pw->pw_gid : (gid_t)-1;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *mcPath = [chaseDir stringByAppendingPathComponent:@"Library/Caches/MON/mobileConfig_Chase_Prod.json"];
    if (![fm fileExistsAtPath:mcPath]) {
        fprintf(stderr, "chase17fix: %s not found. Open Chase once so it creates its config cache, then run `chase17fix lock`.\n",
                [mcPath fileSystemRepresentation]);
        return 1;
    }

    unlockFile(mcPath, uid, gid);

    NSError *err = nil;
    NSData *raw = [NSData dataWithContentsOfFile:mcPath options:0 error:&err];
    if (!raw) {
        fprintf(stderr, "chase17fix: failed to read mobileConfig_Chase_Prod.json: %s\n",
                err.localizedDescription.UTF8String);
        return 1;
    }

    NSMutableDictionary *outer = [NSJSONSerialization JSONObjectWithData:raw
                                                                options:NSJSONReadingMutableContainers
                                                                  error:&err];
    if (![outer isKindOfClass:[NSMutableDictionary class]] || ![outer[@"dict"] isKindOfClass:[NSString class]]) {
        fprintf(stderr, "chase17fix: unexpected format in mobileConfig_Chase_Prod.json\n");
        return 1;
    }

    NSData *decoded = [[NSData alloc] initWithBase64EncodedString:outer[@"dict"] options:0];
    if (!decoded) {
        fprintf(stderr, "chase17fix: failed to base64-decode mobileConfig dict\n");
        return 1;
    }

    NSMutableDictionary *inner = [NSJSONSerialization JSONObjectWithData:decoded
                                                                options:NSJSONReadingMutableContainers
                                                                  error:&err];
    if (![inner isKindOfClass:[NSMutableDictionary class]]) {
        fprintf(stderr, "chase17fix: failed to parse decoded mobileConfig JSON\n");
        return 1;
    }

    inner[@"CacheDuration"] = @(52560000);
    NSMutableDictionary *data = inner[@"Data"];
    if (![data isKindOfClass:[NSMutableDictionary class]]) {
        data = [NSMutableDictionary dictionary];
        inner[@"Data"] = data;
    }
    NSMutableDictionary *uc = data[@"updateCheck"];
    if (![uc isKindOfClass:[NSMutableDictionary class]]) {
        uc = [NSMutableDictionary dictionary];
        data[@"updateCheck"] = uc;
    }
    uc[@"BlockOSVersionsBelow"] = @"16.0";
    uc[@"NagOSVersionsBelow"] = @"16.0";
    uc[@"BlockVersionsAtOrBelow"] = @"1.0.0";
    uc[@"NagVersionsAtOrBelow"] = @"1.0.0";
    uc[@"DoNotBlockVersions"] = @[@"4.750", @"4.750.49644"];
    uc[@"DoNotNagVersions"] = @[@"4.750", @"4.750.49644"];

    NSData *reencodedJson = [NSJSONSerialization dataWithJSONObject:inner options:0 error:&err];
    if (!reencodedJson) {
        fprintf(stderr, "chase17fix: failed to serialize inner JSON: %s\n", err.localizedDescription.UTF8String);
        return 1;
    }
    outer[@"dict"] = [reencodedJson base64EncodedStringWithOptions:0];

    NSData *outData = [NSJSONSerialization dataWithJSONObject:outer options:0 error:&err];
    if (!outData || ![outData writeToFile:mcPath options:NSDataWritingAtomic error:&err]) {
        fprintf(stderr, "chase17fix: failed to write %s: %s\n",
                [mcPath fileSystemRepresentation], err.localizedDescription.UTF8String);
        return 1;
    }

    lockFile(mcPath, uid, gid);
    printf("Locked %s (BlockOSVersionsBelow=16.0, UF_IMMUTABLE)\n", [mcPath fileSystemRepresentation]);

    NSString *fsDir = [chaseDir stringByAppendingPathComponent:@"Library/Caches/JPMobileNetworkPersistentCache/fsCachedData"];
    NSArray<NSString *> *cached = [fm contentsOfDirectoryAtPath:fsDir error:nil];
    for (NSString *name in cached) {
        NSString *fp = [fsDir stringByAppendingPathComponent:name];
        NSDictionary *attrs = [fm attributesOfItemAtPath:fp error:nil];
        if (![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;

        NSData *cdata = [NSData dataWithContentsOfFile:fp];
        if (!cdata) continue;
        NSData *needle = [@"BlockOSVersionsBelow" dataUsingEncoding:NSUTF8StringEncoding];
        if ([cdata rangeOfData:needle options:0 range:NSMakeRange(0, cdata.length)].location == NSNotFound) continue;

        unlockFile(fp, uid, gid);
        NSMutableData *mdata = [cdata mutableCopy];
        NSData *oldOS = [@"\"17.4\"" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *newOS = [@"\"16.0\"" dataUsingEncoding:NSUTF8StringEncoding];
        NSRange r = NSMakeRange(0, mdata.length);
        while (YES) {
            NSRange found = [mdata rangeOfData:oldOS options:0 range:r];
            if (found.location == NSNotFound) break;
            [mdata replaceBytesInRange:found withBytes:newOS.bytes length:newOS.length];
            NSUInteger next = found.location + newOS.length;
            r = NSMakeRange(next, mdata.length - next);
        }
        NSData *oldVer = [@"\"4.784.99999\"" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *newVer = [@"\"1.000.00000\"" dataUsingEncoding:NSUTF8StringEncoding];
        r = NSMakeRange(0, mdata.length);
        while (YES) {
            NSRange found = [mdata rangeOfData:oldVer options:0 range:r];
            if (found.location == NSNotFound) break;
            [mdata replaceBytesInRange:found withBytes:newVer.bytes length:newVer.length];
            NSUInteger next = found.location + newVer.length;
            r = NSMakeRange(next, mdata.length - next);
        }
        [mdata writeToFile:fp options:NSDataWritingAtomic error:nil];
        lockFile(fp, uid, gid);
        printf("Locked cached URL response %s (UF_IMMUTABLE)\n", [fp fileSystemRepresentation]);
    }

    return 0;
}

static int cmdUnlock(void) {
    NSString *chaseDir = findChaseDataDir();
    if (!chaseDir) {
        fprintf(stderr, "chase17fix: com.chase data container not found.\n");
        return 0;
    }

    struct passwd *pw = getpwnam("mobile");
    uid_t uid = pw ? pw->pw_uid : (uid_t)-1;
    gid_t gid = pw ? pw->pw_gid : (gid_t)-1;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *mcPath = [chaseDir stringByAppendingPathComponent:@"Library/Caches/MON/mobileConfig_Chase_Prod.json"];
    if ([fm fileExistsAtPath:mcPath]) {
        unlockFile(mcPath, uid, gid);
        printf("Unlocked %s\n", [mcPath fileSystemRepresentation]);
    }

    NSString *fsDir = [chaseDir stringByAppendingPathComponent:@"Library/Caches/JPMobileNetworkPersistentCache/fsCachedData"];
    NSArray<NSString *> *cached = [fm contentsOfDirectoryAtPath:fsDir error:nil];
    for (NSString *name in cached) {
        NSString *fp = [fsDir stringByAppendingPathComponent:name];
        struct stat st;
        if (stat([fp fileSystemRepresentation], &st) == 0 && (st.st_flags & UF_IMMUTABLE)) {
            unlockFile(fp, uid, gid);
            printf("Unlocked %s\n", [fp fileSystemRepresentation]);
        }
    }
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "Usage: chase17fix <lock|unlock>\n");
            return 2;
        }
        if (strcmp(argv[1], "lock") == 0) {
            return cmdLock();
        }
        if (strcmp(argv[1], "unlock") == 0) {
            return cmdUnlock();
        }
        fprintf(stderr, "Unknown command: %s\nUsage: chase17fix <lock|unlock>\n", argv[1]);
        return 2;
    }
}
