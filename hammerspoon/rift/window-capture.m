// Card-sized window previews via ScreenCaptureKit. Captures and resampling run
// here, off Hammerspoon's main thread, so picker input never waits on them.
//
// Input lines:  <min width> <height> <backing scale> [window id ...]
//   Previews cover a card that is <height> points tall and at least <min width>
//   wide, matching the window's aspect ratio otherwise.
//   Each line replaces the queue of windows not yet being captured; an empty id
//   list clears it. Every line is acknowledged with "ack".
// Output lines: "ready", "ack", "done <id> <png path>", "failed <id>".
//   The reader owns (and removes) each reported PNG.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const NSUInteger maxInFlight = 4;
// All state below is confined to the main queue.
static NSMutableOrderedSet<NSNumber *> *pending;
static NSMutableSet<NSNumber *> *inFlight;
static NSDictionary<NSNumber *, SCWindow *> *windows;
static uint64_t requested, listed;
static BOOL listing;
static double minWidth, height, backingScale;
static NSString *directory;
static uint64_t written;

static void cleanupAndExit(int code) {
    if (directory) [NSFileManager.defaultManager removeItemAtPath:directory error:nil];
    exit(code);
}

static NSString *writePNG(CGImageRef image, NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL(
        (__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    if (!destination) return nil;
    CGImageDestinationAddImage(destination, image, NULL);
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    return ok ? path : nil;
}

static void pump(void);

static void capture(NSNumber *key, SCWindow *window) {
    CGSize size = window.frame.size;
    if (size.width < 1 || size.height < 1) {
        printf("failed %u\n", key.unsignedIntValue);
        return;
    }
    // Cover the window's card (never upscale) at the display's pixel density.
    double scale = fmin(1, fmax(minWidth / size.width, height / size.height)) * backingScale;
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    config.width = (size_t)fmax(1, ceil(size.width * scale));
    config.height = (size_t)fmax(1, ceil(size.height * scale));
    config.showsCursor = NO;
    config.ignoreShadowsSingleWindow = YES;
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:window];
    NSString *path = [directory stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%u-%llu.png", key.unsignedIntValue, ++written]];
    [inFlight addObject:key];
    [SCScreenshotManager captureImageWithFilter:filter configuration:config
        completionHandler:^(CGImageRef image, __unused NSError *error) {
            NSString *result = image ? writePNG(image, path) : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                [inFlight removeObject:key];
                if (result) printf("done %u %s\n", key.unsignedIntValue, result.fileSystemRepresentation);
                else printf("failed %u\n", key.unsignedIntValue);
                pump();
            });
        }];
}

static void list(void) {
    if (listing) return;
    listing = YES;
    uint64_t generation = requested;
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:NO
        completionHandler:^(SCShareableContent *content, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                listing = NO;
                if (!content) {
                    fprintf(stderr, "Cannot list windows: %s\n", error.localizedDescription.UTF8String);
                    for (NSNumber *key in pending) printf("failed %u\n", key.unsignedIntValue);
                    [pending removeAllObjects];
                    return;
                }
                NSMutableDictionary *byId = [NSMutableDictionary dictionary];
                for (SCWindow *window in content.windows) byId[@(window.windowID)] = window;
                windows = byId;
                listed = generation;
                pump();
            });
        }];
}

static void pump(void) {
    // Windows open, close, and resize between picker invocations. Capture only
    // against a listing taken after the current request arrived.
    if (listed != requested) { list(); return; }
    while (inFlight.count < maxInFlight && pending.count) {
        NSNumber *key = pending.firstObject;
        [pending removeObjectAtIndex:0];
        SCWindow *window = windows[key];
        if (window) capture(key, window);
        else printf("failed %u\n", key.unsignedIntValue);
    }
}

static void handle(char *line) {
    char *cursor = line, *end;
    double values[3];
    for (int i = 0; i < 3; ++i) {
        values[i] = strtod(cursor, &end);
        if (end == cursor || !(values[i] >= 0)) {
            fputs("Invalid capture request\n", stderr);
            cleanupAndExit(1);
        }
        cursor = end;
    }
    NSMutableOrderedSet<NSNumber *> *ids = [NSMutableOrderedSet orderedSet];
    while (true) {
        while (*cursor == ' ') ++cursor;
        if (*cursor == '\n' || *cursor == '\0') break;
        unsigned long id = strtoul(cursor, &end, 10);
        if (end == cursor || id == 0 || id > UINT32_MAX) {
            fputs("Invalid capture request\n", stderr);
            cleanupAndExit(1);
        }
        [ids addObject:@((uint32_t)id)];
        cursor = end;
    }
    minWidth = values[0];
    height = values[1];
    backingScale = values[2];
    [ids minusSet:inFlight]; // Their results are already on the way.
    pending = ids;
    puts("ack");
    if (pending.count) {
        ++requested;
        pump();
    }
}

int main(void) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        char *template = strdup([NSTemporaryDirectory() stringByAppendingPathComponent:@"rift-capture.XXXXXX"]
            .fileSystemRepresentation);
        if (!mkdtemp(template)) { perror("mkdtemp"); return 1; }
        directory = [NSFileManager.defaultManager stringWithFileSystemRepresentation:template
                                                                              length:strlen(template)];
        free(template);
        pending = [NSMutableOrderedSet orderedSet];
        inFlight = [NSMutableSet set];
        signal(SIGTERM, SIG_IGN);
        dispatch_source_t terminate = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0,
                                                             dispatch_get_main_queue());
        dispatch_source_set_event_handler(terminate, ^{ cleanupAndExit(0); });
        dispatch_resume(terminate);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            char *line = NULL;
            size_t capacity = 0;
            while (getline(&line, &capacity, stdin) > 0) {
                dispatch_sync(dispatch_get_main_queue(), ^{ handle(line); });
            }
            int failed = ferror(stdin);
            dispatch_async(dispatch_get_main_queue(), ^{ cleanupAndExit(failed ? 1 : 0); });
        });
        puts("ready");
        [NSApp run];
    }
    return 1;
}
