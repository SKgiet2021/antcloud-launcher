#include "streaming/macwriteerror.h"
#include <cstdio>

int main()
{
    @autoreleasepool {
        NSError* denied = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError
            userInfo:@{NSLocalizedDescriptionKey: @"Could not write /Users/Example/Movies/private.mp4"}];
        NSError* full = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteOutOfSpaceError userInfo:nil];
        NSError* wrapped = [NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorUnknown
            userInfo:@{NSUnderlyingErrorKey: full}];

        int failures = 0;
        if ([plainError(denied) containsString:@"Example"] || isDiskFull(denied)) {
            std::fprintf(stderr, "Recording error revealed a private path or gave the wrong reason\n");
            failures++;
        }
        if (![plainError(wrapped) isEqualToString:@"This Mac has run out of disk space."]) {
            std::fprintf(stderr, "Recording missed the full disk\n");
            failures++;
        }
        if (!isDiskFull(wrapped)) {
            std::fprintf(stderr, "Replay missed the full disk\n");
            failures++;
        }
        return failures;
    }
}
