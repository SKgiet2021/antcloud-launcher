#pragma once

#import <AVFoundation/AVFoundation.h>
#include <cerrno>

namespace {

bool isDiskFull(NSError* error)
{
    for (NSError* e = error; e != nil; e = e.userInfo[NSUnderlyingErrorKey]) {
        if (([e.domain isEqualToString:AVFoundationErrorDomain] && e.code == AVErrorDiskFull) ||
                ([e.domain isEqualToString:NSCocoaErrorDomain] && e.code == NSFileWriteOutOfSpaceError) ||
                ([e.domain isEqualToString:NSPOSIXErrorDomain] && e.code == ENOSPC)) {
            return true;
        }
    }
    return false;
}

NSString* plainError(NSError* error)
{
    // System descriptions can include the full path to the recording.
    return isDiskFull(error) ? @"This Mac has run out of disk space." : @"The video could not be written.";
}

} // namespace
