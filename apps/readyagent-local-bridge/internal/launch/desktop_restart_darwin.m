#import <AppKit/AppKit.h>

// A child CLI or an Electron helper can outlive the main application. Only
// address the exact registered application instance selected by the detector.
int ra_desktop_instance(const char *bundle, double *started, int expected) {
  @autoreleasepool {
    NSString *path = [[NSString stringWithUTF8String:bundle] stringByResolvingSymlinksInPath];
    NSString *identifier = [NSBundle bundleWithPath:path].bundleIdentifier;
    if (!identifier.length) return -1;
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:identifier]) {
      if (app.terminated || ![app.bundleURL.path.stringByResolvingSymlinksInPath isEqualToString:path]) continue;
      double launch = app.launchDate.timeIntervalSince1970;
      if (launch <= 0 || app.processIdentifier <= 0) return -1;
      if (!expected) {
        *started = launch;
        return app.processIdentifier;
      }
      if (expected != app.processIdentifier || *started != launch) return -1;
      return [app terminate] ? expected : -1;
    }
    return 0;
  }
}
