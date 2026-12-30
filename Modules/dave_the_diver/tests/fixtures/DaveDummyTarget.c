#include <CoreFoundation/CoreFoundation.h>
#include <unistd.h>
static void noop(CFRunLoopTimerRef t, void *info) { (void)t; (void)info; }
int main(void) {
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 3600, 3600, 0, 0, noop, NULL);
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
    const char *gate = getenv("MGT_DAVE_FIXTURE_QUEUE");
    for (int i = 0; gate && i < 2000 && access(gate, F_OK) == 0; ++i) usleep(10000);
    CFRunLoopRun();
    return 0;
}
