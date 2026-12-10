// WindowServer bounds notifications; private API also used by Rift 0.8.11.
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef void (*Notify)(uint32_t, void *, size_t, void *, int);
enum { WindowClosed = 804, WindowMoved = 806, WindowResized = 807,
       WindowShown = 815, WindowHidden = 816 };
static int connection;
static int (*request)(int, const uint32_t *, int);
static int (*bounds)(int, uint32_t, CGRect *);
static int (*orderedIn)(int, uint32_t, uint8_t *);
static uint32_t watched[2];

static void publish(uint32_t id, bool gone) {
    if (!id || (id != watched[0] && id != watched[1])) return;
    CGRect frame;
    uint8_t visible;
    if (gone || orderedIn(connection, id, &visible) || !visible || bounds(connection, id, &frame)) {
        printf("gone %u\n", id);
    } else {
        printf("frame %u %.3f %.3f %.3f %.3f\n", id, frame.origin.x, frame.origin.y,
               frame.size.width, frame.size.height);
    }
}

static void notify(uint32_t type, void *data, size_t length, void *context, int owner) {
    if (!data || length < sizeof(uint32_t)) return;
    uint32_t id;
    memcpy(&id, data, sizeof(id));
    dispatch_async(dispatch_get_main_queue(), ^{
        publish(id, type == WindowClosed || type == WindowHidden);
    });
}

int main(void) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        void *sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
        if (!sky) { fprintf(stderr, "SkyLight unavailable: %s\n", dlerror()); return 1; }
        int (*mainConnection)(void) = dlsym(sky, "SLSMainConnectionID");
        int (*registerNotify)(int, Notify, uint32_t, void *) = dlsym(sky, "SLSRegisterConnectionNotifyProc");
        request = dlsym(sky, "SLSRequestNotificationsForWindows");
        bounds = dlsym(sky, "CGSGetWindowBounds");
        orderedIn = dlsym(sky, "SLSWindowIsOrderedIn");
        if (!mainConnection || !registerNotify || !request || !bounds || !orderedIn
            || !(connection = mainConnection())) {
            fputs("WindowServer notification API unavailable\n", stderr);
            return 1;
        }
        const uint32_t types[] = {WindowClosed, WindowMoved, WindowResized, WindowShown, WindowHidden};
        for (size_t i = 0; i < sizeof(types)/sizeof(*types); ++i) {
            if (registerNotify(connection, notify, types[i], NULL)) {
                fprintf(stderr, "Cannot register WindowServer notification %u\n", types[i]);
                return 1;
            }
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            char line[80];
            while (fgets(line, sizeof(line), stdin)) {
                uint32_t a, b;
                char extra;
                if (sscanf(line, "%u %u %c", &a, &b, &extra) != 2 || !strchr(line, '\n')) {
                    fputs("Invalid window subscription\n", stderr);
                    exit(1);
                }
                dispatch_sync(dispatch_get_main_queue(), ^{
                    uint32_t ids[2];
                    int count = 0;
                    if (a) ids[count++] = a;
                    if (b && b != a) ids[count++] = b;
                    if (request(connection, ids, count)) {
                        fputs("Cannot subscribe to WindowServer window bounds\n", stderr);
                        exit(1);
                    }
                    watched[0] = a;
                    watched[1] = b;
                    puts("watched");
                    publish(a, false);
                    if (b != a) publish(b, false);
                });
            }
            exit(ferror(stdin) ? 1 : 0);
        });
        puts("ready");
        [NSApp run];
    }
    return 1;
}
