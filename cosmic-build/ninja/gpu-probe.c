/* gpu-probe: comprueba la pila gráfica dentro de CosmicOS (Venus/virtio-gpu).
 * Sin argumentos: DRM + GBM + Vulkan.  Con --kms: GBM -> dmabuf -> Vulkan (clear) -> KMS (SetCrtc).
 * 1) nodos de /dev/dri  2) GBM sobre renderD  3) Vulkan: instancia + dispositivos + versión + driver.
 * Solo usa libvulkan y libgbm de la imagen. Salida 0 = todo bien, 1 = algo falló. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <gbm.h>
#include <stdint.h>
#include <errno.h>
#include <xf86drm.h>
#include <xf86drmMode.h>
#include <drm_fourcc.h>
#include <vulkan/vulkan.h>

static int fails;
#define FAIL(...) do { printf("  ✗ " __VA_ARGS__); printf("\n"); fails++; } while (0)
#define OK(...)   do { printf("  ✓ " __VA_ARGS__); printf("\n"); } while (0)

static int kms_test(void);

int main(int argc, char **argv) {
  if (argc > 1 && !strcmp(argv[1], "--kms")) return kms_test();
  printf("[1] nodos DRM\n");
  DIR *d = opendir("/dev/dri");
  char render[64] = "";
  if (!d) FAIL("no existe /dev/dri (¿DRM_VIRTIO_GPU/devtmpfs?)");
  else {
    struct dirent *e;
    while ((e = readdir(d)))
      if (e->d_name[0] != '.') {
        OK("/dev/dri/%s", e->d_name);
        if (!strncmp(e->d_name, "renderD", 7) && !render[0]) snprintf(render, sizeof render, "/dev/dri/%.40s", e->d_name);
      }
    closedir(d);
  }

  printf("[2] GBM\n");
  if (!render[0]) FAIL("sin renderD*: omito GBM");
  else {
    int fd = open(render, O_RDWR | O_CLOEXEC);
    if (fd < 0) FAIL("open(%s) falló", render);
    else {
      struct gbm_device *g = gbm_create_device(fd);
      if (!g) FAIL("gbm_create_device falló (¿dri_gbm.so / libgallium?)");
      else { OK("gbm backend: %s", gbm_device_get_backend_name(g)); gbm_device_destroy(g); }
      close(fd);
    }
  }

  printf("[3] Vulkan\n");
  VkApplicationInfo app = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "gpu-probe", .apiVersion = VK_API_VERSION_1_1 };
  VkInstanceCreateInfo ici = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app };
  VkInstance inst;
  VkResult r = vkCreateInstance(&ici, NULL, &inst);
  if (r != VK_SUCCESS) { FAIL("vkCreateInstance = %d (¿ICD JSON / libvulkan_virtio.so?)", r); return 1; }
  uint32_t n = 0;
  vkEnumeratePhysicalDevices(inst, &n, NULL);
  if (n == 0) FAIL("0 dispositivos Vulkan (Venus no activo en el host, o virtio-gpu sin venus=true)");
  else {
    VkPhysicalDevice *pd = calloc(n, sizeof *pd);
    vkEnumeratePhysicalDevices(inst, &n, pd);
    for (uint32_t i = 0; i < n; i++) {
      VkPhysicalDeviceProperties p;
      vkGetPhysicalDeviceProperties(pd[i], &p);
      OK("%s | Vulkan %u.%u.%u | tipo %d", p.deviceName, VK_VERSION_MAJOR(p.apiVersion), VK_VERSION_MINOR(p.apiVersion), VK_VERSION_PATCH(p.apiVersion), p.deviceType);
    }
    free(pd);
  }
  vkDestroyInstance(inst, NULL);
  printf(fails ? "\nRESULTADO: FALLÓ (%d)\n" : "\nRESULTADO: OK\n", fails);
  return fails ? 1 : 0;
}

/* ------------------------------------------------------------------ */
/* --kms : el camino real del compositor: buffer GBM, importado a Vulkan como dmabuf, pintado y mostrado por KMS */
#define STEP(s) do { printf("  · %s\n", s); fflush(stdout); } while (0)
#define CHECK(x, msg) do { VkResult _r = (x); if (_r != VK_SUCCESS) { printf("  ✗ %s = %d\n", msg, _r); return 1; } } while (0)

static int has_ext(VkPhysicalDevice pd, const char *name) {
  uint32_t n = 0; vkEnumerateDeviceExtensionProperties(pd, NULL, &n, NULL);
  VkExtensionProperties *e = calloc(n, sizeof *e); vkEnumerateDeviceExtensionProperties(pd, NULL, &n, e);
  int ok = 0; for (uint32_t i = 0; i < n; i++) if (!strcmp(e[i].extensionName, name)) ok = 1;
  free(e); return ok;
}

static int paint(VkQueue q, VkCommandBuffer cb, VkImage img, const float col[4]) {
  VkImageSubresourceRange rng = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
  vkBeginCommandBuffer(cb, &bi);
  VkImageMemoryBarrier b1 = { .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, .dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT, .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    .newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .image = img, .subresourceRange = rng };
  vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL, 1, &b1);
  VkClearColorValue cv; memcpy(cv.float32, col, sizeof cv.float32);
  vkCmdClearColorImage(cb, img, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &cv, 1, &rng);
  VkImageMemoryBarrier b2 = b1; b2.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT; b2.dstAccessMask = 0;
  b2.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL; b2.newLayout = VK_IMAGE_LAYOUT_GENERAL;
  vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, NULL, 0, NULL, 1, &b2);
  vkEndCommandBuffer(cb);
  VkSubmitInfo si = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cb };
  CHECK(vkQueueSubmit(q, 1, &si, VK_NULL_HANDLE), "vkQueueSubmit");
  CHECK(vkQueueWaitIdle(q), "vkQueueWaitIdle");
  return 0;
}

static int kms_test(void) {
  printf("[K1] KMS: conector, modo y CRTC\n");
  int fd = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
  if (fd < 0) { printf("  ✗ no abre /dev/dri/card0\n"); return 1; }
  if (drmSetMaster(fd) != 0) { printf("  ✗ no soy DRM master: otro proceso (¿phanteonwm?) tiene la pantalla; deténlo antes\n"); return 1; }
  drmModeRes *res = drmModeGetResources(fd);
  if (!res) { printf("  ✗ drmModeGetResources\n"); return 1; }
  drmModeConnector *conn = NULL;
  for (int i = 0; i < res->count_connectors && !conn; i++) {
    drmModeConnector *c = drmModeGetConnector(fd, res->connectors[i]);
    if (c && c->connection == DRM_MODE_CONNECTED && c->count_modes > 0) conn = c; else if (c) drmModeFreeConnector(c);
  }
  if (!conn) { printf("  ✗ ningún conector conectado\n"); return 1; }
  drmModeModeInfo mode = conn->modes[0];
  uint32_t crtc = 0;
  drmModeEncoder *enc = conn->encoder_id ? drmModeGetEncoder(fd, conn->encoder_id) : NULL;
  if (enc) crtc = enc->crtc_id;
  for (int i = 0; !crtc && i < conn->count_encoders; i++) {
    drmModeEncoder *e = drmModeGetEncoder(fd, conn->encoders[i]);
    for (int j = 0; e && j < res->count_crtcs; j++) if (e->possible_crtcs & (1u << j)) { crtc = res->crtcs[j]; break; }
    if (e) drmModeFreeEncoder(e);
  }
  if (!crtc) { printf("  ✗ sin CRTC\n"); return 1; }
  uint32_t W = mode.hdisplay, H = mode.vdisplay;
  OK("modo %ux%u@%u, crtc %u", W, H, mode.vrefresh, crtc);

  /* Dirección: VULKAN asigna y exporta el dmabuf (blob de virtio-gpu); KMS lo importa por PRIME.
   * (GBM asigna + Vulkan importa NO sirve con Venus: el recurso de virgl no es un blob.) */
  printf("[K2] Vulkan: VkImage exportable como dmabuf\n");
  VkApplicationInfo app = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "gpu-probe", .apiVersion = VK_API_VERSION_1_3 };
  VkInstanceCreateInfo ici = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app };
  VkInstance inst; CHECK(vkCreateInstance(&ici, NULL, &inst), "vkCreateInstance");
  uint32_t n = 1; VkPhysicalDevice pd; vkEnumeratePhysicalDevices(inst, &n, &pd);
  if (!n) { printf("  ✗ sin dispositivos\n"); return 1; }
  const char *need[] = { "VK_KHR_external_memory_fd", "VK_EXT_external_memory_dma_buf", "VK_EXT_image_drm_format_modifier" };
  for (int i = 0; i < 3; i++) { if (has_ext(pd, need[i])) OK("ext %s", need[i]); else { FAIL("falta ext %s", need[i]); return 1; } }

  uint32_t nq = 0; vkGetPhysicalDeviceQueueFamilyProperties(pd, &nq, NULL);
  VkQueueFamilyProperties *qp = calloc(nq, sizeof *qp); vkGetPhysicalDeviceQueueFamilyProperties(pd, &nq, qp);
  uint32_t qf = UINT32_MAX; for (uint32_t i = 0; i < nq; i++) if (qp[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) { qf = i; break; }
  if (qf == UINT32_MAX) { printf("  ✗ sin cola gráfica\n"); return 1; }
  float prio = 1.0f;
  VkDeviceQueueCreateInfo qci = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = qf, .queueCount = 1, .pQueuePriorities = &prio };
  VkDeviceCreateInfo dci = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci, .enabledExtensionCount = 3, .ppEnabledExtensionNames = need };
  VkDevice dev; CHECK(vkCreateDevice(pd, &dci, NULL, &dev), "vkCreateDevice");
  VkQueue q; vkGetDeviceQueue(dev, qf, 0, &q);
  STEP("dispositivo creado");

  uint64_t lin = DRM_FORMAT_MOD_LINEAR;
  VkImageDrmFormatModifierListCreateInfoEXT ml = { .sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT, .drmFormatModifierCount = 1, .pDrmFormatModifiers = &lin };
  VkExternalMemoryImageCreateInfo emi = { .sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO, .pNext = &ml, .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
  VkImageCreateInfo imgci = { .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .pNext = &emi, .imageType = VK_IMAGE_TYPE_2D, .format = VK_FORMAT_B8G8R8A8_UNORM,
    .extent = { W, H, 1 }, .mipLevels = 1, .arrayLayers = 1, .samples = VK_SAMPLE_COUNT_1_BIT, .tiling = VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
    .usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT, .sharingMode = VK_SHARING_MODE_EXCLUSIVE, .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED };
  VkImage img; CHECK(vkCreateImage(dev, &imgci, NULL, &img), "vkCreateImage (exportable, modificador lineal)");
  STEP("VkImage creada");
  PFN_vkGetImageDrmFormatModifierPropertiesEXT getmod = (PFN_vkGetImageDrmFormatModifierPropertiesEXT)vkGetDeviceProcAddr(dev, "vkGetImageDrmFormatModifierPropertiesEXT");
  VkImageDrmFormatModifierPropertiesEXT mp = { .sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT };
  CHECK(getmod(dev, img, &mp), "vkGetImageDrmFormatModifierPropertiesEXT");
  VkImageSubresource sub = { VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT, 0, 0 };
  VkSubresourceLayout lay; vkGetImageSubresourceLayout(dev, img, &sub, &lay);
  OK("modificador 0x%llx, offset %llu, rowPitch %llu", (unsigned long long)mp.drmFormatModifier, (unsigned long long)lay.offset, (unsigned long long)lay.rowPitch);

  VkMemoryRequirements mr; vkGetImageMemoryRequirements(dev, img, &mr);
  VkPhysicalDeviceMemoryProperties mprops; vkGetPhysicalDeviceMemoryProperties(pd, &mprops);
  uint32_t mt = UINT32_MAX;
  for (uint32_t i = 0; i < mprops.memoryTypeCount; i++)
    if ((mr.memoryTypeBits & (1u << i)) && (mprops.memoryTypes[i].propertyFlags & VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)) { mt = i; break; }
  for (uint32_t i = 0; mt == UINT32_MAX && i < mprops.memoryTypeCount; i++) if (mr.memoryTypeBits & (1u << i)) mt = i;
  if (mt == UINT32_MAX) { printf("  ✗ sin tipo de memoria válido\n"); return 1; }
  VkExportMemoryAllocateInfo exp = { .sType = VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO, .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
  VkMemoryDedicatedAllocateInfo ded = { .sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .pNext = &exp, .image = img };
  VkMemoryAllocateInfo mai = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .pNext = &ded, .allocationSize = mr.size, .memoryTypeIndex = mt };
  STEP("asignando memoria exportable");
  VkDeviceMemory mem; CHECK(vkAllocateMemory(dev, &mai, NULL, &mem), "vkAllocateMemory (exportable)");
  CHECK(vkBindImageMemory(dev, img, mem, 0), "vkBindImageMemory");
  STEP("exportando dmabuf (vkGetMemoryFdKHR)");
  PFN_vkGetMemoryFdKHR getfd = (PFN_vkGetMemoryFdKHR)vkGetDeviceProcAddr(dev, "vkGetMemoryFdKHR");
  VkMemoryGetFdInfoKHR gfi = { .sType = VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR, .memory = mem, .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
  int dmafd = -1; CHECK(getfd(dev, &gfi, &dmafd), "vkGetMemoryFdKHR");
  OK("dmabuf exportado (fd %d, tipo de memoria %u, %llu bytes)", dmafd, mt, (unsigned long long)mr.size);

  printf("[K3] KMS: importar el dmabuf por PRIME y crear el framebuffer\n");
  uint32_t handle = 0;
  if (drmPrimeFDToHandle(fd, dmafd, &handle)) { printf("  ✗ drmPrimeFDToHandle falló (errno %d): virtio-gpu no acepta este dmabuf\n", errno); return 1; }
  OK("handle GEM %u", handle);
  uint32_t handles[4] = { handle }, pitches[4] = { (uint32_t)lay.rowPitch }, offsets[4] = { (uint32_t)lay.offset }, fb = 0;
  if (drmModeAddFB2(fd, W, H, GBM_FORMAT_XRGB8888, handles, pitches, offsets, &fb, 0)) { printf("  ✗ drmModeAddFB2 falló (errno %d)\n", errno); return 1; }
  OK("framebuffer %u", fb);

  VkCommandPoolCreateInfo cpi = { .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, .queueFamilyIndex = qf };
  VkCommandPool pool; CHECK(vkCreateCommandPool(dev, &cpi, NULL, &pool), "vkCreateCommandPool");
  VkCommandBufferAllocateInfo cai = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = pool, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1 };
  VkCommandBuffer cb; CHECK(vkAllocateCommandBuffers(dev, &cai, &cb), "vkAllocateCommandBuffers");

  printf("[K4] pintar con Vulkan y mostrar por KMS (mira la ventana: rojo, verde, azul)\n");
  const float cols[3][4] = { {1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1} };
  const char *names[3] = { "rojo", "verde", "azul" };
  for (int c = 0; c < 3; c++) {
    if (paint(q, cb, img, cols[c])) return 1;
    printf("  %s: pintado; mostrando 2 s\n", names[c]); fflush(stdout);
    if (drmModeSetCrtc(fd, crtc, fb, 0, 0, &conn->connector_id, 1, &mode)) { printf("  ✗ drmModeSetCrtc falló (errno %d)\n", errno); return 1; }
    drmModeDirtyFB(fd, fb, NULL, 0);
    sleep(2);
  }

  /* K5: lo que hará el renderer del compositor (Bind<Dmabuf>): REIMPORTAR a Vulkan el dmabuf exportado
   * y pintar desde esa segunda VkImage. Si se ve amarillo, el diseño "asignador Vulkan + renderer que importa" vale. */
  printf("[K5] reimportar el dmabuf exportado a una segunda VkImage y pintar (amarillo)\n");
  VkSubresourceLayout pl2 = { .offset = lay.offset, .rowPitch = lay.rowPitch };
  VkImageDrmFormatModifierExplicitCreateInfoEXT dce = { .sType = VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_EXPLICIT_CREATE_INFO_EXT, .drmFormatModifier = mp.drmFormatModifier, .drmFormatModifierPlaneCount = 1, .pPlaneLayouts = &pl2 };
  VkExternalMemoryImageCreateInfo emi2 = { .sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO, .pNext = &dce, .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
  VkImageCreateInfo ic2 = imgci; ic2.pNext = &emi2;
  STEP("creando VkImage #2 (importada)");
  VkImage img2; CHECK(vkCreateImage(dev, &ic2, NULL, &img2), "vkCreateImage #2");
  VkMemoryRequirements mr2; vkGetImageMemoryRequirements(dev, img2, &mr2);
  PFN_vkGetMemoryFdPropertiesKHR getfdp = (PFN_vkGetMemoryFdPropertiesKHR)vkGetDeviceProcAddr(dev, "vkGetMemoryFdPropertiesKHR");
  VkMemoryFdPropertiesKHR fdp = { .sType = VK_STRUCTURE_TYPE_MEMORY_FD_PROPERTIES_KHR };
  STEP("vkGetMemoryFdPropertiesKHR sobre el dmabuf exportado");
  CHECK(getfdp(dev, VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT, dmafd, &fdp), "vkGetMemoryFdPropertiesKHR");
  uint32_t bits = mr2.memoryTypeBits & fdp.memoryTypeBits, mt2 = 0;
  if (!bits) { printf("  ✗ ningún tipo de memoria sirve (img 0x%x, fd 0x%x)\n", mr2.memoryTypeBits, fdp.memoryTypeBits); return 1; }
  while (!(bits & (1u << mt2))) mt2++;
  VkMemoryDedicatedAllocateInfo ded2 = { .sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO, .image = img2 };
  VkImportMemoryFdInfoKHR imp = { .sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR, .pNext = &ded2, .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT, .fd = dup(dmafd) };
  VkMemoryAllocateInfo mai2 = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .pNext = &imp, .allocationSize = mr2.size, .memoryTypeIndex = mt2 };
  STEP("importando memoria (vkAllocateMemory con el fd)");
  VkDeviceMemory mem2; CHECK(vkAllocateMemory(dev, &mai2, NULL, &mem2), "vkAllocateMemory (reimportar)");
  CHECK(vkBindImageMemory(dev, img2, mem2, 0), "vkBindImageMemory #2");
  OK("reimportado (tipo de memoria %u)", mt2);
  const float yellow[4] = { 1, 1, 0, 1 };
  if (paint(q, cb, img2, yellow)) return 1;
  if (drmModeSetCrtc(fd, crtc, fb, 0, 0, &conn->connector_id, 1, &mode)) { printf("  ✗ drmModeSetCrtc falló (errno %d)\n", errno); return 1; }
  drmModeDirtyFB(fd, fb, NULL, 0);
  printf("  amarillo pintado desde la imagen REIMPORTADA; mostrando 3 s\n"); fflush(stdout);
  sleep(3);
  printf("\nRESULTADO KMS: terminado. ¿Se vieron rojo, verde, azul y al final AMARILLO?\n");
  return 0;
}
