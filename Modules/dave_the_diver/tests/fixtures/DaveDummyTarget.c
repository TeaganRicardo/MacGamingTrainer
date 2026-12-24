#include <CoreFoundation/CoreFoundation.h>
static void noop(CFRunLoopTimerRef t, void *info) { (void)t; (void)info; }
int main(void) {
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 3600, 3600, 0, 0, noop, NULL);
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
    CFRunLoopRun();
    return 0;
}
