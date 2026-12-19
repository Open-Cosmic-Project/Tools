// SPDX-License-Identifier: GPL-3.0-or-later
//
// gpu-probe-wl — cliente Vulkan mínimo sobre Wayland, para probar un compositor (PhanteonWM) de punta a punta:
//   conexión Wayland -> ventana xdg-toplevel -> VkSurfaceKHR -> swapchain -> N fotogramas de color -> presentación.
// Con la GPU virtual de QEMU (Venus) los buffers del swapchain viajan por linux-dmabuf: si el compositor no lo
// soporta (o no valida el buffer) este programa falla en un paso concreto, que se imprime.
//
// Compilar (aarch64, desde la raíz del proyecto; un solo comando, en una línea):
//   aarch64-linux-gnu-gcc -O2 -Wall -Wextra -I toolchain/sysroot-arm64/usr/include -o out/phone-arm64/bin/gpu-probe-wl tools/cosmic-build/ninja/gpu-probe-wl.c tools/cosmic-build/ninja/xdg-shell-protocol.c -L toolchain/sysroot-arm64/usr/lib -Wl,-rpath-link,toolchain/sysroot-arm64/usr/lib -lvulkan -lwayland-client
//
// Uso:  gpu-probe-wl [--frames N]        (necesita WAYLAND_DISPLAY y XDG_RUNTIME_DIR; por defecto 120 fotogramas)
//
// xdg-shell-client-protocol.h / xdg-shell-protocol.c los genera `wayland-scanner` a partir de xdg-shell.xml
// (wayland-protocols, licencia MIT); van junto a este archivo para no exigir el scanner en cada compilación.

#define _GNU_SOURCE
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define VK_USE_PLATFORM_WAYLAND_KHR
#include <vulkan/vulkan.h>
#include <wayland-client.h>

#include "xdg-shell-client-protocol.h"

#define STEP(...)                                  \
  do {                                             \
    fprintf(stdout, "[wl] " __VA_ARGS__);          \
    fputc('\n', stdout);                           \
    fflush(stdout);                                \
  } while (0)

#define VK(call)                                                                              \
  do {                                                                                        \
    VkResult r_ = (call);                                                                     \
    if (r_ != VK_SUCCESS) {                                                                   \
      fprintf(stderr, "[wl] FALLO %s:%d  %s = %d\n", __FILE__, __LINE__, #call, (int)r_);     \
      return 1;                                                                               \
    }                                                                                         \
  } while (0)

#define DEFAULT_W 320
#define DEFAULT_H 480
#define MAX_IMAGES 8

struct app {
  struct wl_display *display;
  struct wl_registry *registry;
  struct wl_compositor *compositor;
  struct xdg_wm_base *wm_base;
  uint32_t dmabuf_version; // 0 = el compositor no anuncia zwp_linux_dmabuf_v1
  struct wl_surface *surface;
  struct xdg_surface *xdg_surface;
  struct xdg_toplevel *toplevel;
  int configured;
  int closed;
  int32_t width, height;
};

static void registry_global(void *data, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t ver) {
  struct app *a = data;
  if (!strcmp(iface, wl_compositor_interface.name)) {
    a->compositor = wl_registry_bind(reg, name, &wl_compositor_interface, ver < 4 ? ver : 4);
  } else if (!strcmp(iface, xdg_wm_base_interface.name)) {
    a->wm_base = wl_registry_bind(reg, name, &xdg_wm_base_interface, 1);
  } else if (!strcmp(iface, "zwp_linux_dmabuf_v1")) {
    a->dmabuf_version = ver; // solo se anota: quien lo usa es el driver de Vulkan (Mesa WSI)
  }
}
static void registry_remove(void *data, struct wl_registry *reg, uint32_t name) {
  (void)data; (void)reg; (void)name;
}
static const struct wl_registry_listener registry_listener = {registry_global, registry_remove};

static void wm_ping(void *data, struct xdg_wm_base *base, uint32_t serial) {
  (void)data;
  xdg_wm_base_pong(base, serial);
}
static const struct xdg_wm_base_listener wm_listener = {wm_ping};

static void xs_configure(void *data, struct xdg_surface *xs, uint32_t serial) {
  struct app *a = data;
  xdg_surface_ack_configure(xs, serial);
  a->configured = 1;
}
static const struct xdg_surface_listener xs_listener = {xs_configure};

static void tl_configure(void *data, struct xdg_toplevel *tl, int32_t w, int32_t h, struct wl_array *states) {
  struct app *a = data;
  (void)tl; (void)states;
  if (w > 0 && h > 0) { a->width = w; a->height = h; }
}
static void tl_close(void *data, struct xdg_toplevel *tl) {
  struct app *a = data;
  (void)tl;
  a->closed = 1;
}
static const struct xdg_toplevel_listener tl_listener = {tl_configure, tl_close, NULL, NULL};

static int has_ext(const VkExtensionProperties *p, uint32_t n, const char *name) {
  for (uint32_t i = 0; i < n; i++) if (!strcmp(p[i].extensionName, name)) return 1;
  return 0;
}

static double now_s(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

int main(int argc, char **argv) {
  int frames = 120;
  for (int i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "--frames") && i + 1 < argc) frames = atoi(argv[++i]);
    else { fprintf(stderr, "uso: %s [--frames N]\n", argv[0]); return 2; }
  }
  if (frames < 1) frames = 1;
  alarm(40); // si el compositor deja de responder (p. ej. sin frame callbacks) el programa no se queda colgado

  struct app a = {.width = DEFAULT_W, .height = DEFAULT_H};

  // ---- 1. Wayland ----
  a.display = wl_display_connect(NULL);
  if (!a.display) {
    fprintf(stderr, "[wl] no se pudo conectar a Wayland (WAYLAND_DISPLAY=%s, XDG_RUNTIME_DIR=%s)\n",
            getenv("WAYLAND_DISPLAY") ? getenv("WAYLAND_DISPLAY") : "(sin definir)",
            getenv("XDG_RUNTIME_DIR") ? getenv("XDG_RUNTIME_DIR") : "(sin definir)");
    return 1;
  }
  STEP("1. conectado al compositor");
  a.registry = wl_display_get_registry(a.display);
  wl_registry_add_listener(a.registry, &registry_listener, &a);
  wl_display_roundtrip(a.display);
  if (!a.compositor || !a.wm_base) {
    fprintf(stderr, "[wl] el compositor no ofrece wl_compositor / xdg_wm_base\n");
    return 1;
  }
  STEP("2. globals: wl_compositor, xdg_wm_base; linux-dmabuf: %s",
       a.dmabuf_version ? "ANUNCIADO" : "NO anunciado (el swapchain irá por wl_shm o fallará)");
  if (a.dmabuf_version) STEP("   zwp_linux_dmabuf_v1 versión %u", a.dmabuf_version);

  xdg_wm_base_add_listener(a.wm_base, &wm_listener, &a);
  a.surface = wl_compositor_create_surface(a.compositor);
  a.xdg_surface = xdg_wm_base_get_xdg_surface(a.wm_base, a.surface);
  xdg_surface_add_listener(a.xdg_surface, &xs_listener, &a);
  a.toplevel = xdg_surface_get_toplevel(a.xdg_surface);
  xdg_toplevel_add_listener(a.toplevel, &tl_listener, &a);
  xdg_toplevel_set_title(a.toplevel, "gpu-probe-wl");
  xdg_toplevel_set_app_id(a.toplevel, "org.cosmic.gpu-probe-wl");
  wl_surface_commit(a.surface);
  for (int i = 0; i < 20 && !a.configured; i++) wl_display_roundtrip(a.display);
  if (!a.configured) { fprintf(stderr, "[wl] el compositor no envió configure\n"); return 1; }
  STEP("3. ventana xdg-toplevel configurada: %dx%d", a.width, a.height);

  // ---- 2. Vulkan ----
  uint32_t ninst = 0;
  vkEnumerateInstanceExtensionProperties(NULL, &ninst, NULL);
  VkExtensionProperties *iexts = calloc(ninst ? ninst : 1, sizeof *iexts);
  vkEnumerateInstanceExtensionProperties(NULL, &ninst, iexts);
  if (!has_ext(iexts, ninst, VK_KHR_SURFACE_EXTENSION_NAME) ||
      !has_ext(iexts, ninst, VK_KHR_WAYLAND_SURFACE_EXTENSION_NAME)) {
    fprintf(stderr, "[wl] el loader no ofrece VK_KHR_surface/VK_KHR_wayland_surface "
                    "(¿Vulkan-Loader sin WSI Wayland?)\n");
    return 1;
  }
  free(iexts);
  const char *iext_names[] = {VK_KHR_SURFACE_EXTENSION_NAME, VK_KHR_WAYLAND_SURFACE_EXTENSION_NAME};
  VkApplicationInfo ai = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "gpu-probe-wl",
                          .apiVersion = VK_API_VERSION_1_1};
  VkInstanceCreateInfo ici = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &ai,
                              .enabledExtensionCount = 2, .ppEnabledExtensionNames = iext_names};
  VkInstance inst;
  VK(vkCreateInstance(&ici, NULL, &inst));
  STEP("4. VkInstance con VK_KHR_wayland_surface");

  VkWaylandSurfaceCreateInfoKHR sci = {.sType = VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR,
                                       .display = a.display, .surface = a.surface};
  VkSurfaceKHR vksurf;
  VK(vkCreateWaylandSurfaceKHR(inst, &sci, NULL, &vksurf));
  STEP("5. VkSurfaceKHR creado sobre la wl_surface");

  uint32_t npd = 0;
  VK(vkEnumeratePhysicalDevices(inst, &npd, NULL));
  if (!npd) { fprintf(stderr, "[wl] ningún dispositivo Vulkan\n"); return 1; }
  VkPhysicalDevice pds[8];
  if (npd > 8) npd = 8;
  VK(vkEnumeratePhysicalDevices(inst, &npd, pds));

  VkPhysicalDevice pd = VK_NULL_HANDLE;
  uint32_t qfam = 0;
  for (uint32_t d = 0; d < npd && pd == VK_NULL_HANDLE; d++) {
    uint32_t nq = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(pds[d], &nq, NULL);
    VkQueueFamilyProperties qp[16];
    if (nq > 16) nq = 16;
    vkGetPhysicalDeviceQueueFamilyProperties(pds[d], &nq, qp);
    for (uint32_t q = 0; q < nq; q++) {
      VkBool32 present = VK_FALSE;
      vkGetPhysicalDeviceSurfaceSupportKHR(pds[d], q, vksurf, &present);
      if (present && (qp[q].queueFlags & (VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_TRANSFER_BIT))) {
        pd = pds[d]; qfam = q; break;
      }
    }
  }
  if (pd == VK_NULL_HANDLE) { fprintf(stderr, "[wl] ningún dispositivo/cola puede presentar en esta superficie\n"); return 1; }
  VkPhysicalDeviceProperties props;
  vkGetPhysicalDeviceProperties(pd, &props);
  STEP("6. dispositivo: %s (Vulkan %u.%u.%u), cola %u", props.deviceName, VK_VERSION_MAJOR(props.apiVersion),
       VK_VERSION_MINOR(props.apiVersion), VK_VERSION_PATCH(props.apiVersion), qfam);

  float prio = 1.0f;
  VkDeviceQueueCreateInfo qci = {.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = qfam,
                                 .queueCount = 1, .pQueuePriorities = &prio};
  const char *dext[] = {VK_KHR_SWAPCHAIN_EXTENSION_NAME};
  VkDeviceCreateInfo dci = {.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1,
                            .pQueueCreateInfos = &qci, .enabledExtensionCount = 1, .ppEnabledExtensionNames = dext};
  VkDevice dev;
  VK(vkCreateDevice(pd, &dci, NULL, &dev));
  VkQueue queue;
  vkGetDeviceQueue(dev, qfam, 0, &queue);

  VkSurfaceCapabilitiesKHR caps;
  VK(vkGetPhysicalDeviceSurfaceCapabilitiesKHR(pd, vksurf, &caps));
  uint32_t nf = 0;
  VK(vkGetPhysicalDeviceSurfaceFormatsKHR(pd, vksurf, &nf, NULL));
  VkSurfaceFormatKHR fmts[32];
  if (nf > 32) nf = 32;
  VK(vkGetPhysicalDeviceSurfaceFormatsKHR(pd, vksurf, &nf, fmts));
  if (!nf) { fprintf(stderr, "[wl] la superficie no ofrece formatos\n"); return 1; }
  VkSurfaceFormatKHR fmt = fmts[0];
  for (uint32_t i = 0; i < nf; i++)
    if (fmts[i].format == VK_FORMAT_B8G8R8A8_UNORM) { fmt = fmts[i]; break; }

  VkExtent2D ext = caps.currentExtent;
  if (ext.width == 0xFFFFFFFFu) { ext.width = (uint32_t)a.width; ext.height = (uint32_t)a.height; }
  if (ext.width < caps.minImageExtent.width) ext.width = caps.minImageExtent.width;
  if (ext.height < caps.minImageExtent.height) ext.height = caps.minImageExtent.height;
  uint32_t nimg = caps.minImageCount + 1;
  if (caps.maxImageCount && nimg > caps.maxImageCount) nimg = caps.maxImageCount;
  if (!(caps.supportedUsageFlags & VK_IMAGE_USAGE_TRANSFER_DST_BIT)) {
    fprintf(stderr, "[wl] el swapchain no admite TRANSFER_DST\n");
    return 1;
  }
  VkCompositeAlphaFlagBitsKHR alpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
  const VkCompositeAlphaFlagBitsKHR alphas[] = {VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR, VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR,
                                                VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR, VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR};
  for (unsigned i = 0; i < 4; i++) if (caps.supportedCompositeAlpha & alphas[i]) { alpha = alphas[i]; break; }

  VkSwapchainCreateInfoKHR sc = {.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR, .surface = vksurf,
      .minImageCount = nimg, .imageFormat = fmt.format, .imageColorSpace = fmt.colorSpace, .imageExtent = ext,
      .imageArrayLayers = 1, .imageUsage = VK_IMAGE_USAGE_TRANSFER_DST_BIT, .imageSharingMode = VK_SHARING_MODE_EXCLUSIVE,
      .preTransform = caps.currentTransform, .compositeAlpha = alpha, .presentMode = VK_PRESENT_MODE_FIFO_KHR,
      .clipped = VK_TRUE};
  VkSwapchainKHR swap;
  STEP("7. creando swapchain %ux%u, formato %d, %u imágenes (aquí el driver pide a linux-dmabuf)", ext.width, ext.height,
       (int)fmt.format, nimg);
  VK(vkCreateSwapchainKHR(dev, &sc, NULL, &swap));
  uint32_t nsw = 0;
  VK(vkGetSwapchainImagesKHR(dev, swap, &nsw, NULL));
  VkImage imgs[MAX_IMAGES];
  if (nsw > MAX_IMAGES) nsw = MAX_IMAGES;
  VK(vkGetSwapchainImagesKHR(dev, swap, &nsw, imgs));
  STEP("8. swapchain creado: %u imágenes", nsw);

  VkCommandPoolCreateInfo cpi = {.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
                                 .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, .queueFamilyIndex = qfam};
  VkCommandPool pool;
  VK(vkCreateCommandPool(dev, &cpi, NULL, &pool));
  VkCommandBufferAllocateInfo cbi = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = pool,
                                     .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1};
  VkCommandBuffer cb;
  VK(vkAllocateCommandBuffers(dev, &cbi, &cb));
  VkSemaphoreCreateInfo semi = {.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
  VkSemaphore sem_acq, sem_rel;
  VK(vkCreateSemaphore(dev, &semi, NULL, &sem_acq));
  VK(vkCreateSemaphore(dev, &semi, NULL, &sem_rel));
  VkFenceCreateInfo fi = {.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO, .flags = VK_FENCE_CREATE_SIGNALED_BIT};
  VkFence fence;
  VK(vkCreateFence(dev, &fi, NULL, &fence));

  // ---- 3. fotogramas: rojo, verde, azul, cambiando cada 20 ----
  static const float colors[3][4] = {{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}};
  double t0 = now_s();
  int presented = 0;
  for (int f = 0; f < frames && !a.closed; f++) {
    if (f < 3 || f % 30 == 0) STEP("   fotograma %d/%d", f, frames);
    VK(vkWaitForFences(dev, 1, &fence, VK_TRUE, UINT64_MAX));
    VK(vkResetFences(dev, 1, &fence));
    uint32_t idx = 0;
    VkResult r = vkAcquireNextImageKHR(dev, swap, UINT64_MAX, sem_acq, VK_NULL_HANDLE, &idx);
    if (r != VK_SUCCESS && r != VK_SUBOPTIMAL_KHR) { fprintf(stderr, "[wl] acquire = %d\n", (int)r); return 1; }

    VK(vkResetCommandBuffer(cb, 0));
    VkCommandBufferBeginInfo bi = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
                                   .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT};
    VK(vkBeginCommandBuffer(cb, &bi));
    VkImageSubresourceRange rng = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
    VkImageMemoryBarrier b = {.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .srcAccessMask = 0,
        .dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT, .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
        .newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .image = imgs[idx], .subresourceRange = rng};
    vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL, 1, &b);
    VkClearColorValue cv;
    memcpy(cv.float32, colors[(f / 20) % 3], sizeof cv.float32);
    vkCmdClearColorImage(cb, imgs[idx], VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &cv, 1, &rng);
    b.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
    b.dstAccessMask = 0;
    b.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    b.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
    vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, NULL, 0, NULL, 1, &b);
    VK(vkEndCommandBuffer(cb));

    VkPipelineStageFlags wait_stage = VK_PIPELINE_STAGE_TRANSFER_BIT;
    VkSubmitInfo si = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .waitSemaphoreCount = 1, .pWaitSemaphores = &sem_acq,
                       .pWaitDstStageMask = &wait_stage, .commandBufferCount = 1, .pCommandBuffers = &cb,
                       .signalSemaphoreCount = 1, .pSignalSemaphores = &sem_rel};
    VK(vkQueueSubmit(queue, 1, &si, fence));
    VkPresentInfoKHR pi = {.sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR, .waitSemaphoreCount = 1,
                           .pWaitSemaphores = &sem_rel, .swapchainCount = 1, .pSwapchains = &swap, .pImageIndices = &idx};
    r = vkQueuePresentKHR(queue, &pi);
    if (r != VK_SUCCESS && r != VK_SUBOPTIMAL_KHR) {
      fprintf(stderr, "[wl] present = %d en el fotograma %d\n", (int)r, f);
      return 1;
    }
    presented++;
    wl_display_dispatch_pending(a.display);
    if (f % 10 == 0) wl_display_roundtrip(a.display); // atiende ping/close del compositor
  }
  vkDeviceWaitIdle(dev);
  double dt = now_s() - t0;
  STEP("9. OK: %d fotogramas presentados en %.2f s (%.1f fps)%s", presented, dt, presented / (dt > 0 ? dt : 1),
       a.closed ? " [el compositor cerró la ventana]" : "");
  return 0;
}
