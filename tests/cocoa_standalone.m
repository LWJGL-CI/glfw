// Exercise the shared library without a toolkit servicing the main queue.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/CAMetalLayer.h>
#include <assert.h>
#include <pthread.h>
#include <string.h>
#include <unistd.h>

#define GLFW_INCLUDE_NONE
#define GLFW_EXPOSE_NATIVE_COCOA
#include <glad/vulkan.h>
#include <GLFW/glfw3.h>
#include <GLFW/glfw3native.h>

// A minimal Vulkan loader lets us check the actual layer passed to the
// renderer without requiring an installed Vulkan SDK or driver.
typedef struct VkMetalSurfaceCreateInfoEXT
{
    VkStructureType sType;
    const void* pNext;
    VkFlags flags;
    const void* pLayer;
} VkMetalSurfaceCreateInfoEXT;

static const void* expectedLayer;

static VkResult enumerateExtensions(const char* layer, uint32_t* count,
                                    VkExtensionProperties* properties)
{
    if (properties)
    {
        assert(*count >= 2);
        strcpy(properties[0].extensionName, "VK_KHR_surface");
        strcpy(properties[1].extensionName, "VK_EXT_metal_surface");
    }
    *count = 2;
    return VK_SUCCESS;
}

static VkResult createSurface(VkInstance instance, const VkMetalSurfaceCreateInfoEXT* info,
                              const VkAllocationCallbacks* allocator, VkSurfaceKHR* surface)
{
    assert(![NSThread isMainThread]);
    assert(info->pLayer && info->pLayer == expectedLayer);
    *surface = (VkSurfaceKHR) 1;
    return VK_SUCCESS;
}

static PFN_vkVoidFunction getProcAddress(VkInstance instance, const char* name)
{
    if (strcmp(name, "vkEnumerateInstanceExtensionProperties") == 0)
        return (PFN_vkVoidFunction) enumerateExtensions;
    if (strcmp(name, "vkCreateMetalSurfaceEXT") == 0)
        return (PFN_vkVoidFunction) createSurface;
    return NULL;
}

static void* render(void* window)
{
    @autoreleasepool {
        VkSurfaceKHR surface;
        assert(glfwCreateWindowSurface((VkInstance) 1, window, NULL, &surface) == VK_SUCCESS);
        assert(surface != VK_NULL_HANDLE);
    }
    return NULL;
}

static void* initWithoutHost(void* unused)
{
    @autoreleasepool {
        assert(!glfwInit());
        assert(glfwGetError(NULL) == GLFW_PLATFORM_ERROR);
    }
    return NULL;
}

int main(void)
{
    @autoreleasepool {
        alarm(25);
        glfwInitVulkanLoader(getProcAddress);
        glfwInitHint(GLFW_COCOA_CHDIR_RESOURCES, GLFW_FALSE);
        assert(glfwInit());
        glfwWindowHint(GLFW_CLIENT_API, GLFW_NO_API);
        glfwWindowHint(GLFW_VISIBLE, GLFW_FALSE);
        GLFWwindow* window = glfwCreateWindow(160, 120, "Standalone", NULL, NULL);
        assert(window);
        NSView* view = glfwGetCocoaView(window);
        expectedLayer = [view layer];

        // The main thread deliberately does not pump events during either join.
        pthread_t thread;
        assert(pthread_create(&thread, NULL, render, window) == 0);
        assert(pthread_join(thread, NULL) == 0);
        assert([[view layer] isKindOfClass:[CAMetalLayer class]]);
        glfwDestroyWindow(window);
        glfwTerminate();

        // NSApp still exists, but the main queue is no longer being serviced.
        assert(NSApp);
        assert(pthread_create(&thread, NULL, initWithoutHost, NULL) == 0);
        assert(pthread_join(thread, NULL) == 0);

        // A late startup probe must be harmless even after reinitialization.
        assert(glfwInit());
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        glfwTerminate();
        puts("Standalone Cocoa tests passed");
    }
    return 0;
}
