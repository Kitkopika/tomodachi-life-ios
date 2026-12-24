// Save import (see save_import.h). Saves are plain files on every emulator (Mii.sav, Player.sav, Map.sav, Ugc/), so
// importing is finding that folder and copying it; a .zip is unpacked to a temporary folder first.
#import "save_import.h"
#include <zlib.h>
#include <stdio.h>
#include <errno.h>

#include "game_profile.h"
static const char *kGameId = NX_TITLE_ID;

static uint32_t le32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static uint16_t le16(const uint8_t *p) { return p[0] | p[1] << 8; }

// Unpacks a zip (stored / deflate, no zip64) into `dest`. Entries with .. or an absolute path are refused.
static NSString *unzip(NSString *zip, NSString *dest) {
    NSData *d = [NSData dataWithContentsOfFile:zip options:NSDataReadingMappedIfSafe error:nil];
    const uint8_t *b = d.bytes;
    size_t n = d.length;
    if (n < 22) return @"That zip file is empty or damaged.";
    size_t e = n - 22;
    for (size_t lim = MIN(n - 22, 65557); lim && le32(b + e) != 0x06054b50; lim--) e--;
    if (le32(b + e) != 0x06054b50) return @"That zip file is damaged.";
    unsigned count = le16(b + e + 10);
    size_t p = le32(b + e + 16);
    NSFileManager *fm = NSFileManager.defaultManager;
    unsigned long long total = 0;
    for (unsigned i = 0; i < count; i++) {
        if (p + 46 > n || le32(b + p) != 0x02014b50) return @"That zip file is damaged.";
        uint32_t crc = le32(b + p + 16);
        unsigned date = le16(b + p + 14), time = le16(b + p + 12);
        unsigned method = le16(b + p + 10);
        size_t csz = le32(b + p + 20), usz = le32(b + p + 24), nl = le16(b + p + 28), el = le16(b + p + 30), cl = le16(b + p + 32), lo = le32(b + p + 42);
        if (p + 46 + nl > n) return @"That zip file is damaged.";
        NSString *name = [[NSString alloc] initWithBytes:b + p + 46 length:nl encoding:NSUTF8StringEncoding];
        p += 46 + nl + el + cl;
        if (!name || [name hasSuffix:@"/"] || [name hasPrefix:@"__MACOSX/"] || [name.lastPathComponent isEqual:@".DS_Store"]) continue;
        if ([name hasPrefix:@"/"] || [name.pathComponents containsObject:@".."]) return @"That zip file has unsafe paths in it.";
        if (csz == 0xFFFFFFFF || usz == 0xFFFFFFFF) return @"That zip file is too large (zip64).";
        if ((total += usz) > (1ull << 30)) return @"That zip file is far larger than a save.";
        if (lo + 30 > n || le32(b + lo) != 0x04034b50) return @"That zip file is damaged.";
        size_t ds = lo + 30 + le16(b + lo + 26) + le16(b + lo + 28);
        if (ds + csz > n) return @"That zip file is damaged.";
        NSMutableData *out = [NSMutableData dataWithLength:usz];
        if (method == 0 && csz == usz) { if (usz) memcpy(out.mutableBytes, b + ds, usz); }
        else if (method == 8) {
            Bytef empty;
            z_stream z = {0};
            if (inflateInit2(&z, -15) != Z_OK) return @"Couldn't unpack the zip file.";
            z.next_in = (Bytef *)(b + ds), z.avail_in = (uInt)csz, z.next_out = usz ? out.mutableBytes : &empty, z.avail_out = usz ? (uInt)usz : 1;
            int r = inflate(&z, Z_FINISH);
            inflateEnd(&z);
            if (r != Z_STREAM_END || z.total_out != usz) return @"Couldn't unpack the zip file (damaged?).";
        } else return @"That zip file uses a compression this app can't read.";
        if (crc32(0, out.bytes, (uInt)usz) != crc) return @"Save ZIP failed its integrity check.";
        NSString *to = [dest stringByAppendingPathComponent:name];
        if ([fm fileExistsAtPath:to]) return @"The ZIP contains duplicate save entries.";
        [fm createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        if (![out writeToFile:to atomically:NO]) return @"Couldn't write the unpacked save.";
        if ([name.lastPathComponent isEqual:@"Mii.sav"]) {
            NSDateComponents *c = [NSDateComponents new];
            c.year = 1980 + (date >> 9); c.month = (date >> 5) & 15; c.day = date & 31;
            c.hour = time >> 11; c.minute = (time >> 5) & 63; c.second = (time & 31) * 2;
            NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
            NSDate *stamp = [calendar dateFromComponents:c] ?: [NSDate dateWithTimeIntervalSince1970:0];
            if (![fm setAttributes:@{NSFileModificationDate:stamp} ofItemAtPath:to error:nil])
                return @"Could not preserve save dates.";
        }
    }
    return nil;
}

// The folder with Mii.sav in it (newest wins: Ryujinx keeps a working copy "0" and a committed one "1").
static NSString *find_save(NSString *root, NSString **wrongGame) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *best = nil;
    NSDate *bestDate = nil;
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:root];
    for (NSString *rel in en) {
        if (![rel.lastPathComponent isEqual:@"Mii.sav"]) continue;
        NSDictionary *a = [fm attributesOfItemAtPath:[root stringByAppendingPathComponent:rel] error:nil];
        if ([a.fileType isEqual:NSFileTypeDirectory]) continue;
        NSString *dir = [root stringByAppendingPathComponent:rel.stringByDeletingLastPathComponent];
        // A save of another title (a 16 hex digit folder name other than this game's) isn't ours.
        BOOL other = NO;
        for (NSString *c in [root stringByAppendingPathComponent:rel].pathComponents) {
            if (c.length == 16 && [c hasPrefix:@"0100"] && [c rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789ABCDEFabcdef"] invertedSet]].location == NSNotFound
                && strcasecmp(c.UTF8String, kGameId)) other = YES;
        }
        if (other) { *wrongGame = dir; continue; }
        NSDate *m = a.fileModificationDate ?: NSDate.distantPast;
        if (!best || [m compare:bestDate] == NSOrderedDescending) best = dir, bestDate = m;
    }
    return best;
}

NSString *nx_save_import(NSString *source, NSString *slotDir, int *files) {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:source isDirectory:&isDir]) return @"That file or folder isn't there any more.";
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"nx-import-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    [fm createDirectoryAtPath:tmp withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *(^finish)(NSString *) = ^NSString *(NSString *msg) { [fm removeItemAtPath:tmp error:nil]; return msg; };
    NSString *root = source;
    if (!isDir) {
        if (![source.pathExtension.lowercaseString isEqual:@"zip"]) return finish(@"Choose a save folder, or a .zip of one.");
        NSString *why = unzip(source, tmp);
        if (why) return finish(why);
        root = tmp;
    }
    NSString *wrong = nil;
    NSString *dir = find_save(root, &wrong);
    if (!dir) return finish(wrong ? @"That is another game's save, not Tomodachi Life: Living the Dream's."
                                  : @"No Tomodachi Life save found there (a folder with Mii.sav, Player.sav and Map.sav).");
    // Both directories stay on one volume. The swap turns staging into the old island.
    NSString *save = [slotDir stringByAppendingPathComponent:@"save"];
    NSString *neu = [slotDir stringByAppendingPathComponent:
        [@"save-before-import-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSError *err = nil;
    NSURL *base = [NSURL fileURLWithPath:dir isDirectory:YES].URLByResolvingSymlinksInPath;
    if (![fm createDirectoryAtPath:slotDir withIntermediateDirectories:YES attributes:nil error:&err])
        return finish(err.localizedDescription);
    NSString *dst = [NSURL fileURLWithPath:slotDir].URLByResolvingSymlinksInPath.path;
    if ([dst isEqual:base.path] || [dst hasPrefix:[base.path stringByAppendingString:@"/"]])
        return finish(@"Choose a save folder outside the destination slot.");
    if (![fm createDirectoryAtPath:neu withIntermediateDirectories:NO attributes:nil error:&err])
        return finish(err.localizedDescription);
    NSString *(^fail)(NSString *) = ^NSString *(NSString *message) {
        [fm removeItemAtPath:neu error:nil];
        return finish(message);
    };
    int n = 0;
    // Foundation may spell the same temp directory /var or /private/var.
    // Build relative paths from individual entries instead of slicing absolute URLs.
    NSMutableArray<NSString *> *pending = [NSMutableArray arrayWithObject:@""];
    while (pending.count) {
        NSString *rel = pending.lastObject;
        [pending removeLastObject];
        NSString *folder = rel.length ? [base.path stringByAppendingPathComponent:rel] : base.path;
        NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:folder error:&err];
        if (!names) return fail(err.localizedDescription ?: @"Could not read the save folder.");
        for (NSString *name in names) {
            if ([name hasPrefix:@"."]) continue;
            if (!name.length || [name containsString:@"/"]) return fail(@"Unexpected save path.");
            NSString *child = rel.length ? [rel stringByAppendingPathComponent:name] : name;
            NSString *from = [folder stringByAppendingPathComponent:name];
            NSString *to = [neu stringByAppendingPathComponent:child];
            NSString *type = [fm attributesOfItemAtPath:from error:&err].fileType;
            if ([type isEqual:NSFileTypeDirectory]) {
                if (![fm createDirectoryAtPath:to withIntermediateDirectories:NO attributes:nil error:&err])
                    return fail(err.localizedDescription);
                [pending addObject:child];
            } else {
                if (![type isEqual:NSFileTypeRegular]) return fail(@"The save contains an unreadable file or link.");
                if (![fm copyItemAtPath:from toPath:to error:&err]) return fail(err.localizedDescription);
                n++;
            }
        }
    }
    for (NSString *name in @[@"Mii.sav", @"Player.sav", @"Map.sav"]) {
        NSDictionary *a = [fm attributesOfItemAtPath:[neu stringByAppendingPathComponent:name] error:nil];
        if (![a.fileType isEqual:NSFileTypeRegular] || !a.fileSize)
            return fail([NSString stringWithFormat:@"%@ is missing or empty in that save.", name]);
    }
    unsigned flags = [fm fileExistsAtPath:save] ? RENAME_SWAP : RENAME_EXCL;
    if (renamex_np(neu.fileSystemRepresentation, save.fileSystemRepresentation, flags) != 0) {
        NSError *failure = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return fail([NSString stringWithFormat:@"Could not install save. %@", failure.localizedDescription]);
    }
    [fm removeItemAtPath:[slotDir stringByAppendingPathComponent:@"snapshot.jpg"] error:nil];   // the card's picture of the old island
    if (files) *files = n;
    return finish(nil);
}
