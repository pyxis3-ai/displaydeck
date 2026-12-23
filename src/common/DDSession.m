#import "DDSession.h"
#import <Carbon/Carbon.h>

static BOOL sendToLoginWindow(AEEventID eventID, NSError **error) {
    NSAppleEventDescriptor *event = [NSAppleEventDescriptor
        appleEventWithEventClass:kCoreEventClass eventID:eventID
                targetDescriptor:[NSAppleEventDescriptor descriptorWithBundleIdentifier:@"com.apple.loginwindow"]
                        returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
    return [event sendEventWithOptions:NSAppleEventSendNoReply timeout:kAEDefaultTimeout error:error] != nil;
}

BOOL DDLogOut(NSError **error) {
    return sendToLoginWindow(kAEReallyLogOut, error);
}

BOOL DDRestart(NSError **error) {
    return sendToLoginWindow(kAERestart, error);
}
