// On-device shader translation. The game's shaders are never shipped: each stage is translated the first time the game
// hands it to nvnProgramSetShaders (shaders.c), in the background, into the shader cache (NXRT_SHADERS:
// msl/<hash>.<kind>.metal + spv/<hash>.<kind>.json, the layout gfx_cmd.m reads). Later runs find them there.
//   Maxwell code -> SPIR-V + JSON   Ryujinx's translator (runtime/xlat/Translate.cs, NativeAOT static library)
//   SPIR-V -> MSL                    SPIRV-Cross (runtime/xlat/xlat_msl.cpp)
//   MSL -> MSL for Metal's limits    runtime/xlat/MslFix.cs
// gfx_cmd.m shader_load waits for a stage still being translated (nx_xlat_wait). NXRT_XLAT=0: off.
#import <Foundation/Foundation.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "nxrt.h"

int nxsh_translate(const uint8_t *code, int code_len, const uint8_t *c1, int c1_len, const uint8_t *ctl, int ctl_len,
                   uint8_t **spv, int *spv_len, char **json, char **err);
int nxsh_fix_msl(const char *msl, int vertex, char **out, char **err);
void nxsh_free(void *p);
int nx_spirv_to_msl(const char *spv_path, const char *msl_path);

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_done = PTHREAD_COND_INITIALIZER;
static NSMutableSet<NSString *> *g_seen;      // every stage noted (translated, cached or queued)
static NSMutableSet<NSString *> *g_pending;   // queued or being translated
static uint64_t g_ok, g_failed, g_ns;
static NSMutableArray<void (^)(void)> *g_jobs;
static pthread_cond_t g_work = PTHREAD_COND_INITIALIZER;

static int xlat_on(void) {
    static int on = -1;
    if (on < 0) on = !(getenv("NXRT_XLAT") && !atoi(getenv("NXRT_XLAT")));
    return on;
}
static NSString *cache_root(void) { return @(getenv("NXRT_SHADERS") ? getenv("NXRT_SHADERS") : "shaders"); }

static int write_file(NSString *path, const void *p, size_t n) {
    return [[NSData dataWithBytesNoCopy:(void *)p length:n freeWhenDone:NO] writeToFile:path atomically:YES];
}

// One stage (copies of what the game set: the game's memory may change before this runs).
static void translate(NSString *name, NSData *code, NSData *c1, NSData *ctl) {
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NSString *root = cache_root(), *tmp = NSTemporaryDirectory();
    uint8_t *spv = NULL;
    int spv_len = 0;
    char *json = NULL, *msl_fixed = NULL, *err = NULL;
    const char *stage = "translate";
    NSString *spv_path = [tmp stringByAppendingPathComponent:[name stringByAppendingString:@".spv"]];
    NSString *msl_path = [tmp stringByAppendingPathComponent:[name stringByAppendingString:@".metal"]];
    BOOL first = g_ok + g_failed == 0;  // one worker owns both counters
    if (first) nx_log("xlat: entering NativeAOT for first shader %s", name.UTF8String);
    int ok = nxsh_translate(code.bytes, (int)code.length, c1.bytes, (int)c1.length, ctl.bytes, (int)ctl.length, &spv, &spv_len, &json, &err) == 0;
    if (first) nx_log("xlat: first NativeAOT translation returned (ok=%d)", ok);
    if (ok) {
        stage = "spirv-cross";
        static pthread_mutex_t sc_lock = PTHREAD_MUTEX_INITIALIZER;   // SPIRV-Cross's CLI code runs one at a time
        pthread_mutex_lock(&sc_lock);
        ok = write_file(spv_path, spv, spv_len) && nx_spirv_to_msl(spv_path.fileSystemRepresentation, msl_path.fileSystemRepresentation) == 0;
        pthread_mutex_unlock(&sc_lock);
    }
    NSString *msl = ok ? [NSString stringWithContentsOfFile:msl_path encoding:NSUTF8StringEncoding error:nil] : nil;
    if (ok && msl) {
        stage = "mslfix";
        ok = nxsh_fix_msl(msl.UTF8String, [name hasSuffix:@".vs"], &msl_fixed, &err) == 0;
    } else ok = 0;
    if (ok) {   // json first: gfx_cmd.m treats the .metal as the sign that both are there
        stage = "write";
        ok = write_file([NSString stringWithFormat:@"%@/spv/%@.json", root, name], json, strlen(json)) &&
             write_file([NSString stringWithFormat:@"%@/msl/%@.metal", root, name], msl_fixed, strlen(msl_fixed));
    }
    [NSFileManager.defaultManager removeItemAtPath:spv_path error:nil];
    [NSFileManager.defaultManager removeItemAtPath:msl_path error:nil];
    uint64_t ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0;
    if (!ok) nx_log("xlat: %s failed at %s: %s", name.UTF8String, stage, err ? err : "-");
    nxsh_free(spv), nxsh_free(json), nxsh_free(msl_fixed), nxsh_free(err);
    pthread_mutex_lock(&g_lock);
    ok ? g_ok++ : g_failed++;
    g_ns += ns;
    if ((g_ok + g_failed) % 100 == 0)
        nx_log("xlat: %llu shaders translated on this device, %llu failed (%.1f ms each)", (unsigned long long)g_ok,
               (unsigned long long)g_failed, g_ns / 1e6 / (g_ok + g_failed));
    [g_pending removeObject:name];
    pthread_cond_broadcast(&g_done);
    pthread_mutex_unlock(&g_lock);
}

// Keep NativeAOT entry on one long-lived thread with a known stack size.
// The old semaphore limited concurrent jobs, but dispatch could still attach
// a different thread to the runtime for each uncached shader.
static void *xlat_worker(void *unused) {
    pthread_setname_np("nx.xlat");
    pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
    nx_log("xlat: dedicated worker started, stack %zu bytes", pthread_get_stacksize_np(pthread_self()));
    for (;;) {
        @autoreleasepool {
            pthread_mutex_lock(&g_lock);
            while (!g_jobs.count) pthread_cond_wait(&g_work, &g_lock);
            void (^job)(void) = g_jobs.firstObject;
            [g_jobs removeObjectAtIndex:0];
            pthread_mutex_unlock(&g_lock);
            job();
        }
    }
}

// Called under g_lock. Only publish the queue after a successful launch.
static int start_worker(void) {
    if (g_jobs) return 1;
    pthread_attr_t attr;
    int err = pthread_attr_init(&attr);
    if (!err) {
        pthread_t thread;
        err = pthread_attr_setstacksize(&attr, 8 << 20);
        if (!err) err = pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
        if (!err) err = pthread_create(&thread, &attr, xlat_worker, NULL);
        pthread_attr_destroy(&attr);
    }
    if (err) {
        nx_log("xlat: worker startup failed (%d)", err);
        return 0;
    }
    g_jobs = [NSMutableArray array];
    return 1;
}

static BOOL cached_stage(NSString *name) {
    struct stat st;
    NSString *root = cache_root();
    return !stat([NSString stringWithFormat:@"%@/msl/%@.metal", root, name].fileSystemRepresentation, &st) && st.st_size > 0 &&
           !stat([NSString stringWithFormat:@"%@/spv/%@.json", root, name].fileSystemRepresentation, &st) && st.st_size > 0;
}

// Publish pending status before releasing the lock, including during the cache check.
void nx_xlat_note(uint64_t hash, const char *kind, const uint8_t *code, size_t n, const uint8_t *c1, size_t c1n,
                  const uint8_t *ctl, size_t ctln) {
    if (!xlat_on()) return;
    NSString *name = [NSString stringWithFormat:@"%016llx.%s", (unsigned long long)hash, kind];
    pthread_mutex_lock(&g_lock);
    if (!g_seen) {
        g_seen = [NSMutableSet set], g_pending = [NSMutableSet set];
        for (NSString *d in @[@"msl", @"spv"])
            [NSFileManager.defaultManager createDirectoryAtPath:[cache_root() stringByAppendingPathComponent:d]
                                    withIntermediateDirectories:YES attributes:nil error:nil];
    }
    if ([g_seen containsObject:name]) {
        pthread_mutex_unlock(&g_lock);
        return;
    }
    [g_seen addObject:name];
    [g_pending addObject:name];
    pthread_mutex_unlock(&g_lock);
    BOOL cached = cached_stage(name);
    void (^job)(void) = nil;
    if (!cached) {
        NSData *code_d = [NSData dataWithBytes:code length:n], *c1_d = c1 ? [NSData dataWithBytes:c1 length:c1n] : nil;
        NSData *ctl_d = ctl ? [NSData dataWithBytes:ctl length:ctln] : nil;
        job = ^{ translate(name, code_d, c1_d, ctl_d); };
    }
    pthread_mutex_lock(&g_lock);
    if (cached || !start_worker()) {
        if (!cached) [g_seen removeObject:name];
        [g_pending removeObject:name];
        pthread_cond_broadcast(&g_done);
    } else {
        [g_jobs addObject:job];
        pthread_cond_signal(&g_work);
    }
    pthread_mutex_unlock(&g_lock);
}

// gfx_cmd.m: the stage <name> ("<hash>.<kind>") has no translation on disk. Waits while it is being translated;
// returns 1 if it may be there now.
int nx_xlat_wait(const char *name) {
    if (!xlat_on()) return 0;
    NSString *n = @(name);
    pthread_mutex_lock(&g_lock);
    int was = [g_pending containsObject:n];
    while ([g_pending containsObject:n]) pthread_cond_wait(&g_done, &g_lock);
    pthread_mutex_unlock(&g_lock);
    return was;
}
