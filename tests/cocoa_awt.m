// Exercise the shared library with the JDK's own AppKit loop and delegate.
#define GL_SILENCE_DEPRECATION
#import <Cocoa/Cocoa.h>
#include <assert.h>
#include <jni.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>

#define GLFW_INCLUDE_NONE
#define GLFW_EXPOSE_NATIVE_COCOA
#include <GLFW/glfw3.h>
#include <GLFW/glfw3native.h>

static pthread_t owner;
static int errors, closes, keys, edits, resizes;

static void onError(int code, const char* description)
{
    assert(pthread_equal(pthread_self(), owner));
    if (code != GLFW_FEATURE_UNIMPLEMENTED)
        fprintf(stderr, "Unexpected GLFW error %x: %s\n", code, description);
    assert(code == GLFW_FEATURE_UNIMPLEMENTED);
    errors++;
}

static void onClose(GLFWwindow* window)
{
    assert(pthread_equal(pthread_self(), owner));
    assert(glfwWindowShouldClose(window));
    // Synchronous Cocoa operations from callbacks must not deadlock.
    glfwSetWindowTitle(window, "Closing");
    closes++;
}

static void onResize(GLFWwindow* window, int width, int height)
{
    assert(pthread_equal(pthread_self(), owner));
    if (width == 320 && height == 240)
        resizes++;
}

static void onKey(GLFWwindow* window, int key, int scancode, int action, int mods)
{
    assert(pthread_equal(pthread_self(), owner));
    assert(key == GLFW_KEY_A);
    assert(action == (keys == 0 ? GLFW_PRESS : GLFW_RELEASE));
    assert(glfwGetKey(window, key) == action);
    keys++;
}

static void onPreedit(GLFWwindow* window, int count, unsigned int* text,
                      int blocks, int* lengths, int focused, int caret)
{
    assert(pthread_equal(pthread_self(), owner));
    if (count)
    {
        assert(count == 1 && blocks == 1 && lengths[0] == 1 && caret == 1);
        assert(text[0] == (edits == 0 ? 'a' : 'b'));
        edits++;
    }
}

// Synthetic AppKit mouse events have zero deltas.  Supply both representations
// so stale relative motion is observable even with a hidden, unfocused window.
@interface TestMotion : NSObject
@end

@implementation TestMotion
- (CGFloat)deltaX { return 17; }
- (CGFloat)deltaY { return -9; }
- (NSPoint)locationInWindow { return NSMakePoint(23, 42); }
@end

static int moves;

static void onMove(GLFWwindow* window, double x, double y)
{
    assert(pthread_equal(pthread_self(), owner));
    moves++;
}

static void switchCursorMode(GLFWwindow* window)
{
    const int mode = glfwGetInputMode(window, GLFW_CURSOR);
    glfwSetInputMode(window, GLFW_CURSOR, mode == GLFW_CURSOR_DISABLED
                     ? GLFW_CURSOR_NORMAL : GLFW_CURSOR_DISABLED);
    glfwSetWindowShouldClose(window, GLFW_FALSE);
}

static void postMotion(GLFWwindow* window, int changeMode)
{
    dispatch_sync(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            if (changeMode)
                [glfwGetCocoaWindow(window) performClose:nil];

            TestMotion* event = [[TestMotion alloc] init];
            [glfwGetCocoaView(window) mouseMoved:(NSEvent*) event];
            [event release];
        }
    });
}

static void checkCursorModes(GLFWwindow* window)
{
    moves = 0;
    glfwSetCursorPosCallback(window, onMove);
    glfwSetWindowCloseCallback(window, switchCursorMode);

    // Each close callback changes the mode ahead of a queued mouse move.
    postMotion(window, 1);
    glfwPollEvents();
    assert(glfwGetInputMode(window, GLFW_CURSOR) == GLFW_CURSOR_DISABLED);
    assert(moves == 0);

    postMotion(window, 0);
    glfwPollEvents();
    assert(moves == 1);

    postMotion(window, 1);
    glfwPollEvents();
    assert(glfwGetInputMode(window, GLFW_CURSOR) == GLFW_CURSOR_NORMAL);
    assert(moves == 1);

    // A round trip also invalidates the old coordinate system.
    postMotion(window, 0);
    switchCursorMode(window);
    switchCursorMode(window);
    glfwPollEvents();
    assert(moves == 1);

    postMotion(window, 0);
    glfwPollEvents();
    assert(moves == 2);
    glfwSetCursorPosCallback(window, NULL);
    glfwSetWindowCloseCallback(window, NULL);
}

// A virtual display can support AppKit windows without accelerated OpenGL.
// Probe NSGL directly so a GLFW regression cannot be mistaken for a missing GPU.
static BOOL hasAcceleratedOpenGL(void)
{
    const NSOpenGLPixelFormatAttribute attributes[] =
    {
        NSOpenGLPFAAccelerated, NSOpenGLPFADoubleBuffer, 0
    };
    NSOpenGLPixelFormat* format = [[NSOpenGLPixelFormat alloc] initWithAttributes:attributes];
    if (!format)
        return NO;

    [format release];
    return YES;
}

static void checkWindow(BOOL useOpenGL)
{
    int width, height;
    float xscale, yscale;
    GLFWmonitor* monitor = glfwGetPrimaryMonitor();
    assert(monitor);
    glfwGetMonitorWorkarea(monitor, NULL, NULL, &width, &height);
    assert(width > 0 && height > 0);
    glfwGetMonitorContentScale(monitor, &xscale, &yscale);
    assert(xscale > 0 && yscale > 0);
    glfwJoystickPresent(GLFW_JOYSTICK_1);

    glfwWindowHint(GLFW_VISIBLE, GLFW_FALSE);
    glfwWindowHint(GLFW_CLIENT_API, useOpenGL ? GLFW_OPENGL_API : GLFW_NO_API);
    GLFWwindow* window = glfwCreateWindow(160, 120, "GLFW AWT", NULL, NULL);
    assert(window);
    if (useOpenGL)
    {
        glfwMakeContextCurrent(window);
        glfwSwapInterval(0);
        glfwSwapBuffers(window);
        assert(glfwGetCurrentContext() == window);
    }
    glfwSetWindowAspectRatio(window, 4, 3);
    glfwSetWindowSizeCallback(window, onResize);
    glfwSetWindowSize(window, 320, 240);
    glfwGetWindowSize(window, &width, &height);
    assert(width == 320 && height == 240);
    glfwGetFramebufferSize(window, &width, &height);
    assert(width >= 320 && height >= 240);
    assert(!glfwGetWindowAttrib(window, GLFW_VISIBLE));

    GLFWcursor* cursor = glfwCreateStandardCursor(GLFW_CROSSHAIR_CURSOR);
    assert(cursor);
    glfwSetCursor(window, cursor);
    glfwDestroyCursor(cursor);
    glfwSetInputMode(window, GLFW_CURSOR, GLFW_CURSOR_CAPTURED);
    assert(errors == 1 && glfwGetError(NULL) == GLFW_FEATURE_UNIMPLEMENTED);
    assert(glfwGetError(NULL) == GLFW_NO_ERROR);
    glfwSetInputMode(window, GLFW_CURSOR, GLFW_CURSOR_NORMAL);
    glfwSetTextInputFocus(window, GLFW_FALSE);
    glfwSetPreeditCursorRectangle(window, 4, 5, 1, 12);
    glfwGetInputMode(window, GLFW_IME);
    glfwPollEvents();
    assert(resizes > 0);
    checkCursorModes(window);

    glfwWindowHint(GLFW_CLIENT_API, GLFW_NO_API);
    GLFWwindow* other = glfwCreateWindow(160, 120, "Discard me", NULL, NULL);
    assert(other);
    glfwSetWindowCloseCallback(other, onClose);
    glfwSetWindowCloseCallback(window, onClose);
    glfwSetKeyCallback(window, onKey);
    glfwSetPreeditCallback(window, onPreedit);
    dispatch_sync(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            NSWindow* nswindow = glfwGetCocoaWindow(window);
            NSView<NSTextInputClient>* view = glfwGetCocoaView(window);
            NSEvent* key = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                            location:NSZeroPoint
                                       modifierFlags:0 timestamp:0
                                        windowNumber:[nswindow windowNumber]
                                             context:nil characters:@"a"
                         charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:0];
            [view keyDown:key];
            [view keyUp:[NSEvent keyEventWithType:NSEventTypeKeyUp
                                          location:NSZeroPoint
                                     modifierFlags:0 timestamp:0
                                      windowNumber:[nswindow windowNumber]
                                           context:nil characters:@"a"
                       charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:0]];
            for (NSString* text in @[@"a", @"b"])
            {
                [view setMarkedText:text
                      selectedRange:NSMakeRange(0, 1)
                   replacementRange:NSMakeRange(NSNotFound, 0)];
            }
            [view unmarkText];
            [glfwGetCocoaWindow(other) performClose:nil];
            [nswindow performClose:nil];
        }
    });
    assert(!glfwWindowShouldClose(window) && !closes && !keys && !edits);
    glfwDestroyWindow(other);
    glfwWaitEvents();
    assert(closes == 1 && keys == 2 && edits == 2);
    assert(glfwGetCurrentContext() == (useOpenGL ? window : NULL));
    glfwDestroyWindow(window);
    glfwPollEvents();
    assert(glfwGetCurrentContext() == NULL && closes == 1);
}

JNIEXPORT void JNICALL Java_CocoaAWT_test(JNIEnv* env, jclass clazz)
{
    @autoreleasepool {
        alarm(45);
        owner = pthread_self();
        __block id delegate;
        __block BOOL useOpenGL;
        dispatch_sync(dispatch_get_main_queue(), ^{
            delegate = [[NSApp delegate] retain];
            useOpenGL = hasAcceleratedOpenGL();
        });
        if (!useOpenGL)
            puts("No accelerated NSGL pixel format, running AWT tests without OpenGL");

        glfwSetErrorCallback(onError);
        for (int i = 0; i < 2; i++)
        {
            closes = keys = edits = resizes = errors = 0;
            assert(glfwInit());
            dispatch_sync(dispatch_get_main_queue(), ^{
                assert([NSApp delegate] == delegate);
            });

            checkWindow(useOpenGL);
            glfwPostEmptyEvent();
            glfwWaitEvents();
            // Ignore unrelated system notifications while checking the timeout.
            double start;
            int attempts = 0;
            do
            {
                assert(++attempts <= 10);
                start = glfwGetTime();
                glfwWaitEventsTimeout(0.05);
            } while (glfwGetTime() - start < 0.03);

            // Waiting must leave AppKit free to run and post the wakeup.
            __block atomic_bool posted = false;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                atomic_store(&posted, true);
                glfwPostEmptyEvent();
            });
            do
                glfwWaitEvents();
            while (!atomic_load(&posted));

            // Make sure the post has returned before terminating GLFW.
            dispatch_sync(dispatch_get_main_queue(), ^{});
            glfwTerminate();
            dispatch_sync(dispatch_get_main_queue(), ^{
                assert([NSApp delegate] == delegate);
            });
        }
        dispatch_sync(dispatch_get_main_queue(), ^{ [delegate release]; });
        glfwSetErrorCallback(NULL);
        alarm(0);
    }
}
