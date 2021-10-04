//========================================================================
// GLFW 3.5 Cocoa - www.glfw.org
//------------------------------------------------------------------------
// Copyright (c) 2009-2019 Camilla Löwy <elmindreda@glfw.org>
//
// This software is provided 'as-is', without any express or implied
// warranty. In no event will the authors be held liable for any damages
// arising from the use of this software.
//
// Permission is granted to anyone to use this software for any purpose,
// including commercial applications, and to alter it and redistribute it
// freely, subject to the following restrictions:
//
// 1. The origin of this software must not be misrepresented; you must not
//    claim that you wrote the original software. If you use this software
//    in a product, an acknowledgment in the product documentation would
//    be appreciated but is not required.
//
// 2. Altered source versions must be plainly marked as such, and must not
//    be misrepresented as being the original software.
//
// 3. This notice may not be removed or altered from any source
//    distribution.
//
//========================================================================

#include "internal.h"

#if defined(_GLFW_COCOA)

#include <Block.h>
#include <stdlib.h>
#include <string.h>

// A synchronous call must report errors through the caller's error slot
// and callback, even during initialization before the GLFW TLS exists.
static __thread _GLFWerror* dispatchError;

GLFWbool _glfwCaptureErrorCocoa(int code, const char* description)
{
    if (dispatchError)
    {
        _GLFWerror* error = dispatchError;
        if (error->code)
        {
            // Keep the first error allocation-free, even for out-of-memory.
            error->next = calloc(1, sizeof(_GLFWerror));
            if (error->next)
                dispatchError = error = error->next;
        }

        error->code = code;
        strcpy(error->description, description);
        return GLFW_TRUE;
    }

    if (_glfw.ns.eventCondition && [NSThread isMainThread])
    {
        _GLFWerror error = { 0 };
        strcpy(error.description, description);
        _glfwPostEventCocoa(NULL, ^{ _glfwInputError(code, "%s", error.description); });
        return GLFW_TRUE;
    }

    return GLFW_FALSE;
}

void _glfwDispatchCocoa(void (^operation)(void))
{
    if ([NSThread isMainThread])
    {
        operation();
        return;
    }

    __block _GLFWerror first = { 0 };
    dispatch_sync(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            _GLFWerror* previous = dispatchError;
            dispatchError = &first;
            operation();
            dispatchError = previous;
        }
    });

    if (first.code)
    {
        _GLFWerror* error = &first;
        while (error)
        {
            _GLFWerror* next = error->next;
            _glfwInputError(error->code, "%s", error->description);
            if (error != &first)
                free(error);
            error = next;
        }
    }
}

// AppKit produces events.  Only the GLFW owner thread touches callback
// pointers and updates GLFW's input state.  Never hold the condition lock
// while calling application code, which may synchronously call AppKit.
typedef struct _GLFWcocoaEvent
{
    struct _GLFWcocoaEvent* next;
    _GLFWwindow*            window;
    void                    (^deliver)(void);
} _GLFWcocoaEvent;

static _GLFWcocoaEvent* head;
static _GLFWcocoaEvent** tail = &head;
static GLFWbool wake;
static GLFWbool allocationFailed;

void _glfwPostEventCocoa(_GLFWwindow* window, void (^event)(void))
{
    NSCondition* condition = _glfw.ns.eventCondition;
    if (!condition)
    {
        event();
        return;
    }

    // Using _glfw_calloc here would try to queue another event on failure.
    _GLFWcocoaEvent* entry = _glfw.allocator.allocate(sizeof(_GLFWcocoaEvent),
                                                     _glfw.allocator.user);
    if (!entry)
    {
        [condition lock];
        allocationFailed = GLFW_TRUE;
        [condition signal];
        [condition unlock];
        return;
    }

    entry->next = NULL;
    entry->window = window;
    entry->deliver = Block_copy(event);

    [condition lock];
    *tail = entry;
    tail = &entry->next;
    [condition signal];
    [condition unlock];
}

void _glfwWakeCocoa(void)
{
    NSCondition* condition = _glfw.ns.eventCondition;
    [condition lock];
    wake = GLFW_TRUE;
    [condition signal];
    [condition unlock];
}

static void processBatch(_GLFWcocoaEvent* events, GLFWbool deliver)
{
    while (events)
    {
        _GLFWcocoaEvent* entry = events;
        events = entry->next;
        if (deliver)
            entry->deliver();
        Block_release(entry->deliver);
        _glfw_free(entry);
    }
}

// Called on the main thread after detaching the corresponding event sources.
// Pass NULL at termination to discard global events and pending wakeups.
void _glfwDiscardEventsCocoa(_GLFWwindow* window)
{
    NSCondition* condition = _glfw.ns.eventCondition;
    [condition lock];
    _GLFWcocoaEvent* discarded = NULL;
    _GLFWcocoaEvent** link = &head;
    while (*link)
    {
        _GLFWcocoaEvent* entry = *link;
        if (!window || entry->window == window)
        {
            *link = entry->next;
            entry->next = discarded;
            discarded = entry;
        }
        else
            link = &entry->next;
    }
    tail = link;
    if (!window)
        allocationFailed = wake = GLFW_FALSE;
    [condition unlock];

    processBatch(discarded, GLFW_FALSE);
}

// A timeout of zero polls and a negative timeout waits indefinitely.
void _glfwProcessEventsCocoa(double timeout)
{
    @autoreleasepool {

    NSCondition* condition = _glfw.ns.eventCondition;
    NSDate* deadline = timeout > 0.0 ? [NSDate dateWithTimeIntervalSinceNow:timeout] : nil;
    [condition lock];
    while (!head && !wake && !allocationFailed && timeout != 0.0)
    {
        if (!deadline)
            [condition wait];
        else if (![condition waitUntilDate:deadline])
            break;
    }

    // Detach one batch so a busy event source cannot starve the caller.
    _GLFWcocoaEvent* events = head;
    head = NULL;
    tail = &head;
    const GLFWbool failed = allocationFailed;
    allocationFailed = wake = GLFW_FALSE;
    [condition unlock];

    if (failed)
        _glfwInputError(GLFW_OUT_OF_MEMORY, NULL);

    processBatch(events, GLFW_TRUE);

    } // autoreleasepool
}

#endif // _GLFW_COCOA
