// Copyright (c) 2024-2026 Carsen Klock under MIT License
// overlay.m - Native macOS floating overlay HUD window

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define OVERLAY_SPARKLINE_HISTORY 60

extern char *GoI18nT(char *id);

static NSString *localize(NSString *key) {
  const char *cKey = [key UTF8String];
  char *cVal = GoI18nT((char *)cKey);
  if (!cVal)
    return key;
  NSString *res = [NSString stringWithUTF8String:cVal];
  free(cVal);
  return res;
}

// ---------- Metrics struct (passed from Go) ----------

typedef struct {
  double cpu_percent;
  double gpu_percent;
  double ane_percent;
  int gpu_freq_mhz;
  uint64_t mem_used_bytes;
  uint64_t mem_total_bytes;
  uint64_t swap_used_bytes;
  uint64_t swap_total_bytes;
  double total_watts;
  double package_watts;
  double cpu_watts;
  double gpu_watts;
  double ane_watts;
  double dram_watts;
  double soc_temp;
  double cpu_temp;
  double gpu_temp;
  char thermal_state[32];
  int thermal_level; // 0=nominal, 1=moderate, 2=heavy, 3=trapping, 4=sleeping
  char model_name[128];
  int gpu_core_count;
  int e_core_count;
  int p_core_count;
  int s_core_count;
  int ecluster_freq_mhz;
  double ecluster_active;
  int pcluster_freq_mhz;
  double pcluster_active;
  int scluster_freq_mhz;
  double scluster_active;
  double net_in_bytes_per_sec;
  double net_out_bytes_per_sec;
  double disk_read_kb_per_sec;
  double disk_write_kb_per_sec;
  double tflops_fp32;
  char rdma_status[64];
  double dram_bw_combined_gbs;
  int fan_count;
  int fan_rpm[4];
  char fan_name[4][32];
} overlay_metrics_t;

// ---------- Config struct ----------

typedef struct {
  int show_cpu;
  int show_gpu;
  int show_ane;
  int show_memory;
  int show_power;
  int show_temps;
  int show_thermals;
  int show_fans;
  int show_bandwidth;
  int show_network;
  int show_gpu_freq;
  double opacity;
  char theme[16];
  char style[16];
  char scale[16];
  char position[16];
  int show_sparklines;
  int show_header;
  int lock_position;
  char collapsed_sections[256];
  char expanded_order[512];
  char label_fps[32];
  char label_frame[32];
  char label_cpu[32];
  char label_gpu[32];
  char label_ane[32];
  char label_memory[32];
  char label_swap[32];
  char label_power[32];
  char label_bandwidth[64];
  char label_gpu_freq[64];
  char label_temps[32];
  char label_thermal[32];
  char label_fans[32];
  char label_network[32];
} overlay_config_t;

// ---------- Section ordering ----------

// Section ID enum for data-driven rendering
typedef enum {
  kSectionFPS = 0,
  kSectionFrame,
  kSectionCPU,
  kSectionGPU,
  kSectionANE,
  kSectionMemory,
  kSectionSwap,
  kSectionPower,
  kSectionBandwidth,
  kSectionGPUFreq,
  kSectionTemps,
  kSectionThermal,
  kSectionFans,
  kSectionNetwork,
  kSectionCount // sentinel
} OverlaySectionID;

// Parsed ordered section lists
static OverlaySectionID g_collapsedSections[kSectionCount];
static int g_collapsedCount = 0;
static OverlaySectionID g_expandedSections[kSectionCount];
static int g_expandedCount = 0;

static OverlaySectionID sectionIDFromName(const char *name) {
  if (strcmp(name, "fps") == 0) return kSectionFPS;
  if (strcmp(name, "frame") == 0) return kSectionFrame;
  if (strcmp(name, "cpu") == 0) return kSectionCPU;
  if (strcmp(name, "gpu") == 0) return kSectionGPU;
  if (strcmp(name, "ane") == 0) return kSectionANE;
  if (strcmp(name, "memory") == 0) return kSectionMemory;
  if (strcmp(name, "swap") == 0) return kSectionSwap;
  if (strcmp(name, "power") == 0) return kSectionPower;
  if (strcmp(name, "bandwidth") == 0) return kSectionBandwidth;
  if (strcmp(name, "gpu_freq") == 0) return kSectionGPUFreq;
  if (strcmp(name, "temps") == 0) return kSectionTemps;
  if (strcmp(name, "thermal") == 0) return kSectionThermal;
  if (strcmp(name, "fans") == 0) return kSectionFans;
  if (strcmp(name, "network") == 0) return kSectionNetwork;
  return kSectionCount; // invalid
}

static void parseSectionList(const char *csv, OverlaySectionID *out, int *count) {
  *count = 0;
  if (!csv || csv[0] == '\0') return;

  char buf[512];
  strncpy(buf, csv, sizeof(buf) - 1);
  buf[sizeof(buf) - 1] = '\0';

  char *token = strtok(buf, ",");
  while (token && *count < kSectionCount) {
    // Trim leading whitespace
    while (*token == ' ') token++;
    OverlaySectionID sid = sectionIDFromName(token);
    if (sid != kSectionCount) {
      out[(*count)++] = sid;
    }
    token = strtok(NULL, ",");
  }
}

// ---------- Global state ----------

static overlay_config_t g_overlay_config = {
    .show_cpu = 1,
    .show_gpu = 1,
    .show_ane = 1,
    .show_memory = 1,
    .show_power = 1,
    .show_temps = 1,
    .show_thermals = 1,
    .show_fans = 1,
    .show_bandwidth = 1,
    .show_network = 1,
    .show_gpu_freq = 1,
    .opacity = 0.88,
    .theme = "glass",
    .style = "glass",
    .scale = "normal",
    .position = "top-left",
    .show_sparklines = 1,
    .show_header = 1,
    .lock_position = 0,
    .collapsed_sections = "fps,frame,cpu,gpu,memory",
    .expanded_order = "fps,frame,cpu,gpu,ane,memory,swap,power,bandwidth,gpu_freq,temps,thermal,fans,network",
    .label_fps = "FPS",
    .label_frame = "Frame Interval",
    .label_cpu = "CPU",
    .label_gpu = "GPU",
    .label_ane = "ANE",
    .label_memory = "Memory",
    .label_swap = "Swap",
    .label_power = "Power",
    .label_bandwidth = "DRAM Bandwidth",
    .label_gpu_freq = "GPU Frequency",
    .label_temps = "Temperatures",
    .label_thermal = "Thermal State",
    .label_fans = "Fans",
    .label_network = "Network",
};

static overlay_metrics_t g_overlay_metrics;
static double cpuSparkHistory[OVERLAY_SPARKLINE_HISTORY] = {0};
static double gpuSparkHistory[OVERLAY_SPARKLINE_HISTORY] = {0};
static double aneSparkHistory[OVERLAY_SPARKLINE_HISTORY] = {0};
static double fpsSparkHistory[OVERLAY_SPARKLINE_HISTORY] = {0};
static double frameIntSparkHistory[OVERLAY_SPARKLINE_HISTORY] = {0};
static BOOL g_overlay_expanded = NO;
static BOOL g_showSettings = NO;
static int g_settingsTab = 0;

static NSRect g_gearHitRect = {0};
static NSRect g_settingsResetRect = {0};
static NSRect g_settingsTabRects[2];
static NSRect g_themePillRects[6];
static NSRect g_stylePillRects[2];
static NSRect g_scalePillRects[3];
static NSRect g_posPillRects[4];
static NSRect g_opacityBarRect = {0};
static NSRect g_sparkToggleRect = {0};
static NSRect g_headerToggleRect = {0};
static BOOL g_opacityDragging = NO;
static NSVisualEffectView *g_bgEffectView = nil;
static NSView *g_bgTintView = nil;

// Settings panel: which collapsed sections are toggled
// We track the full set: user toggles these, and on save we rebuild collapsed_sections
static BOOL g_settingsCollapsed[kSectionCount];
static BOOL g_settingsExpanded[kSectionCount];
static BOOL g_settingsInited = NO;

// Mutable order arrays for the settings panel — users drag to reorder these
static OverlaySectionID g_settingsCollapsedOrder[kSectionCount];
static int g_settingsCollapsedOrderCount = 0;
static OverlaySectionID g_settingsExpandedOrder[kSectionCount];
static int g_settingsExpandedOrderCount = 0;

// Drag-to-reorder state
static BOOL g_dragActive = NO;
static int g_dragSourceIdx = -1;       // Index in the order array being dragged
static BOOL g_dragIsCollapsed = YES;    // Which list is being dragged
static int g_dragInsertIdx = -1;        // Insertion point (between rows)
static CGFloat g_dragMouseY = 0;        // Current mouse Y in view coords
static CGFloat g_dragListOriginY = 0;   // Y position where the list starts
static CGFloat g_dragRowH = 26;         // Row height for drag calculations

static const char *sectionDisplayName(OverlaySectionID sid) {
  switch (sid) {
    case kSectionFPS: return g_overlay_config.label_fps;
    case kSectionFrame: return g_overlay_config.label_frame;
    case kSectionCPU: return g_overlay_config.label_cpu;
    case kSectionGPU: return g_overlay_config.label_gpu;
    case kSectionANE: return g_overlay_config.label_ane;
    case kSectionMemory: return g_overlay_config.label_memory;
    case kSectionSwap: return g_overlay_config.label_swap;
    case kSectionPower: return g_overlay_config.label_power;
    case kSectionBandwidth: return g_overlay_config.label_bandwidth;
    case kSectionGPUFreq: return g_overlay_config.label_gpu_freq;
    case kSectionTemps: return g_overlay_config.label_temps;
    case kSectionThermal: return g_overlay_config.label_thermal;
    case kSectionFans: return g_overlay_config.label_fans;
    case kSectionNetwork: return g_overlay_config.label_network;
    default: return "?";
  }
}

static const char *sectionConfigName(OverlaySectionID sid) {
  switch (sid) {
    case kSectionFPS: return "fps";
    case kSectionFrame: return "frame";
    case kSectionCPU: return "cpu";
    case kSectionGPU: return "gpu";
    case kSectionANE: return "ane";
    case kSectionMemory: return "memory";
    case kSectionSwap: return "swap";
    case kSectionPower: return "power";
    case kSectionBandwidth: return "bandwidth";
    case kSectionGPUFreq: return "gpu_freq";
    case kSectionTemps: return "temps";
    case kSectionThermal: return "thermal";
    case kSectionFans: return "fans";
    case kSectionNetwork: return "network";
    default: return "";
  }
}

// Returns whether a section should be drawn based on --overlay-sections show flags.
static BOOL sectionShouldDraw(OverlaySectionID sid, overlay_config_t cfg) {
  switch (sid) {
    case kSectionCPU: return cfg.show_cpu;
    case kSectionGPU: return cfg.show_gpu;
    case kSectionANE: return cfg.show_ane;
    case kSectionMemory: return cfg.show_memory;
    case kSectionPower: return cfg.show_power;
    case kSectionTemps: return cfg.show_temps;
    case kSectionThermal: return cfg.show_thermals;
    case kSectionFans: return cfg.show_fans;
    case kSectionBandwidth: return cfg.show_bandwidth;
    case kSectionNetwork: return cfg.show_network;
    case kSectionGPUFreq: return cfg.show_gpu_freq;
    default: return YES;
  }
}

// Returns the number of rows a section contributes to height calculation.
static int sectionRowCount(OverlaySectionID sid, overlay_metrics_t metrics) {
  switch (sid) {
    case kSectionPower:
      return g_overlay_config.show_power ? 5 : 0;
    case kSectionSwap:
      return (metrics.swap_used_bytes > 0 && metrics.swap_total_bytes > 0) ? 1 : 0;
    case kSectionFans:
      return (g_overlay_config.show_fans && metrics.fan_count > 0) ? 1 : 0;
    case kSectionCPU: return g_overlay_config.show_cpu ? 1 : 0;
    case kSectionGPU: return g_overlay_config.show_gpu ? 1 : 0;
    case kSectionANE: return g_overlay_config.show_ane ? 1 : 0;
    case kSectionMemory: return g_overlay_config.show_memory ? 1 : 0;
    case kSectionTemps: return g_overlay_config.show_temps ? 1 : 0;
    case kSectionThermal: return g_overlay_config.show_thermals ? 1 : 0;
    case kSectionBandwidth: return g_overlay_config.show_bandwidth ? 1 : 0;
    case kSectionNetwork: return g_overlay_config.show_network ? 1 : 0;
    case kSectionGPUFreq: return g_overlay_config.show_gpu_freq ? 1 : 0;
    default: return 1; // FPS, Frame
  }
}

// All canonical sections for building the settings order arrays
static OverlaySectionID g_allCanonicalSections[] = {
  kSectionFPS, kSectionFrame, kSectionCPU, kSectionGPU, kSectionANE,
  kSectionMemory, kSectionSwap, kSectionPower, kSectionBandwidth,
  kSectionGPUFreq, kSectionTemps, kSectionThermal, kSectionFans, kSectionNetwork
};
static int g_nCanonicalSections = sizeof(g_allCanonicalSections) / sizeof(g_allCanonicalSections[0]);

// Initialize settings toggles and order arrays from current parsed section lists
static void initSettingsFromConfig(void) {
  memset(g_settingsCollapsed, 0, sizeof(g_settingsCollapsed));
  memset(g_settingsExpanded, 0, sizeof(g_settingsExpanded));
  for (int i = 0; i < g_collapsedCount; i++) {
    g_settingsCollapsed[g_collapsedSections[i]] = YES;
  }
  for (int i = 0; i < g_expandedCount; i++) {
    g_settingsExpanded[g_expandedSections[i]] = YES;
  }

  // Build order arrays: start with sections from the existing config (preserves user order),
  // then append any canonical sections not yet in the list.
  g_settingsCollapsedOrderCount = 0;
  BOOL collapsedSeen[kSectionCount] = {0};
  for (int i = 0; i < g_collapsedCount; i++) {
    g_settingsCollapsedOrder[g_settingsCollapsedOrderCount++] = g_collapsedSections[i];
    collapsedSeen[g_collapsedSections[i]] = YES;
  }
  for (int i = 0; i < g_nCanonicalSections; i++) {
    OverlaySectionID sid = g_allCanonicalSections[i];
    if (!collapsedSeen[sid]) {
      g_settingsCollapsedOrder[g_settingsCollapsedOrderCount++] = sid;
    }
  }

  g_settingsExpandedOrderCount = 0;
  BOOL expandedSeen[kSectionCount] = {0};
  for (int i = 0; i < g_expandedCount; i++) {
    g_settingsExpandedOrder[g_settingsExpandedOrderCount++] = g_expandedSections[i];
    expandedSeen[g_expandedSections[i]] = YES;
  }
  for (int i = 0; i < g_nCanonicalSections; i++) {
    OverlaySectionID sid = g_allCanonicalSections[i];
    if (!expandedSeen[sid]) {
      g_settingsExpandedOrder[g_settingsExpandedOrderCount++] = sid;
    }
  }

  g_settingsInited = YES;
}

// Save current settings toggles back to config.json
// Uses the drag-reordered g_settingsCollapsedOrder / g_settingsExpandedOrder
// arrays so user reordering is preserved.
static void saveSettingsToConfig(void) {
  // --- Rebuild collapsed_sections from the reordered settings array ---
  char collapsed[256] = {0};
  int cLen = 0;
  for (int i = 0; i < g_settingsCollapsedOrderCount; i++) {
    OverlaySectionID sid = g_settingsCollapsedOrder[i];
    if (g_settingsCollapsed[sid]) {
      const char *name = sectionConfigName(sid);
      if (cLen > 0) collapsed[cLen++] = ',';
      int nLen = (int)strlen(name);
      if (cLen + nLen < 255) { memcpy(collapsed + cLen, name, nLen); cLen += nLen; }
    }
  }
  collapsed[cLen] = '\0';

  // --- Rebuild expanded_order from the reordered settings array ---
  char expanded[512] = {0};
  int eLen = 0;
  for (int i = 0; i < g_settingsExpandedOrderCount; i++) {
    OverlaySectionID sid = g_settingsExpandedOrder[i];
    if (g_settingsExpanded[sid]) {
      const char *name = sectionConfigName(sid);
      if (eLen > 0) expanded[eLen++] = ',';
      int nLen = (int)strlen(name);
      if (eLen + nLen < 511) { memcpy(expanded + eLen, name, nLen); eLen += nLen; }
    }
  }
  expanded[eLen] = '\0';

  // Update the live config
  strncpy(g_overlay_config.collapsed_sections, collapsed, 255);
  g_overlay_config.collapsed_sections[255] = '\0';
  strncpy(g_overlay_config.expanded_order, expanded, 511);
  g_overlay_config.expanded_order[511] = '\0';
  parseSectionList(g_overlay_config.collapsed_sections, g_collapsedSections, &g_collapsedCount);
  parseSectionList(g_overlay_config.expanded_order, g_expandedSections, &g_expandedCount);

  NSString *configDirStr = nil;
  const char *xdg = getenv("XDG_CONFIG_HOME");
  if (xdg && xdg[0] == '/') {
    configDirStr =
        [[NSString stringWithUTF8String:xdg] stringByAppendingPathComponent:@"mactop"];
  } else {
    const char *home = getenv("HOME");
    if (!home)
      return;
    configDirStr = [[NSString stringWithUTF8String:home]
        stringByAppendingPathComponent:@".mactop"];
  }
  [[NSFileManager defaultManager] createDirectoryAtPath:configDirStr
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  NSString *configPathStr =
      [configDirStr stringByAppendingPathComponent:@"config.json"];

  NSData *existingData = [NSData dataWithContentsOfFile:configPathStr];
  NSMutableDictionary *config;
  if (existingData) {
    config = [NSJSONSerialization JSONObjectWithData:existingData options:NSJSONReadingMutableContainers error:nil];
    if (!config || ![config isKindOfClass:[NSDictionary class]]) {
      config = [NSMutableDictionary dictionary];
    }
  } else {
    config = [NSMutableDictionary dictionary];
  }

  // Build overlay section — use the order-preserved C strings we just built
  NSMutableArray *collapsedArr = [NSMutableArray array];
  NSMutableArray *expandedArr = [NSMutableArray array];
  parseSectionList(collapsed, g_collapsedSections, &g_collapsedCount);
  for (int i = 0; i < g_collapsedCount; i++)
    [collapsedArr addObject:[NSString stringWithUTF8String:sectionConfigName(g_collapsedSections[i])]];
  parseSectionList(expanded, g_expandedSections, &g_expandedCount);
  for (int i = 0; i < g_expandedCount; i++)
    [expandedArr addObject:[NSString stringWithUTF8String:sectionConfigName(g_expandedSections[i])]];

  NSMutableDictionary *overlayDict = [NSMutableDictionary dictionary];
  overlayDict[@"collapsed_sections"] = collapsedArr;
  overlayDict[@"expanded_order"] = expandedArr;
  overlayDict[@"opacity"] = @(g_overlay_config.opacity);
  overlayDict[@"theme"] =
      [NSString stringWithUTF8String:g_overlay_config.theme[0] ? g_overlay_config.theme : "glass"];
  overlayDict[@"style"] =
      [NSString stringWithUTF8String:g_overlay_config.style[0] ? g_overlay_config.style : "glass"];
  overlayDict[@"scale"] =
      [NSString stringWithUTF8String:g_overlay_config.scale[0] ? g_overlay_config.scale : "normal"];
  overlayDict[@"position"] =
      [NSString stringWithUTF8String:g_overlay_config.position[0] ? g_overlay_config.position : "top-left"];
  overlayDict[@"show_sparklines"] = @(g_overlay_config.show_sparklines != 0);
  overlayDict[@"show_header"] = @(g_overlay_config.show_header != 0);
  overlayDict[@"lock_position"] = @(g_overlay_config.lock_position != 0);
  config[@"overlay"] = overlayDict;

  NSData *jsonData = [NSJSONSerialization dataWithJSONObject:config
      options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
  if (jsonData) {
    [jsonData writeToFile:configPathStr atomically:YES];
  }
}

// Settings panel: hit rects for checkboxes (stored during drawRect, checked in mouseDown)
#define MAX_SETTINGS_ROWS 28
static NSRect g_settingsHitRects[MAX_SETTINGS_ROWS];
static int g_settingsHitSectionID[MAX_SETTINGS_ROWS]; // OverlaySectionID
static BOOL g_settingsHitIsCollapsed[MAX_SETTINGS_ROWS]; // true=collapsed toggle, false=expanded toggle
static int g_settingsHitCount = 0;
static NSRect g_settingsDoneRect = {0};

// Drag handle hit rects (≡ icon on the right of each row)
static NSRect g_dragHandleHitRects[MAX_SETTINGS_ROWS];
static int g_dragHandleHitSectionIdx[MAX_SETTINGS_ROWS]; // Index into g_settingsCollapsed/ExpandedOrder
static BOOL g_dragHandleHitIsCollapsed[MAX_SETTINGS_ROWS];
static int g_dragHandleHitCount = 0;

// Tracks the Y origin of collapsed and expanded lists in the settings panel
static CGFloat g_collapsedListOriginY = 0;
static CGFloat g_expandedListOriginY = 0;

static void pushSparkHistory(double *buf, double val) {
  memmove(buf, buf + 1, (OVERLAY_SPARKLINE_HISTORY - 1) * sizeof(double));
  buf[OVERLAY_SPARKLINE_HISTORY - 1] = val;
}

// ---------- FPS counter via CGDisplayStream ----------
// Counts actual display surface updates (real rendered frames), not VSync ticks.
// CGDisplayStream only fires when the WindowServer composites a new frame,
// so on a static desktop FPS will be low, while a game at 45fps shows ~45.
//
// We use dlsym to load CGDisplayStream functions at runtime because Apple
// marked them as unavailable in the macOS 15 SDK headers even though the
// symbols still exist in the CoreGraphics dylib and work fine at runtime.

#include <mach/mach_time.h>
#include <dlfcn.h>

// Opaque types
typedef void *CGDisplayStreamRef_t;
typedef void *CGDisplayStreamUpdateRef_t;
typedef void *IOSurfaceRef_t;

// Function pointer types matching CGDisplayStream API
typedef CGDisplayStreamRef_t (*CGDisplayStreamCreateWithDispatchQueue_fn)(
    CGDirectDisplayID, size_t, size_t, int32_t, CFDictionaryRef,
    dispatch_queue_t,
    void (^)(int status, uint64_t displayTime, IOSurfaceRef_t surface,
             CGDisplayStreamUpdateRef_t updateRef));
typedef int (*CGDisplayStreamStart_fn)(CGDisplayStreamRef_t);
typedef int (*CGDisplayStreamStop_fn)(CGDisplayStreamRef_t);
typedef size_t (*CGDisplayStreamUpdateGetDropCount_fn)(
    CGDisplayStreamUpdateRef_t);

// Loaded function pointers
static CGDisplayStreamCreateWithDispatchQueue_fn fn_CGDisplayStreamCreate =
    NULL;
static CGDisplayStreamStart_fn fn_CGDisplayStreamStart = NULL;
static CGDisplayStreamStop_fn fn_CGDisplayStreamStop = NULL;
static CGDisplayStreamUpdateGetDropCount_fn fn_CGDisplayStreamGetDrops = NULL;

// CGDisplayStream property keys (string constants)
static CFStringRef kMinFrameTime = NULL;
static CFStringRef kShowCursor = NULL;
static CFStringRef kQueueDepth = NULL;
static CFStringRef kSourceRect = NULL;

static bool loadCGDisplayStreamSymbols(void) {
  void *cg = dlopen(
      "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
      RTLD_LAZY);
  if (!cg)
    return false;

  fn_CGDisplayStreamCreate =
      (CGDisplayStreamCreateWithDispatchQueue_fn)dlsym(
          cg, "CGDisplayStreamCreateWithDispatchQueue");
  fn_CGDisplayStreamStart =
      (CGDisplayStreamStart_fn)dlsym(cg, "CGDisplayStreamStart");
  fn_CGDisplayStreamStop =
      (CGDisplayStreamStop_fn)dlsym(cg, "CGDisplayStreamStop");
  fn_CGDisplayStreamGetDrops =
      (CGDisplayStreamUpdateGetDropCount_fn)dlsym(
          cg, "CGDisplayStreamUpdateGetDropCount");

  // Load string constant symbols
  CFStringRef *pMinFrameTime =
      (CFStringRef *)dlsym(cg, "kCGDisplayStreamMinimumFrameTime");
  CFStringRef *pShowCursor =
      (CFStringRef *)dlsym(cg, "kCGDisplayStreamShowCursor");
  CFStringRef *pQueueDepth =
      (CFStringRef *)dlsym(cg, "kCGDisplayStreamQueueDepth");
  CFStringRef *pSourceRect =
      (CFStringRef *)dlsym(cg, "kCGDisplayStreamSourceRect");

  if (pMinFrameTime) kMinFrameTime = *pMinFrameTime;
  if (pShowCursor) kShowCursor = *pShowCursor;
  if (pQueueDepth) kQueueDepth = *pQueueDepth;
  if (pSourceRect) kSourceRect = *pSourceRect;

  // Don't dlclose — keep symbols alive
  return (fn_CGDisplayStreamCreate && fn_CGDisplayStreamStart &&
          fn_CGDisplayStreamStop && fn_CGDisplayStreamGetDrops && kMinFrameTime &&
          kShowCursor && kQueueDepth);
}

static CGDisplayStreamRef_t g_fpsStream = NULL;
static _Atomic uint32_t g_fpsFrameCount = 0;   // Completed frames this interval
static _Atomic uint32_t g_fpsDropCount = 0;     // Dropped frames this interval
static _Atomic uint32_t g_fpsValue = 0;         // Last computed FPS
static _Atomic uint32_t g_frameIntervalUs = 0;  // Frame interval in microseconds (×1000 for ms)
static dispatch_source_t g_fpsTimer = NULL;
static uint64_t g_fpsLastTimestamp = 0;
static BOOL g_fpsStreamFailed = NO;

static double machTimeToSeconds(uint64_t elapsed) {
  static mach_timebase_info_data_t sTimebase = {0};
  if (sTimebase.denom == 0) {
    mach_timebase_info(&sTimebase);
  }
  double nanos = (double)elapsed * sTimebase.numer / sTimebase.denom;
  return nanos / 1e9;
}

// Frame statuses
enum {
  kFrameStatusComplete = 0,
  kFrameStatusIdle = 1,
  kFrameStatusBlank = 2,
  kFrameStatusStopped = 3,
};

static void startFPSCounter(void) {
  if (!loadCGDisplayStreamSymbols()) {
    // CGDisplayStream not available — FPS feature silently disabled
    g_fpsStreamFailed = YES;
    return;
  }

  CGDirectDisplayID mainDisplay = CGMainDisplayID();

  // minimumFrameTime = 0 means "deliver as fast as possible"
  NSMutableDictionary *streamProps = [NSMutableDictionary dictionary];
  streamProps[(__bridge NSString *)kMinFrameTime] = @(0.0);
  streamProps[(__bridge NSString *)kShowCursor] = @(NO);
  streamProps[(__bridge NSString *)kQueueDepth] = @(1);

  dispatch_queue_t fpsQueue =
      dispatch_queue_create("com.mactop.fps", DISPATCH_QUEUE_SERIAL);

  // Capture a 16x16 region minimum scaling threshold check (bypass <16px hw faults)
  g_fpsStream = fn_CGDisplayStreamCreate(
      mainDisplay, 16, 16, 'BGRA', (__bridge CFDictionaryRef)streamProps,
      fpsQueue,
      ^(int status, uint64_t displayTime __attribute__((unused)),
        IOSurfaceRef_t frameSurface __attribute__((unused)),
        CGDisplayStreamUpdateRef_t updateRef) {
        if (status == kFrameStatusComplete) {
          atomic_fetch_add(&g_fpsFrameCount, 1);
          // Count dropped frames (frames WindowServer rendered but we missed)
          if (updateRef && fn_CGDisplayStreamGetDrops) {
            size_t dropped = fn_CGDisplayStreamGetDrops(updateRef);
            if (dropped > 0) {
              atomic_fetch_add(&g_fpsDropCount, (uint32_t)dropped);
            }
          }
        }
      });

  if (!g_fpsStream) {
    g_fpsStreamFailed = YES;
    return; // Stream creation failed — FPS silently unavailable
  }
  fn_CGDisplayStreamStart(g_fpsStream);

  g_fpsLastTimestamp = mach_absolute_time();

  // Timer fires every ~1s to snapshot FPS using actual elapsed time
  g_fpsTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                       dispatch_get_main_queue());
  dispatch_source_set_timer(g_fpsTimer,
                            dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                            NSEC_PER_SEC, NSEC_PER_SEC / 10);
  dispatch_source_set_event_handler(g_fpsTimer, ^{
    uint64_t now = mach_absolute_time();
    uint64_t elapsed = now - g_fpsLastTimestamp;
    double seconds = machTimeToSeconds(elapsed);
    g_fpsLastTimestamp = now;

    uint32_t completed = atomic_exchange(&g_fpsFrameCount, 0);
    uint32_t dropped = atomic_exchange(&g_fpsDropCount, 0);
    uint32_t totalFrames = completed + dropped;

    // Calculate FPS and frame interval from actual elapsed time
    uint32_t fps = 0;
    uint32_t intervalUs = 0;
    if (seconds > 0.1 && totalFrames > 0) {
      fps = (uint32_t)(totalFrames / seconds + 0.5);
      // Average frame interval in microseconds for sub-ms precision
      intervalUs = (uint32_t)(seconds * 1e6 / totalFrames + 0.5);
    }
    atomic_store(&g_fpsValue, fps);
    atomic_store(&g_frameIntervalUs, intervalUs);
  });
  dispatch_resume(g_fpsTimer);
}

static void stopFPSCounter(void) {
  if (g_fpsStream && fn_CGDisplayStreamStop) {
    fn_CGDisplayStreamStop(g_fpsStream);
    CFRelease(g_fpsStream);
    g_fpsStream = NULL;
  }
  if (g_fpsTimer) {
    dispatch_source_cancel(g_fpsTimer);
    g_fpsTimer = NULL;
  }
}

// ---------- Forward declarations ----------

void updateOverlayMetrics(overlay_metrics_t *m);

@class OverlayContentView;
@class OverlayWindow;

static OverlayWindow *g_overlayWindow = nil;
static OverlayContentView *g_contentView = nil;

// ---------- Color helpers ----------

static const char *const kThemeIds[6] = {
    "glass", "matrix", "cyan", "amber", "rose", "mono"};
static const char *const kThemeLabels[6] = {
    "Glass", "Matrix", "Cyan", "Amber", "Rose", "Mono"};
static const char *const kStyleIds[2] = {"glass", "solid"};
static const char *const kStyleLabels[2] = {"Glass", "Solid"};
static const char *const kScaleIds[3] = {"compact", "normal", "large"};
static const char *const kScaleLabels[3] = {"Compact", "Normal", "Large"};
static const char *const kPosIds[4] = {
    "top-left", "top-right", "bottom-left", "bottom-right"};
static const char *const kPosLabels[4] = {"TL", "TR", "BL", "BR"};

static NSColor *overlaySwatchColor(int idx) {
  switch (idx) {
  case 0:
    return [NSColor colorWithSRGBRed:0.32 green:0.65 blue:1.0 alpha:1.0];
  case 1:
    return [NSColor colorWithSRGBRed:0.15 green:1.0 blue:0.30 alpha:1.0];
  case 2:
    return [NSColor colorWithSRGBRed:0.20 green:0.90 blue:1.0 alpha:1.0];
  case 3:
    return [NSColor colorWithSRGBRed:1.0 green:0.72 blue:0.20 alpha:1.0];
  case 4:
    return [NSColor colorWithSRGBRed:1.0 green:0.42 blue:0.58 alpha:1.0];
  default:
    return [NSColor colorWithWhite:0.88 alpha:1.0];
  }
}

static int overlayThemeIndex(void) {
  for (int i = 0; i < 6; i++) {
    if (strcmp(g_overlay_config.theme, kThemeIds[i]) == 0)
      return i;
  }
  return 0;
}

static BOOL overlayIsGlassStyle(void) {
  return strcmp(g_overlay_config.style, "solid") != 0;
}

static CGFloat overlayScaleFactor(void) {
  if (strcmp(g_overlay_config.scale, "compact") == 0)
    return 0.86;
  if (strcmp(g_overlay_config.scale, "large") == 0)
    return 1.14;
  return 1.0;
}

static CGFloat overlayTargetWidth(void) {
  if (strcmp(g_overlay_config.scale, "compact") == 0)
    return 370;
  if (strcmp(g_overlay_config.scale, "large") == 0)
    return 486;
  return 424;
}

static NSColor *overlayNeonGreen(void) {
  switch (overlayThemeIndex()) {
  case 0:
    return [NSColor colorWithSRGBRed:0.95 green:0.96 blue:0.98 alpha:0.96];
  case 1:
    return [NSColor colorWithSRGBRed:0.15 green:1.0 blue:0.30 alpha:1.0];
  case 2:
    return [NSColor colorWithSRGBRed:0.22 green:0.92 blue:1.0 alpha:1.0];
  case 3:
    return [NSColor colorWithSRGBRed:1.0 green:0.75 blue:0.24 alpha:1.0];
  case 4:
    return [NSColor colorWithSRGBRed:1.0 green:0.48 blue:0.62 alpha:1.0];
  default:
    return [NSColor colorWithWhite:0.93 alpha:1.0];
  }
}
static NSColor *overlayAccentPrimary(void) {
  int idx = overlayThemeIndex();
  if (idx == 0)
    return [NSColor colorWithSRGBRed:0.32 green:0.65 blue:1.0 alpha:1.0];
  return overlaySwatchColor(idx);
}
static NSColor *overlayAccentGreen(void) {
  if (overlayThemeIndex() == 0)
    return [NSColor colorWithSRGBRed:0.24 green:0.84 blue:0.46 alpha:1.0];
  if (overlayThemeIndex() == 5)
    return [NSColor colorWithWhite:0.86 alpha:1.0];
  return [NSColor colorWithSRGBRed:0.18 green:0.92 blue:0.38 alpha:1.0];
}
static NSColor *overlayAccentOrange(void) {
  if (overlayThemeIndex() == 5)
    return [NSColor colorWithWhite:0.72 alpha:1.0];
  return [NSColor colorWithSRGBRed:1.0 green:0.60 blue:0.18 alpha:1.0];
}
static NSColor *overlayAccentCyan(void) {
  if (overlayThemeIndex() == 5)
    return [NSColor colorWithWhite:0.80 alpha:1.0];
  return [NSColor colorWithSRGBRed:0.16 green:0.84 blue:0.78 alpha:1.0];
}
static NSColor *overlayAccentPurple(void) {
  if (overlayThemeIndex() == 5)
    return [NSColor colorWithWhite:0.66 alpha:1.0];
  return [NSColor colorWithSRGBRed:0.66 green:0.52 blue:1.0 alpha:1.0];
}
static NSColor *overlayAccentRed(void) {
  return [NSColor colorWithSRGBRed:1.0 green:0.32 blue:0.28 alpha:1.0];
}
static NSColor *overlayAccentYellow(void) {
  if (overlayThemeIndex() == 5)
    return [NSColor colorWithWhite:0.88 alpha:1.0];
  return [NSColor colorWithSRGBRed:1.0 green:0.84 blue:0.24 alpha:1.0];
}
static NSColor *overlayAccentBlue(void) {
  if (overlayThemeIndex() == 5)
    return [NSColor colorWithWhite:0.76 alpha:1.0];
  return [NSColor colorWithSRGBRed:0.32 green:0.65 blue:1.0 alpha:1.0];
}
static NSColor *overlayDimText(void) {
  switch (overlayThemeIndex()) {
  case 0:
    return [NSColor colorWithWhite:0.72 alpha:0.90];
  case 1:
    return [NSColor colorWithSRGBRed:0.10 green:0.75 blue:0.22 alpha:1.0];
  case 2:
    return [NSColor colorWithSRGBRed:0.16 green:0.68 blue:0.78 alpha:1.0];
  case 3:
    return [NSColor colorWithSRGBRed:0.78 green:0.58 blue:0.18 alpha:1.0];
  case 4:
    return [NSColor colorWithSRGBRed:0.78 green:0.38 blue:0.50 alpha:1.0];
  default:
    return [NSColor colorWithWhite:0.58 alpha:1.0];
  }
}
static NSColor *overlayBrightText(void) {
  return overlayNeonGreen();
}

static void applyOverlayAppearance(void) {
  if (!g_overlayWindow)
    return;
  NSWindow *win = (NSWindow *)g_overlayWindow;
  win.alphaValue = g_overlay_config.opacity;
  BOOL glass = overlayIsGlassStyle();
  if (g_bgEffectView) {
    g_bgEffectView.state = glass ? NSVisualEffectStateActive
                                 : NSVisualEffectStateInactive;
    g_bgEffectView.layer.cornerRadius = 16.0;
    g_bgEffectView.layer.borderWidth = 1.0;
    NSColor *border =
        (overlayThemeIndex() == 0)
            ? [NSColor colorWithWhite:1.0 alpha:glass ? 0.18 : 0.12]
            : [overlayAccentPrimary() colorWithAlphaComponent:glass ? 0.34 : 0.28];
    g_bgEffectView.layer.borderColor = [border CGColor];
  }
  if (g_bgTintView) {
    NSColor *fill =
        glass ? [NSColor colorWithSRGBRed:0.06 green:0.06 blue:0.08 alpha:0.34]
              : [NSColor colorWithSRGBRed:0.05 green:0.05 blue:0.07 alpha:0.94];
    g_bgTintView.layer.backgroundColor = [fill CGColor];
  }
}

static void snapOverlayToPosition(void) {
  if (!g_overlayWindow)
    return;
  NSWindow *win = (NSWindow *)g_overlayWindow;
  NSScreen *screen = win.screen ?: [NSScreen mainScreen];
  NSRect sf = screen.visibleFrame;
  NSRect frame = win.frame;
  CGFloat pad = 16.0;
  if (strcmp(g_overlay_config.position, "top-right") == 0) {
    frame.origin.x = NSMaxX(sf) - frame.size.width - pad;
    frame.origin.y = NSMaxY(sf) - frame.size.height - pad;
  } else if (strcmp(g_overlay_config.position, "bottom-left") == 0) {
    frame.origin.x = NSMinX(sf) + pad;
    frame.origin.y = NSMinY(sf) + pad;
  } else if (strcmp(g_overlay_config.position, "bottom-right") == 0) {
    frame.origin.x = NSMaxX(sf) - frame.size.width - pad;
    frame.origin.y = NSMinY(sf) + pad;
  } else {
    frame.origin.x = NSMinX(sf) + pad;
    frame.origin.y = NSMaxY(sf) - frame.size.height - pad;
  }
  [win setFrameOrigin:frame.origin];
}

static void resetOverlayDefaults(void) {
  g_overlay_config.opacity = 0.88;
  strlcpy(g_overlay_config.theme, "glass", sizeof(g_overlay_config.theme));
  strlcpy(g_overlay_config.style, "glass", sizeof(g_overlay_config.style));
  strlcpy(g_overlay_config.scale, "normal", sizeof(g_overlay_config.scale));
  strlcpy(g_overlay_config.position, "top-left",
          sizeof(g_overlay_config.position));
  g_overlay_config.show_sparklines = 1;
  g_overlay_config.show_header = 1;
  g_overlay_config.lock_position = 0;
  strlcpy(g_overlay_config.collapsed_sections, "fps,frame,cpu,gpu,memory",
          sizeof(g_overlay_config.collapsed_sections));
  strlcpy(g_overlay_config.expanded_order,
          "fps,frame,cpu,gpu,ane,memory,swap,power,bandwidth,gpu_freq,temps,"
          "thermal,fans,network",
          sizeof(g_overlay_config.expanded_order));
  parseSectionList(g_overlay_config.collapsed_sections, g_collapsedSections,
                   &g_collapsedCount);
  parseSectionList(g_overlay_config.expanded_order, g_expandedSections,
                   &g_expandedCount);
  initSettingsFromConfig();
  applyOverlayAppearance();
  snapOverlayToPosition();
}

static NSImage *overlaySymbol(NSString *name, CGFloat pt, NSColor *tint) {
  if (@available(macOS 11.0, *)) {
    NSImage *img = [NSImage imageWithSystemSymbolName:name
                             accessibilityDescription:nil];
    if (!img)
      return nil;
    NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration
        configurationWithPointSize:pt
                            weight:NSFontWeightMedium];
    img = [img imageWithSymbolConfiguration:cfg];
    if (tint) {
      if (@available(macOS 12.0, *)) {
        img = [img imageWithSymbolConfiguration:
                       [NSImageSymbolConfiguration
                           configurationWithHierarchicalColor:tint]];
      }
    }
    return img;
  }
  return nil;
}

// ---------- Throughput formatter ----------

static NSString *formatOverlayThroughput(double bps) {
  if (bps < 1024.0)
    return [NSString stringWithFormat:@"%.0fB/s", bps];
  if (bps < 1024.0 * 1024.0)
    return [NSString stringWithFormat:@"%.1fKB/s", bps / 1024.0];
  if (bps < 1024.0 * 1024.0 * 1024.0)
    return [NSString stringWithFormat:@"%.1fMB/s", bps / (1024.0 * 1024.0)];
  return [NSString
      stringWithFormat:@"%.2fGB/s", bps / (1024.0 * 1024.0 * 1024.0)];
}

// ---------- Color for percentage ----------

static NSColor *colorForPercent(double pct) {
  if (pct >= 80.0)
    return overlayAccentRed();
  if (pct >= 50.0)
    return overlayAccentYellow();
  return overlayAccentGreen();
}

// ---------- Custom NSWindow subclass ----------

@interface OverlayWindow : NSWindow
@end

@implementation OverlayWindow

- (BOOL)canBecomeKeyWindow {
  return NO;
}
- (BOOL)canBecomeMainWindow {
  return NO;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
  return NSDragOperationNone;
}

@end

// ---------- Content view ----------

static NSInteger g_opacityFlashCountdown = 0; // Show opacity indicator for N frames

@interface OverlayContentView : NSView
@property(nonatomic) BOOL dragging;
@property(nonatomic) NSPoint dragStart;
@property(nonatomic) NSPoint windowStart;
@end

@implementation OverlayContentView

- (BOOL)isFlipped {
  return YES;
}

// Allow dragging the window by dragging anywhere on the overlay
- (void)mouseDown:(NSEvent *)event {
  NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];

  // Gear icon click — toggle settings panel
  if (NSPointInRect(pt, g_gearHitRect)) {
    if (!g_settingsInited) initSettingsFromConfig();
    g_showSettings = !g_showSettings;
    updateOverlayMetrics(&g_overlay_metrics);
    return;
  }

  if (g_showSettings) {
    if (NSPointInRect(pt, g_settingsDoneRect)) {
      saveSettingsToConfig();
      g_showSettings = NO;
      updateOverlayMetrics(&g_overlay_metrics);
      return;
    }
    if (NSPointInRect(pt, g_settingsResetRect)) {
      resetOverlayDefaults();
      saveSettingsToConfig();
      updateOverlayMetrics(&g_overlay_metrics);
      return;
    }
    for (int i = 0; i < 6; i++) {
      if (NSPointInRect(pt, g_themePillRects[i])) {
        strlcpy(g_overlay_config.theme, kThemeIds[i],
                sizeof(g_overlay_config.theme));
        applyOverlayAppearance();
        saveSettingsToConfig();
        [self setNeedsDisplay:YES];
        return;
      }
    }
    for (int i = 0; i < 2; i++) {
      if (NSPointInRect(pt, g_stylePillRects[i])) {
        strlcpy(g_overlay_config.style, kStyleIds[i],
                sizeof(g_overlay_config.style));
        applyOverlayAppearance();
        saveSettingsToConfig();
        [self setNeedsDisplay:YES];
        return;
      }
    }
    for (int i = 0; i < 3; i++) {
      if (NSPointInRect(pt, g_scalePillRects[i])) {
        strlcpy(g_overlay_config.scale, kScaleIds[i],
                sizeof(g_overlay_config.scale));
        saveSettingsToConfig();
        updateOverlayMetrics(&g_overlay_metrics);
        return;
      }
    }
    for (int i = 0; i < 4; i++) {
      if (NSPointInRect(pt, g_posPillRects[i])) {
        strlcpy(g_overlay_config.position, kPosIds[i],
                sizeof(g_overlay_config.position));
        snapOverlayToPosition();
        saveSettingsToConfig();
        [self setNeedsDisplay:YES];
        return;
      }
    }
    if (NSPointInRect(pt, NSInsetRect(g_opacityBarRect, -4, -6))) {
      g_opacityDragging = YES;
      CGFloat frac =
          (pt.x - g_opacityBarRect.origin.x) / MAX(1.0, g_opacityBarRect.size.width);
      CGFloat op = 0.15 + MIN(1.0, MAX(0.0, frac)) * 0.85;
      g_overlay_config.opacity = op;
      applyOverlayAppearance();
      [self setNeedsDisplay:YES];
      return;
    }
    if (NSPointInRect(pt, g_sparkToggleRect)) {
      g_overlay_config.show_sparklines = !g_overlay_config.show_sparklines;
      saveSettingsToConfig();
      [self setNeedsDisplay:YES];
      return;
    }
    if (NSPointInRect(pt, g_headerToggleRect)) {
      g_overlay_config.show_header = !g_overlay_config.show_header;
      saveSettingsToConfig();
      [self setNeedsDisplay:YES];
      return;
    }
    for (int i = 0; i < 2; i++) {
      if (NSPointInRect(pt, g_settingsTabRects[i])) {
        g_settingsTab = i;
        [self setNeedsDisplay:YES];
        return;
      }
    }
    for (int i = 0; i < g_dragHandleHitCount; i++) {
      if (NSPointInRect(pt, g_dragHandleHitRects[i])) {
        g_dragActive = YES;
        g_dragSourceIdx = g_dragHandleHitSectionIdx[i];
        g_dragIsCollapsed = g_dragHandleHitIsCollapsed[i];
        g_dragInsertIdx = g_dragSourceIdx;
        g_dragMouseY = pt.y;
        g_dragListOriginY =
            g_dragIsCollapsed ? g_collapsedListOriginY : g_expandedListOriginY;
        [self setNeedsDisplay:YES];
        return;
      }
    }
    for (int i = 0; i < g_settingsHitCount; i++) {
      if (NSPointInRect(pt, g_settingsHitRects[i])) {
        OverlaySectionID sid = (OverlaySectionID)g_settingsHitSectionID[i];
        if (g_settingsHitIsCollapsed[i]) {
          g_settingsCollapsed[sid] = !g_settingsCollapsed[sid];
        } else {
          g_settingsExpanded[sid] = !g_settingsExpanded[sid];
        }
        [self setNeedsDisplay:YES];
        return;
      }
    }
    return;
  }

  // Toggle expand/collapse chevron
  NSRect toggleRect = NSMakeRect(self.bounds.size.width / 2.0 - 40, self.bounds.size.height - 35, 80, 35);
  if (NSPointInRect(pt, toggleRect)) {
    g_overlay_expanded = !g_overlay_expanded;
    updateOverlayMetrics(&g_overlay_metrics);
    return;
  }

  if (g_overlay_config.lock_position != 0)
    return;

  self.dragStart = [NSEvent mouseLocation];
  self.windowStart = self.window.frame.origin;
  self.dragging = YES;
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
  NSMenu *menu = [[NSMenu alloc] initWithTitle:@"mactop"];
  NSMenuItem *expItem = [[NSMenuItem alloc]
      initWithTitle:g_overlay_expanded ? localize(@"Overlay_CollapsedMode")
                                       : localize(@"Overlay_ExpandedMode")
             action:@selector(ctxToggleExpand:)
      keyEquivalent:@""];
  expItem.target = self;
  [menu addItem:expItem];

  NSMenuItem *setItem = [[NSMenuItem alloc]
      initWithTitle:localize(@"Menu_Settings")
             action:@selector(ctxToggleSettings:)
      keyEquivalent:@""];
  setItem.target = self;
  [menu addItem:setItem];

  NSMenuItem *lockItem = [[NSMenuItem alloc]
      initWithTitle:localize(@"Overlay_LockPosition")
             action:@selector(ctxToggleLock:)
      keyEquivalent:@""];
  lockItem.target = self;
  lockItem.state = g_overlay_config.lock_position ? NSControlStateValueOn
                                                  : NSControlStateValueOff;
  [menu addItem:lockItem];

  [menu addItem:[NSMenuItem separatorItem]];

  NSMenuItem *themeRoot = [[NSMenuItem alloc]
      initWithTitle:localize(@"Overlay_Theme")
             action:nil
      keyEquivalent:@""];
  NSMenu *themeMenu = [[NSMenu alloc] initWithTitle:localize(@"Overlay_Theme")];
  int curTheme = overlayThemeIndex();
  for (int i = 0; i < 6; i++) {
    NSMenuItem *it = [[NSMenuItem alloc]
        initWithTitle:[NSString stringWithUTF8String:kThemeLabels[i]]
               action:@selector(ctxSelectTheme:)
        keyEquivalent:@""];
    it.target = self;
    it.tag = i;
    it.state = (i == curTheme) ? NSControlStateValueOn : NSControlStateValueOff;
    [themeMenu addItem:it];
  }
  themeRoot.submenu = themeMenu;
  [menu addItem:themeRoot];

  NSMenuItem *styleRoot = [[NSMenuItem alloc]
      initWithTitle:localize(@"Overlay_Style")
             action:nil
      keyEquivalent:@""];
  NSMenu *styleMenu = [[NSMenu alloc] initWithTitle:localize(@"Overlay_Style")];
  for (int i = 0; i < 2; i++) {
    NSMenuItem *it = [[NSMenuItem alloc]
        initWithTitle:[NSString stringWithUTF8String:kStyleLabels[i]]
               action:@selector(ctxSelectStyle:)
        keyEquivalent:@""];
    it.target = self;
    it.tag = i;
    BOOL active = (strcmp(g_overlay_config.style, kStyleIds[i]) == 0) ||
                  (i == 0 && g_overlay_config.style[0] == '\0');
    it.state = active ? NSControlStateValueOn : NSControlStateValueOff;
    [styleMenu addItem:it];
  }
  styleRoot.submenu = styleMenu;
  [menu addItem:styleRoot];

  NSMenuItem *scaleRoot = [[NSMenuItem alloc]
      initWithTitle:localize(@"Overlay_Scale")
             action:nil
      keyEquivalent:@""];
  NSMenu *scaleMenu = [[NSMenu alloc] initWithTitle:localize(@"Overlay_Scale")];
  for (int i = 0; i < 3; i++) {
    NSMenuItem *it = [[NSMenuItem alloc]
        initWithTitle:[NSString stringWithUTF8String:kScaleLabels[i]]
               action:@selector(ctxSelectScale:)
        keyEquivalent:@""];
    it.target = self;
    it.tag = i;
    BOOL active = (strcmp(g_overlay_config.scale, kScaleIds[i]) == 0) ||
                  (i == 1 && g_overlay_config.scale[0] == '\0');
    it.state = active ? NSControlStateValueOn : NSControlStateValueOff;
    [scaleMenu addItem:it];
  }
  scaleRoot.submenu = scaleMenu;
  [menu addItem:scaleRoot];

  NSMenuItem *posRoot = [[NSMenuItem alloc]
      initWithTitle:localize(@"Overlay_Position")
             action:nil
      keyEquivalent:@""];
  NSMenu *posMenu = [[NSMenu alloc] initWithTitle:localize(@"Overlay_Position")];
  NSArray<NSString *> *posNames =
      @[ @"Top Left", @"Top Right", @"Bottom Left", @"Bottom Right" ];
  for (int i = 0; i < 4; i++) {
    NSMenuItem *it = [[NSMenuItem alloc]
        initWithTitle:posNames[i]
               action:@selector(ctxSelectPosition:)
        keyEquivalent:@""];
    it.target = self;
    it.tag = i;
    BOOL active = (strcmp(g_overlay_config.position, kPosIds[i]) == 0) ||
                  (i == 0 && g_overlay_config.position[0] == '\0');
    it.state = active ? NSControlStateValueOn : NSControlStateValueOff;
    [posMenu addItem:it];
  }
  posRoot.submenu = posMenu;
  [menu addItem:posRoot];

  [menu addItem:[NSMenuItem separatorItem]];

  NSMenuItem *quitItem = [[NSMenuItem alloc]
      initWithTitle:localize(@"Menu_Quit")
             action:@selector(ctxQuitOverlay:)
      keyEquivalent:@""];
  quitItem.target = self;
  [menu addItem:quitItem];
  return menu;
}

- (void)ctxToggleExpand:(id)sender {
  g_overlay_expanded = !g_overlay_expanded;
  updateOverlayMetrics(&g_overlay_metrics);
}

- (void)ctxToggleSettings:(id)sender {
  if (!g_settingsInited)
    initSettingsFromConfig();
  g_showSettings = !g_showSettings;
  updateOverlayMetrics(&g_overlay_metrics);
}

- (void)ctxToggleLock:(id)sender {
  g_overlay_config.lock_position = !g_overlay_config.lock_position;
  saveSettingsToConfig();
  [self setNeedsDisplay:YES];
}

- (void)ctxSelectTheme:(NSMenuItem *)sender {
  int i = (int)sender.tag;
  if (i >= 0 && i < 6) {
    strlcpy(g_overlay_config.theme, kThemeIds[i],
            sizeof(g_overlay_config.theme));
    applyOverlayAppearance();
    saveSettingsToConfig();
    [self setNeedsDisplay:YES];
  }
}

- (void)ctxSelectStyle:(NSMenuItem *)sender {
  int i = (int)sender.tag;
  if (i >= 0 && i < 2) {
    strlcpy(g_overlay_config.style, kStyleIds[i],
            sizeof(g_overlay_config.style));
    applyOverlayAppearance();
    saveSettingsToConfig();
    [self setNeedsDisplay:YES];
  }
}

- (void)ctxSelectScale:(NSMenuItem *)sender {
  int i = (int)sender.tag;
  if (i >= 0 && i < 3) {
    strlcpy(g_overlay_config.scale, kScaleIds[i],
            sizeof(g_overlay_config.scale));
    saveSettingsToConfig();
    updateOverlayMetrics(&g_overlay_metrics);
  }
}

- (void)ctxSelectPosition:(NSMenuItem *)sender {
  int i = (int)sender.tag;
  if (i >= 0 && i < 4) {
    strlcpy(g_overlay_config.position, kPosIds[i],
            sizeof(g_overlay_config.position));
    snapOverlayToPosition();
    saveSettingsToConfig();
    [self setNeedsDisplay:YES];
  }
}

- (void)ctxQuitOverlay:(id)sender {
  [NSApp terminate:nil];
}

- (void)mouseDragged:(NSEvent *)event {
  if (g_opacityDragging) {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat frac = (pt.x - g_opacityBarRect.origin.x) /
                   MAX(1.0, g_opacityBarRect.size.width);
    CGFloat op = 0.15 + MIN(1.0, MAX(0.0, frac)) * 0.85;
    g_overlay_config.opacity = op;
    applyOverlayAppearance();
    [self setNeedsDisplay:YES];
    return;
  }
  if (g_dragActive) {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    g_dragMouseY = pt.y;

    // Calculate insertion index based on mouse Y position
    int count = g_dragIsCollapsed ? g_settingsCollapsedOrderCount : g_settingsExpandedOrderCount;
    CGFloat listY = g_dragIsCollapsed ? g_collapsedListOriginY : g_expandedListOriginY;
    CGFloat relY = pt.y - listY;
    int insertIdx = (int)(relY / g_dragRowH + 0.5);
    if (insertIdx < 0) insertIdx = 0;
    if (insertIdx > count) insertIdx = count;
    g_dragInsertIdx = insertIdx;

    [self setNeedsDisplay:YES];
    return;
  }

  if (!self.dragging)
    return;
  NSPoint current = [NSEvent mouseLocation];
  CGFloat dx = current.x - self.dragStart.x;
  CGFloat dy = current.y - self.dragStart.y;
  NSPoint newOrigin =
      NSMakePoint(self.windowStart.x + dx, self.windowStart.y + dy);
  [self.window setFrameOrigin:newOrigin];
}

- (void)mouseUp:(NSEvent *)event {
  if (g_opacityDragging) {
    g_opacityDragging = NO;
    saveSettingsToConfig();
    return;
  }
  if (g_dragActive) {
    // Perform the reorder
    OverlaySectionID *order;
    int *count;
    if (g_dragIsCollapsed) {
      order = g_settingsCollapsedOrder;
      count = &g_settingsCollapsedOrderCount;
    } else {
      order = g_settingsExpandedOrder;
      count = &g_settingsExpandedOrderCount;
    }

    int src = g_dragSourceIdx;
    int dst = g_dragInsertIdx;
    if (src >= 0 && src < *count && dst >= 0 && dst <= *count && src != dst) {
      // Remove the source item
      OverlaySectionID moving = order[src];
      // Adjust destination if it's after the source
      if (dst > src) dst--;
      // Shift elements
      for (int i = src; i < *count - 1; i++) {
        order[i] = order[i + 1];
      }
      // Insert at destination
      for (int i = *count - 1; i > dst; i--) {
        order[i] = order[i - 1];
      }
      order[dst] = moving;
    }

    g_dragActive = NO;
    g_dragSourceIdx = -1;
    g_dragInsertIdx = -1;
    [self setNeedsDisplay:YES];
    return;
  }
  self.dragging = NO;
}

// Scroll wheel adjusts opacity
- (void)scrollWheel:(NSEvent *)event {
  CGFloat delta = event.scrollingDeltaY * 0.01;
  CGFloat newOpacity = self.window.alphaValue + delta;
  if (newOpacity < 0.15) newOpacity = 0.15;
  if (newOpacity > 1.0) newOpacity = 1.0;
  self.window.alphaValue = newOpacity;
  g_overlay_config.opacity = newOpacity;
  g_opacityFlashCountdown = 30; // Show indicator for ~30 frames
  [self setNeedsDisplay:YES];
}

// ---------- Drawing ----------

static void drawMiniSparkline(double *data, int count, CGFloat x, CGFloat y,
                              CGFloat w, CGFloat h, NSColor *color,
                              double maxVal) {
  if (count < 2)
    return;

  if (maxVal <= 0) maxVal = 100.0;
  NSBezierPath *fill = [NSBezierPath bezierPath];
  [fill moveToPoint:NSMakePoint(x, y + h)];

  for (int i = 0; i < count; i++) {
    CGFloat px = x + ((CGFloat)i / (CGFloat)(count - 1)) * w;
    CGFloat val = data[i];
    if (val < 0) val = 0;
    if (val > maxVal) val = maxVal;
    CGFloat py = y + h - (val / maxVal) * h;
    [fill lineToPoint:NSMakePoint(px, py)];
  }

  [fill lineToPoint:NSMakePoint(x + w, y + h)];
  [fill closePath];

  [[color colorWithAlphaComponent:0.25] set];
  [fill fill];

  // Draw line on top
  NSBezierPath *line = [NSBezierPath bezierPath];
  for (int i = 0; i < count; i++) {
    CGFloat px = x + ((CGFloat)i / (CGFloat)(count - 1)) * w;
    CGFloat val = data[i];
    if (val < 0) val = 0;
    if (val > maxVal) val = maxVal;
    CGFloat py = y + h - (val / maxVal) * h;
    if (i == 0)
      [line moveToPoint:NSMakePoint(px, py)];
    else
      [line lineToPoint:NSMakePoint(px, py)];
  }
  [line setLineWidth:1.5];
  [[color colorWithAlphaComponent:0.9] set];
  [line stroke];
}

static void drawMiniBar(CGFloat x, CGFloat y, CGFloat w, CGFloat h,
                        double pct, NSColor *color) {
  CGFloat radius = h / 2.0;

  // Track
  [[NSColor colorWithWhite:1.0 alpha:0.08] set];
  NSBezierPath *track =
      [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, w, h)
                                      xRadius:radius
                                      yRadius:radius];
  [track fill];

  // Fill
  CGFloat fillW = (pct / 100.0) * w;
  if (fillW < 1.0 && pct > 0)
    fillW = 1.0;
  if (fillW > 0) {
    [color set];
    NSBezierPath *bar = [NSBezierPath
        bezierPathWithRoundedRect:NSMakeRect(x, y, fillW, h)
                          xRadius:radius
                          yRadius:radius];
    [bar fill];
  }
}

- (void)drawRect:(NSRect)dirtyRect {
  [super drawRect:dirtyRect];

  overlay_metrics_t m = g_overlay_metrics;
  overlay_config_t cfg = g_overlay_config;

  CGFloat W = self.bounds.size.width;
  CGFloat sc = overlayScaleFactor();
  CGFloat padX = round(14 * sc);
  CGFloat contentW = W - padX * 2;
  __block CGFloat y = round(14 * sc);

  NSFont *subHeaderFont =
      [NSFont systemFontOfSize:round(13 * sc) weight:NSFontWeightMedium];
  NSFont *labelFont =
      [NSFont monospacedDigitSystemFontOfSize:round(14.5 * sc)
                                       weight:NSFontWeightMedium];
  NSFont *valueFont =
      [NSFont monospacedDigitSystemFontOfSize:round(14.5 * sc)
                                       weight:NSFontWeightBold];
  NSFont *smallFont =
      [NSFont monospacedDigitSystemFontOfSize:round(12 * sc)
                                       weight:NSFontWeightMedium];

  NSDictionary *subHeaderAttrs = @{
    NSFontAttributeName : subHeaderFont,
    NSForegroundColorAttributeName : overlayDimText()
  };
  NSDictionary *labelAttrs = @{
    NSFontAttributeName : labelFont,
    NSForegroundColorAttributeName : overlayNeonGreen()
  };
  NSDictionary *smallAttrs = @{
    NSFontAttributeName : smallFont,
    NSForegroundColorAttributeName : overlayDimText()
  };

  BOOL showHeader = g_showSettings || cfg.show_header != 0;
  if (showHeader) {
    NSString *title = @"mactop";
    NSDictionary *titleAttrs = @{
      NSFontAttributeName :
          [NSFont systemFontOfSize:round(16 * sc) weight:NSFontWeightHeavy],
      NSForegroundColorAttributeName : overlayAccentPrimary()
    };
    NSSize titleSize = [title sizeWithAttributes:titleAttrs];
    [title drawAtPoint:NSMakePoint(padX, y) withAttributes:titleAttrs];

    NSString *dot = @"·";
    NSDictionary *dotAttrs = @{
      NSFontAttributeName :
          [NSFont systemFontOfSize:round(14 * sc) weight:NSFontWeightRegular],
      NSForegroundColorAttributeName : [NSColor colorWithWhite:0.55 alpha:0.9]
    };
    NSSize dotSize = [dot sizeWithAttributes:dotAttrs];
    [dot drawAtPoint:NSMakePoint(padX + titleSize.width + 6, y + 1.0)
        withAttributes:dotAttrs];

    NSString *modelName = [NSString stringWithUTF8String:m.model_name];
    if (modelName.length == 0)
      modelName = localize(@"Menu_AppleSilicon");
    [modelName drawAtPoint:NSMakePoint(padX + titleSize.width + 6 +
                                           dotSize.width + 6,
                                       y + 1.5)
            withAttributes:subHeaderAttrs];
  }

  {
    CGFloat pillW = 26, pillH = 24;
    CGFloat gearX = padX + contentW - pillW;
    CGFloat gearY = showHeader ? (y - 2) : (y - 4);
    NSRect gearPill = NSMakeRect(gearX, gearY, pillW, pillH);
    g_gearHitRect = NSInsetRect(gearPill, -4, -4);
    NSBezierPath *gp =
        [NSBezierPath bezierPathWithRoundedRect:gearPill xRadius:7 yRadius:7];
    if (g_showSettings) {
      [[overlayAccentPrimary() colorWithAlphaComponent:0.24] setFill];
      [gp fill];
      [[overlayAccentPrimary() colorWithAlphaComponent:0.55] setStroke];
    } else {
      [[NSColor colorWithWhite:1.0 alpha:0.07] setFill];
      [gp fill];
      [[NSColor colorWithWhite:1.0 alpha:0.14] setStroke];
    }
    [gp setLineWidth:1.0];
    [gp stroke];
    NSColor *symColor =
        g_showSettings ? overlayAccentPrimary()
                       : [NSColor colorWithWhite:0.85 alpha:0.85];
    NSImage *sym = overlaySymbol(@"gearshape.fill", 13, symColor);
    if (sym) {
      [sym drawInRect:NSMakeRect(NSMidX(gearPill) - 7, NSMidY(gearPill) - 7, 14,
                                 14)];
    } else {
      NSString *gear = @"⚙";
      NSDictionary *ga = @{
        NSFontAttributeName : [NSFont systemFontOfSize:14],
        NSForegroundColorAttributeName : symColor
      };
      NSSize gs = [gear sizeWithAttributes:ga];
      [gear drawAtPoint:NSMakePoint(NSMidX(gearPill) - gs.width / 2.0,
                                    NSMidY(gearPill) - gs.height / 2.0)
          withAttributes:ga];
    }
  }

  if (showHeader) {
    y += round(24 * sc);
    NSMutableString *coreSummary = [NSMutableString string];
    if (m.e_core_count > 0)
      [coreSummary appendFormat:@"%dE", m.e_core_count];
    if (m.p_core_count > 0) {
      if (coreSummary.length > 0)
        [coreSummary appendString:@"/"];
      [coreSummary appendFormat:@"%dP", m.p_core_count];
    }
    if (m.s_core_count > 0) {
      if (coreSummary.length > 0)
        [coreSummary appendString:@"/"];
      [coreSummary appendFormat:@"%dS", m.s_core_count];
    }
    if (m.gpu_core_count > 0) {
      [coreSummary
          appendFormat:@" · %@",
                       [NSString stringWithFormat:localize(@"Overlay_GPUCores"),
                                                  m.gpu_core_count]];
    }
    [coreSummary drawAtPoint:NSMakePoint(padX, y) withAttributes:smallAttrs];
    y += round(20 * sc);
  } else {
    y += 22;
  }

  if (g_showSettings) {
    g_settingsHitCount = 0;
    g_dragHandleHitCount = 0;

    [[NSColor colorWithWhite:1.0 alpha:0.10] set];
    [NSBezierPath fillRect:NSMakeRect(padX, y, contentW, 1)];
    y += 10;

    NSFont *secFont = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
    NSFont *pillFont = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    NSFont *rowFont = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
    NSColor *accent = overlayAccentPrimary();

    void (^drawSegPill)(NSRect, NSString *, BOOL) =
        ^(NSRect rect, NSString *text, BOOL active) {
          NSBezierPath *p =
              [NSBezierPath bezierPathWithRoundedRect:rect xRadius:7 yRadius:7];
          if (active) {
            [[accent colorWithAlphaComponent:0.26] setFill];
            [p fill];
            [[accent colorWithAlphaComponent:0.65] setStroke];
          } else {
            [[NSColor colorWithWhite:1.0 alpha:0.06] setFill];
            [p fill];
            [[NSColor colorWithWhite:1.0 alpha:0.12] setStroke];
          }
          [p setLineWidth:1.0];
          [p stroke];
          NSDictionary *a = @{
            NSFontAttributeName : pillFont,
            NSForegroundColorAttributeName :
                active ? [NSColor whiteColor]
                       : [NSColor colorWithWhite:0.76 alpha:1.0]
          };
          NSSize ts = [text sizeWithAttributes:a];
          [text drawAtPoint:NSMakePoint(NSMidX(rect) - ts.width / 2.0,
                                        NSMidY(rect) - ts.height / 2.0)
              withAttributes:a];
        };

    NSDictionary *secAttrs = @{
      NSFontAttributeName : secFont,
      NSForegroundColorAttributeName : [NSColor colorWithWhite:0.65 alpha:1.0]
    };

    [localize(@"Overlay_Theme").localizedUppercaseString
        drawAtPoint:NSMakePoint(padX, y)
     withAttributes:secAttrs];
    y += 18;
    CGFloat themeGap = 6;
    CGFloat themeW = floor((contentW - themeGap * 5) / 6.0);
    int curTheme = overlayThemeIndex();
    for (int i = 0; i < 6; i++) {
      NSRect r = NSMakeRect(padX + i * (themeW + themeGap), y, themeW, 26);
      g_themePillRects[i] = r;
      BOOL active = (i == curTheme);
      NSColor *sw = overlaySwatchColor(i);
      NSBezierPath *p =
          [NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7];
      [[NSColor colorWithWhite:1.0 alpha:active ? 0.14 : 0.05] setFill];
      [p fill];
      [(active ? sw : [NSColor colorWithWhite:1.0 alpha:0.12]) setStroke];
      [p setLineWidth:active ? 1.5 : 1.0];
      [p stroke];
      NSBezierPath *dot = [NSBezierPath
          bezierPathWithOvalInRect:NSMakeRect(r.origin.x + 6, NSMidY(r) - 4, 8,
                                              8)];
      [sw setFill];
      [dot fill];
      NSString *lbl = [NSString stringWithUTF8String:kThemeLabels[i]];
      NSDictionary *la = @{
        NSFontAttributeName :
            [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName :
            active ? [NSColor whiteColor]
                   : [NSColor colorWithWhite:0.78 alpha:1.0]
      };
      NSSize ls = [lbl sizeWithAttributes:la];
      [lbl drawAtPoint:NSMakePoint(r.origin.x + 17,
                                   NSMidY(r) - ls.height / 2.0)
          withAttributes:la];
    }
    y += 34;

    CGFloat halfGap = 10;
    CGFloat styleColW = floor(contentW * 0.40);
    CGFloat scaleColW = contentW - styleColW - halfGap;
    [localize(@"Overlay_Style").localizedUppercaseString
        drawAtPoint:NSMakePoint(padX, y)
     withAttributes:secAttrs];
    [localize(@"Overlay_Scale").localizedUppercaseString
        drawAtPoint:NSMakePoint(padX + styleColW + halfGap, y)
     withAttributes:secAttrs];
    y += 18;

    CGFloat segGap = 5;
    CGFloat stW = floor((styleColW - segGap) / 2.0);
    for (int i = 0; i < 2; i++) {
      NSRect r = NSMakeRect(padX + i * (stW + segGap), y, stW, 24);
      g_stylePillRects[i] = r;
      BOOL active = (strcmp(cfg.style, kStyleIds[i]) == 0) ||
                    (i == 0 && cfg.style[0] == '\0');
      drawSegPill(r, [NSString stringWithUTF8String:kStyleLabels[i]], active);
    }

    CGFloat scW = floor((scaleColW - segGap * 2) / 3.0);
    for (int i = 0; i < 3; i++) {
      NSRect r = NSMakeRect(padX + styleColW + halfGap + i * (scW + segGap), y,
                            scW, 24);
      g_scalePillRects[i] = r;
      BOOL active = (strcmp(cfg.scale, kScaleIds[i]) == 0) ||
                    (i == 1 && cfg.scale[0] == '\0');
      drawSegPill(r, [NSString stringWithUTF8String:kScaleLabels[i]], active);
    }
    y += 32;

    CGFloat posColW = floor(contentW * 0.46);
    CGFloat optColW = contentW - posColW - halfGap;
    [localize(@"Overlay_Position").localizedUppercaseString
        drawAtPoint:NSMakePoint(padX, y)
     withAttributes:secAttrs];
    [localize(@"Overlay_Options").localizedUppercaseString
        drawAtPoint:NSMakePoint(padX + posColW + halfGap, y)
     withAttributes:secAttrs];
    y += 18;

    CGFloat posW = floor((posColW - segGap * 3) / 4.0);
    for (int i = 0; i < 4; i++) {
      NSRect r = NSMakeRect(padX + i * (posW + segGap), y, posW, 24);
      g_posPillRects[i] = r;
      BOOL active = (strcmp(cfg.position, kPosIds[i]) == 0) ||
                    (i == 0 && cfg.position[0] == '\0');
      drawSegPill(r, [NSString stringWithUTF8String:kPosLabels[i]], active);
    }

    CGFloat optW = floor((optColW - segGap) / 2.0);
    g_sparkToggleRect = NSMakeRect(padX + posColW + halfGap, y, optW, 24);
    g_headerToggleRect =
        NSMakeRect(padX + posColW + halfGap + optW + segGap, y, optW, 24);
    drawSegPill(g_sparkToggleRect, localize(@"Overlay_Sparklines"),
                cfg.show_sparklines != 0);
    drawSegPill(g_headerToggleRect, localize(@"Overlay_Header"),
                cfg.show_header != 0);
    y += 32;

    [localize(@"Overlay_Opacity").localizedUppercaseString
        drawAtPoint:NSMakePoint(padX, y)
     withAttributes:secAttrs];
    NSString *opVal =
        [NSString stringWithFormat:@"%.0f%%", cfg.opacity * 100.0];
    NSDictionary *opAttrs = @{
      NSFontAttributeName :
          [NSFont monospacedDigitSystemFontOfSize:11.5
                                           weight:NSFontWeightSemibold],
      NSForegroundColorAttributeName : [NSColor colorWithWhite:0.85 alpha:1.0]
    };
    NSSize opSz = [opVal sizeWithAttributes:opAttrs];
    [opVal drawAtPoint:NSMakePoint(padX + contentW - opSz.width, y)
        withAttributes:opAttrs];
    y += 18;

    CGFloat barH = 8;
    g_opacityBarRect = NSMakeRect(padX, y + 4, contentW, barH);
    NSBezierPath *opTrack = [NSBezierPath bezierPathWithRoundedRect:g_opacityBarRect
                                                            xRadius:4
                                                            yRadius:4];
    [[NSColor colorWithWhite:1.0 alpha:0.10] setFill];
    [opTrack fill];
    CGFloat opFrac = MIN(1.0, MAX(0.0, (cfg.opacity - 0.15) / 0.85));
    CGFloat fillW = MAX(8.0, opFrac * contentW);
    NSBezierPath *opFill = [NSBezierPath
        bezierPathWithRoundedRect:NSMakeRect(padX, y + 4, fillW, barH)
                          xRadius:4
                          yRadius:4];
    [accent setFill];
    [opFill fill];
    NSBezierPath *knob = [NSBezierPath
        bezierPathWithOvalInRect:NSMakeRect(padX + opFrac * (contentW - 14),
                                            y + 1, 14, 14)];
    [[NSColor whiteColor] setFill];
    [knob fill];
    y += 24;

    [[NSColor colorWithWhite:1.0 alpha:0.08] set];
    [NSBezierPath fillRect:NSMakeRect(padX, y, contentW, 1)];
    y += 10;

    CGFloat tabW = floor((contentW - segGap) / 2.0);
    g_settingsTabRects[0] = NSMakeRect(padX, y, tabW, 24);
    g_settingsTabRects[1] = NSMakeRect(padX + tabW + segGap, y, tabW, 24);
    drawSegPill(g_settingsTabRects[0], localize(@"Overlay_CollapsedMode"),
                g_settingsTab == 0);
    drawSegPill(g_settingsTabRects[1], localize(@"Overlay_ExpandedMode"),
                g_settingsTab == 1);
    y += 30;

    CGFloat checkRowH = 22;
    g_dragRowH = checkRowH;
    CGFloat checkSize = 14;
    CGFloat gripW = 20;
    BOOL isCollapsedTab = (g_settingsTab == 0);
    OverlaySectionID *orderArr = isCollapsedTab ? g_settingsCollapsedOrder
                                                : g_settingsExpandedOrder;
    BOOL *toggleArr =
        isCollapsedTab ? g_settingsCollapsed : g_settingsExpanded;
    int listCount = isCollapsedTab ? g_settingsCollapsedOrderCount
                                   : g_settingsExpandedOrderCount;
    if (isCollapsedTab)
      g_collapsedListOriginY = y;
    else
      g_expandedListOriginY = y;

    for (int i = 0; i < listCount; i++) {
      OverlaySectionID sid = orderArr[i];
      BOOL isOn = toggleArr[sid];
      BOOL isDragSource = (g_dragActive &&
                           g_dragIsCollapsed == isCollapsedTab &&
                           g_dragSourceIdx == i);
      if (g_dragActive && g_dragIsCollapsed == isCollapsedTab &&
          g_dragInsertIdx == i && g_dragInsertIdx != g_dragSourceIdx) {
        [accent setFill];
        [NSBezierPath fillRect:NSMakeRect(padX, y - 1.5, contentW, 2.5)];
      }
      CGFloat rowAlpha = isDragSource ? 0.3 : 1.0;

      NSRect checkRect =
          NSMakeRect(padX, y + (checkRowH - checkSize) / 2.0, checkSize,
                     checkSize);
      NSBezierPath *box =
          [NSBezierPath bezierPathWithRoundedRect:checkRect xRadius:4 yRadius:4];
      if (isOn) {
        [[accent colorWithAlphaComponent:rowAlpha] setFill];
        [box fill];
        NSBezierPath *check = [NSBezierPath bezierPath];
        [check moveToPoint:NSMakePoint(checkRect.origin.x + 3,
                                       checkRect.origin.y + checkSize / 2.0)];
        [check lineToPoint:NSMakePoint(checkRect.origin.x + checkSize * 0.42,
                                       checkRect.origin.y + checkSize - 3)];
        [check lineToPoint:NSMakePoint(checkRect.origin.x + checkSize - 2.5,
                                       checkRect.origin.y + 3)];
        [[NSColor colorWithRed:0.05 green:0.05 blue:0.07 alpha:rowAlpha]
            setStroke];
        [check setLineWidth:1.8];
        [check setLineCapStyle:NSLineCapStyleRound];
        [check setLineJoinStyle:NSLineJoinStyleRound];
        [check stroke];
      } else {
        [[NSColor colorWithWhite:0.42 alpha:rowAlpha] setStroke];
        [box setLineWidth:1.2];
        [box stroke];
      }

      NSString *label =
          [NSString stringWithUTF8String:sectionDisplayName(sid)];
      NSDictionary *lblAttrs = @{
        NSFontAttributeName : rowFont,
        NSForegroundColorAttributeName :
            [(isOn ? [NSColor colorWithWhite:0.94 alpha:1.0]
                   : [NSColor colorWithWhite:0.48 alpha:1.0])
                colorWithAlphaComponent:rowAlpha]
      };
      [label drawAtPoint:NSMakePoint(padX + checkSize + 8, y + 3)
          withAttributes:lblAttrs];

      CGFloat gripX = padX + contentW - gripW;
      CGFloat gripCenterY = y + checkRowH / 2.0;
      CGFloat lineW = 12;
      CGFloat lineGap = 3.2;
      NSColor *gripColor =
          isDragSource ? accent : [NSColor colorWithWhite:0.46 alpha:rowAlpha];
      [gripColor setStroke];
      for (int line = -1; line <= 1; line++) {
        NSBezierPath *gripLine = [NSBezierPath bezierPath];
        CGFloat ly = gripCenterY + line * lineGap;
        [gripLine moveToPoint:NSMakePoint(gripX + (gripW - lineW) / 2.0, ly)];
        [gripLine lineToPoint:NSMakePoint(gripX + (gripW + lineW) / 2.0, ly)];
        [gripLine setLineWidth:1.4];
        [gripLine setLineCapStyle:NSLineCapStyleRound];
        [gripLine stroke];
      }

      if (g_dragHandleHitCount < MAX_SETTINGS_ROWS) {
        g_dragHandleHitRects[g_dragHandleHitCount] =
            NSMakeRect(gripX - 4, y, gripW + 8, checkRowH);
        g_dragHandleHitSectionIdx[g_dragHandleHitCount] = i;
        g_dragHandleHitIsCollapsed[g_dragHandleHitCount] = isCollapsedTab;
        g_dragHandleHitCount++;
      }
      if (g_settingsHitCount < MAX_SETTINGS_ROWS) {
        g_settingsHitRects[g_settingsHitCount] =
            NSMakeRect(padX, y, contentW - gripW - 8, checkRowH);
        g_settingsHitSectionID[g_settingsHitCount] = sid;
        g_settingsHitIsCollapsed[g_settingsHitCount] = isCollapsedTab;
        g_settingsHitCount++;
      }
      y += checkRowH;
    }

    if (g_dragActive && g_dragIsCollapsed == isCollapsedTab &&
        g_dragInsertIdx == listCount && g_dragInsertIdx != g_dragSourceIdx) {
      [accent setFill];
      [NSBezierPath fillRect:NSMakeRect(padX, y - 1.5, contentW, 2.5)];
    }

    y += 10;
    CGFloat btnH = 28;
    CGFloat resetW = 92;
    CGFloat doneW = 112;
    g_settingsResetRect = NSMakeRect(padX, y, resetW, btnH);
    g_settingsDoneRect = NSMakeRect(padX + contentW - doneW, y, doneW, btnH);

    NSBezierPath *rPath =
        [NSBezierPath bezierPathWithRoundedRect:g_settingsResetRect
                                        xRadius:8
                                        yRadius:8];
    [[NSColor colorWithWhite:1.0 alpha:0.08] setFill];
    [rPath fill];
    [[NSColor colorWithWhite:1.0 alpha:0.16] setStroke];
    [rPath setLineWidth:1.0];
    [rPath stroke];
    NSDictionary *resetAttrs = @{
      NSFontAttributeName :
          [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium],
      NSForegroundColorAttributeName : [NSColor colorWithWhite:0.86 alpha:1.0]
    };
    NSString *resetText = localize(@"Overlay_Reset");
    NSSize rSz = [resetText sizeWithAttributes:resetAttrs];
    [resetText drawAtPoint:NSMakePoint(NSMidX(g_settingsResetRect) -
                                           rSz.width / 2.0,
                                       NSMidY(g_settingsResetRect) -
                                           rSz.height / 2.0)
            withAttributes:resetAttrs];

    NSBezierPath *dPath =
        [NSBezierPath bezierPathWithRoundedRect:g_settingsDoneRect
                                        xRadius:8
                                        yRadius:8];
    [accent setFill];
    [dPath fill];
    NSString *doneText = localize(@"Overlay_Done");
    NSDictionary *doneAttrs = @{
      NSFontAttributeName :
          [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
      NSForegroundColorAttributeName :
          (overlayThemeIndex() == 0)
              ? [NSColor whiteColor]
              : [NSColor colorWithRed:0.05 green:0.05 blue:0.07 alpha:1.0]
    };
    NSSize dSz = [doneText sizeWithAttributes:doneAttrs];
    [doneText drawAtPoint:NSMakePoint(NSMidX(g_settingsDoneRect) -
                                          dSz.width / 2.0,
                                      NSMidY(g_settingsDoneRect) -
                                          dSz.height / 2.0)
           withAttributes:doneAttrs];
    return;
  }

  if (showHeader) {
    [[NSColor colorWithWhite:1.0 alpha:0.10] set];
    [NSBezierPath fillRect:NSMakeRect(padX, y, contentW, 1)];
    y += round(6 * sc);
  }

  CGFloat rowH = round(26 * sc);
  CGFloat labelColW = round(84 * sc);
  CGFloat barX = padX + labelColW;
  CGFloat valReserve = round(56 * sc);
  CGFloat barW = contentW - labelColW - valReserve;
  CGFloat barH = round(6 * sc);
  CGFloat sparkW = round(54 * sc);
  CGFloat sparkH = round(18 * sc);
  BOOL allowSparks = cfg.show_sparklines != 0;

  // Helper block for labeled metric row with bar
  void (^drawMetricBar)(NSString *, double, NSColor *, double *, BOOL) =
      ^(NSString *label, double pct, NSColor *color, double *sparkData,
        BOOL showSpark) {
        // Label
        [label drawAtPoint:NSMakePoint(padX, y + 4) withAttributes:labelAttrs];

        // Bar
        drawMiniBar(barX, y + 10, barW - (showSpark ? sparkW + 8 : 0), barH,
                    pct, color);

        // Sparkline
        if (showSpark && sparkData) {
          drawMiniSparkline(sparkData, OVERLAY_SPARKLINE_HISTORY,
                            padX + contentW - sparkW - 48, y + 2, sparkW,
                            sparkH, color, 100.0);
        }

        // Value
        NSString *val = [NSString stringWithFormat:@"%.0f%%", pct];
        NSDictionary *valAttrs = @{
          NSFontAttributeName : valueFont,
          NSForegroundColorAttributeName : colorForPercent(pct)
        };
        NSSize valSize = [val sizeWithAttributes:valAttrs];
        [val drawAtPoint:NSMakePoint(padX + contentW - valSize.width, y + 3)
            withAttributes:valAttrs];

        y += rowH;
      };

  // Helper block for labeled key-value row
  void (^drawMetricKV)(NSString *, NSString *, NSColor *) =
      ^(NSString *label, NSString *value, NSColor *color) {
        [label drawAtPoint:NSMakePoint(padX, y + 4)
            withAttributes:labelAttrs];
        NSDictionary *valAttrs = @{
          NSFontAttributeName : valueFont,
          NSForegroundColorAttributeName : color
        };
        NSSize valSize = [value sizeWithAttributes:valAttrs];
        [value drawAtPoint:NSMakePoint(padX + contentW - valSize.width, y + 3)
            withAttributes:valAttrs];
        y += rowH;
      };

  // Section draw blocks — each renders one section at the current y position
  void (^drawSectionFPS)(void) = ^{
    NSString *fpsLabel = [NSString stringWithUTF8String:sectionDisplayName(kSectionFPS)];
    [fpsLabel drawAtPoint:NSMakePoint(padX, y + 4) withAttributes:labelAttrs];

    if (g_fpsStreamFailed) {
      NSString *warn = localize(@"Overlay_RequiresScreenRecordingPermission");
      NSDictionary *warnAttrs = @{
        NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName : overlayAccentRed()
      };
      NSSize warnSize = [warn sizeWithAttributes:warnAttrs];
      [warn drawAtPoint:NSMakePoint(padX + contentW - warnSize.width, y + 5)
          withAttributes:warnAttrs];
      y += rowH;
      return;
    }

    uint32_t fps = atomic_load(&g_fpsValue);
    NSString *fpsVal = [NSString stringWithFormat:@"%u", fps];
    NSDictionary *fpsAttrs = @{
      NSFontAttributeName : valueFont,
      NSForegroundColorAttributeName : overlayAccentCyan()
    };
    NSSize fpsSize = [fpsVal sizeWithAttributes:fpsAttrs];
    [fpsVal drawAtPoint:NSMakePoint(padX + contentW - fpsSize.width, y + 3)
        withAttributes:fpsAttrs];

    double fpsMax = 60.0;
    for (int i = 0; i < OVERLAY_SPARKLINE_HISTORY; i++) {
      if (fpsSparkHistory[i] > fpsMax) fpsMax = fpsSparkHistory[i];
    }
    fpsMax = ceil(fpsMax / 30.0) * 30.0;
    if (fpsMax < 60.0) fpsMax = 60.0;
    
    NSSize fpsLabelSize = [fpsLabel sizeWithAttributes:labelAttrs];
    CGFloat fpsLabelW = MAX(50.0, fpsLabelSize.width + 10.0);
    
    CGFloat fpsValW = fpsSize.width + 8;
    CGFloat fpsSparkW = contentW - fpsLabelW - fpsValW;
    drawMiniSparkline(fpsSparkHistory, OVERLAY_SPARKLINE_HISTORY,
                      padX + fpsLabelW, y + 2, fpsSparkW,
                      sparkH, overlayAccentCyan(), fpsMax);
    y += rowH;
  };

  void (^drawSectionFrame)(void) = ^{
    NSString *fiLabel = [NSString stringWithUTF8String:sectionDisplayName(kSectionFrame)];
    [fiLabel drawAtPoint:NSMakePoint(padX, y + 4) withAttributes:labelAttrs];

    if (g_fpsStreamFailed) {
      NSString *warn = localize(@"Overlay_RequiresPermission");
      NSDictionary *warnAttrs = @{
        NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName : overlayAccentRed()
      };
      NSSize warnSize = [warn sizeWithAttributes:warnAttrs];
      [warn drawAtPoint:NSMakePoint(padX + contentW - warnSize.width, y + 5)
          withAttributes:warnAttrs];
      y += rowH;
      return;
    }

    uint32_t frameIntUs = atomic_load(&g_frameIntervalUs);
    double frameMs = frameIntUs / 1000.0;

    NSString *fiVal;
    if (frameIntUs > 0) {
      fiVal = [NSString stringWithFormat:@"%.1fms", frameMs];
    } else {
      fiVal = @"—";
    }
    NSColor *fiColor;
    if (frameIntUs == 0) {
      fiColor = overlayDimText();
    } else if (frameMs > 20.0) {
      fiColor = overlayAccentRed();
    } else if (frameMs > 11.0) {
      fiColor = overlayAccentYellow();
    } else {
      fiColor = overlayAccentGreen();
    }
    NSDictionary *fiAttrs = @{
      NSFontAttributeName : valueFont,
      NSForegroundColorAttributeName : fiColor
    };
    NSSize fiSize = [fiVal sizeWithAttributes:fiAttrs];
    [fiVal drawAtPoint:NSMakePoint(padX + contentW - fiSize.width, y + 3)
        withAttributes:fiAttrs];

    double fiMax = 16.7;
    for (int i = 0; i < OVERLAY_SPARKLINE_HISTORY; i++) {
      if (frameIntSparkHistory[i] > fiMax) fiMax = frameIntSparkHistory[i];
    }
    fiMax = ceil(fiMax / 5.0) * 5.0;
    if (fiMax < 10.0) fiMax = 10.0;
    
    NSSize fiLabelSize = [fiLabel sizeWithAttributes:labelAttrs];
    CGFloat fiLabelW = MAX(65.0, fiLabelSize.width + 10.0);
    
    CGFloat fiValW = fiSize.width + 8;
    CGFloat fiSparkW = contentW - fiLabelW - fiValW;
    drawMiniSparkline(frameIntSparkHistory, OVERLAY_SPARKLINE_HISTORY,
                      padX + fiLabelW, y + 2, fiSparkW,
                      sparkH, overlayAccentOrange(), fiMax);
    y += rowH;
  };

  void (^drawSectionCPU)(void) = ^{
    drawMetricBar([NSString stringWithUTF8String:sectionDisplayName(kSectionCPU)], m.cpu_percent, overlayAccentGreen(), cpuSparkHistory, allowSparks);
  };

  void (^drawSectionGPU)(void) = ^{
    drawMetricBar([NSString stringWithUTF8String:sectionDisplayName(kSectionGPU)], m.gpu_percent, overlayAccentOrange(), gpuSparkHistory, allowSparks);
  };

  void (^drawSectionANE)(void) = ^{
    drawMetricBar([NSString stringWithUTF8String:sectionDisplayName(kSectionANE)], m.ane_percent, overlayAccentCyan(), aneSparkHistory, allowSparks);
  };

  void (^drawSectionMemory)(void) = ^{
    double memGB = (double)m.mem_used_bytes / (1024.0 * 1024.0 * 1024.0);
    double totalGB = (double)m.mem_total_bytes / (1024.0 * 1024.0 * 1024.0);
    double memPct = totalGB > 0 ? (memGB / totalGB) * 100.0 : 0;
    NSString *memStr =
        [NSString stringWithFormat:@"%.1f/%.0fGB", memGB, totalGB];
    [([NSString stringWithUTF8String:sectionDisplayName(kSectionMemory)]) drawAtPoint:NSMakePoint(padX, y + 4)
                 withAttributes:labelAttrs];
    drawMiniBar(barX, y + 10, barW - sparkW - 8, barH, memPct,
                overlayAccentPurple());
    NSDictionary *valAttrs = @{
      NSFontAttributeName : valueFont,
      NSForegroundColorAttributeName : colorForPercent(memPct)
    };
    NSSize valSize = [memStr sizeWithAttributes:valAttrs];
    [memStr drawAtPoint:NSMakePoint(padX + contentW - valSize.width, y + 3)
        withAttributes:valAttrs];
    y += rowH;
  };

  void (^drawSectionSwap)(void) = ^{
    if (m.swap_used_bytes > 0 && m.swap_total_bytes > 0) {
      double swapGB =
          (double)m.swap_used_bytes / (1024.0 * 1024.0 * 1024.0);
      double swapTotalGB =
          (double)m.swap_total_bytes / (1024.0 * 1024.0 * 1024.0);
      double swapPct = swapTotalGB > 0 ? (swapGB / swapTotalGB) * 100.0 : 0;
      NSString *swapStr =
          [NSString stringWithFormat:@"%.1f/%.0fGB", swapGB, swapTotalGB];
      [([NSString stringWithUTF8String:sectionDisplayName(kSectionSwap)]) drawAtPoint:NSMakePoint(padX, y + 4)
                 withAttributes:labelAttrs];
    drawMiniBar(barX, y + 10, barW - sparkW - 8, barH, swapPct,
                overlayAccentOrange());
      NSDictionary *swapValAttrs = @{
        NSFontAttributeName : valueFont,
        NSForegroundColorAttributeName : colorForPercent(swapPct)
      };
      NSSize swapValSize = [swapStr sizeWithAttributes:swapValAttrs];
      [swapStr drawAtPoint:NSMakePoint(padX + contentW - swapValSize.width, y + 3)
          withAttributes:swapValAttrs];
      y += rowH;
    }
  };

  void (^drawSectionPower)(void) = ^{
    NSString *powerStr =
        [NSString stringWithFormat:@"%.1fW", m.package_watts];
    drawMetricKV([NSString stringWithUTF8String:sectionDisplayName(kSectionPower)], powerStr, overlayAccentYellow());
    drawMetricKV([NSString stringWithFormat:@"  %@", localize(@"Menu_CPU")], [NSString stringWithFormat:@"%.1fW", m.cpu_watts], overlayDimText());
    drawMetricKV([NSString stringWithFormat:@"  %@", localize(@"Menu_GPU")], [NSString stringWithFormat:@"%.1fW", m.gpu_watts], overlayDimText());
    drawMetricKV([NSString stringWithFormat:@"  %@", localize(@"Overlay_ANE")], [NSString stringWithFormat:@"%.1fW", m.ane_watts], overlayDimText());
    drawMetricKV([NSString stringWithFormat:@"  %@", localize(@"Overlay_DRAM")], [NSString stringWithFormat:@"%.1fW", m.dram_watts], overlayDimText());
  };

  void (^drawSectionBandwidth)(void) = ^{
    NSString *bwStr =
        [NSString stringWithFormat:@"%.1f GB/s", m.dram_bw_combined_gbs];
    drawMetricKV([NSString stringWithUTF8String:sectionDisplayName(kSectionBandwidth)], bwStr, overlayAccentBlue());
  };

  void (^drawSectionGPUFreq)(void) = ^{
    NSString *freqStr;
    if (m.tflops_fp32 > 0) {
      freqStr = [NSString stringWithFormat:localize(@"Overlay_GPUFreqTFLOPs"),
                                          m.gpu_freq_mhz, m.tflops_fp32];
    } else {
      freqStr = [NSString stringWithFormat:localize(@"Overlay_GPUFreqMHz"),
                                          m.gpu_freq_mhz];
    }
    drawMetricKV([NSString stringWithUTF8String:sectionDisplayName(kSectionGPUFreq)], freqStr, overlayAccentOrange());
  };

  void (^drawSectionTemps)(void) = ^{
    NSString *tempStr;
    if (m.gpu_temp > 0) {
      tempStr = [NSString stringWithFormat:localize(@"Overlay_TempsDual"),
                                          m.cpu_temp, m.gpu_temp];
    } else {
      tempStr = [NSString stringWithFormat:localize(@"Overlay_TempsSingle"),
                                          m.cpu_temp];
    }
    NSColor *tempColor = overlayBrightText();
    if (m.cpu_temp >= 90 || m.gpu_temp >= 90)
      tempColor = overlayAccentRed();
    else if (m.cpu_temp >= 70 || m.gpu_temp >= 70)
      tempColor = overlayAccentYellow();
    drawMetricKV([NSString stringWithUTF8String:sectionDisplayName(kSectionTemps)], tempStr, tempColor);
  };

  void (^drawSectionThermal)(void) = ^{
    NSString *thermalStr =
        [NSString stringWithUTF8String:m.thermal_state];
    if (thermalStr.length == 0)
      thermalStr = localize(@"Metrics_ThermalUnknown");
    NSColor *thermalColor = overlayAccentGreen();
    // Use numeric level for color (language-independent)
    if (m.thermal_level >= 2) // serious or critical
      thermalColor = overlayAccentRed();
    else if (m.thermal_level == 1) // fair
      thermalColor = overlayAccentYellow();
    drawMetricKV([NSString stringWithUTF8String:sectionDisplayName(kSectionThermal)], thermalStr, thermalColor);
  };

  void (^drawSectionFans)(void) = ^{
    if (m.fan_count > 0) {
      NSMutableString *fanStr = [NSMutableString string];
      for (int i = 0; i < m.fan_count && i < 4; i++) {
        if (i > 0)
          [fanStr appendString:@"  "];
        [fanStr appendFormat:@"%dRPM", m.fan_rpm[i]];
      }
      drawMetricKV([NSString stringWithUTF8String:sectionDisplayName(kSectionFans)], fanStr, overlayDimText());
    }
  };

  void (^drawSectionNetwork)(void) = ^{
    NSString *netStr = [NSString
        stringWithFormat:@"↓%@ ↑%@",
                         formatOverlayThroughput(m.net_in_bytes_per_sec),
                         formatOverlayThroughput(m.net_out_bytes_per_sec)];
    drawMetricKV([NSString stringWithUTF8String:sectionDisplayName(kSectionNetwork)], netStr, overlayDimText());
  };

  // Dispatch table: section ID → draw block
  void (^sectionDrawers[kSectionCount])(void);
  sectionDrawers[kSectionFPS] = drawSectionFPS;
  sectionDrawers[kSectionFrame] = drawSectionFrame;
  sectionDrawers[kSectionCPU] = drawSectionCPU;
  sectionDrawers[kSectionGPU] = drawSectionGPU;
  sectionDrawers[kSectionANE] = drawSectionANE;
  sectionDrawers[kSectionMemory] = drawSectionMemory;
  sectionDrawers[kSectionSwap] = drawSectionSwap;
  sectionDrawers[kSectionPower] = drawSectionPower;
  sectionDrawers[kSectionBandwidth] = drawSectionBandwidth;
  sectionDrawers[kSectionGPUFreq] = drawSectionGPUFreq;
  sectionDrawers[kSectionTemps] = drawSectionTemps;
  sectionDrawers[kSectionThermal] = drawSectionThermal;
  sectionDrawers[kSectionFans] = drawSectionFans;
  sectionDrawers[kSectionNetwork] = drawSectionNetwork;

  // Choose which section list to iterate based on collapsed/expanded
  if (g_overlay_expanded) {
    // Expanded mode: iterate expanded section list
    BOOL needsSeparator = NO;
    for (int i = 0; i < g_expandedCount; i++) {
      OverlaySectionID sid = g_expandedSections[i];

      // Draw separator before "detail" sections (power/bandwidth/gpu_freq and temps/thermal/fans/network)
      if (!needsSeparator && (sid == kSectionPower || sid == kSectionBandwidth || sid == kSectionGPUFreq)) {
        [[NSColor colorWithWhite:1.0 alpha:0.06] set];
        [NSBezierPath fillRect:NSMakeRect(padX, y, contentW, 1)];
        y += 5;
        needsSeparator = YES;
      }

      if (sectionShouldDraw(sid, cfg) && sectionDrawers[sid]) {
        sectionDrawers[sid]();
      }
    }
  } else {
    // Collapsed mode: iterate collapsed section list only
    for (int i = 0; i < g_collapsedCount; i++) {
      OverlaySectionID sid = g_collapsedSections[i];

      if (sectionShouldDraw(sid, cfg) && sectionDrawers[sid]) {
        sectionDrawers[sid]();
      }
    }
  }

  // Draw toggle arrow (liquid glass pill)
  CGFloat arrowW = 40;
  CGFloat arrowH = 16;
  CGFloat arrowX = (W - arrowW) / 2.0;
  CGFloat arrowY = self.bounds.size.height - arrowH - 8;

  NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(arrowX, arrowY, arrowW, arrowH) xRadius:arrowH/2.0 yRadius:arrowH/2.0];
  [[[NSColor whiteColor] colorWithAlphaComponent:0.08] setFill];
  [pill fill];
  [[[NSColor whiteColor] colorWithAlphaComponent:0.15] setStroke];
  [pill setLineWidth:1.0];
  [pill stroke];

  NSBezierPath *chevron = [NSBezierPath bezierPath];
  CGFloat cx = arrowX + arrowW / 2.0;
  CGFloat cy = arrowY + arrowH / 2.0;
  if (g_overlay_expanded) {
    [chevron moveToPoint:NSMakePoint(cx - 5, cy + 2)];
    [chevron lineToPoint:NSMakePoint(cx, cy - 3)];
    [chevron lineToPoint:NSMakePoint(cx + 5, cy + 2)];
  } else {
    [chevron moveToPoint:NSMakePoint(cx - 5, cy - 2)];
    [chevron lineToPoint:NSMakePoint(cx, cy + 3)];
    [chevron lineToPoint:NSMakePoint(cx + 5, cy - 2)];
  }
  [[[NSColor whiteColor] colorWithAlphaComponent:0.7] setStroke];
  [chevron setLineWidth:2.0];
  [chevron setLineCapStyle:NSLineCapStyleRound];
  [chevron setLineJoinStyle:NSLineJoinStyleRound];
  [chevron stroke];

  // Opacity indicator (flashes briefly when scroll-wheel adjusts opacity)
  if (g_opacityFlashCountdown > 0) {
    g_opacityFlashCountdown--;
    CGFloat opacityPct = g_overlay_config.opacity * 100.0;
    NSString *opacityStr =
        [NSString stringWithFormat:localize(@"Overlay_OpacityHint"), opacityPct];
    NSDictionary *opAttrs = @{
      NSFontAttributeName : [NSFont systemFontOfSize:11 weight:NSFontWeightMedium],
      NSForegroundColorAttributeName :
          [NSColor colorWithWhite:0.6 alpha:0.8]
    };
    NSSize opSize = [opacityStr sizeWithAttributes:opAttrs];
    [opacityStr
        drawAtPoint:NSMakePoint((W - opSize.width) / 2.0, y + 2)
        withAttributes:opAttrs];
  }
}

@end

// ---------- C API ----------

int initOverlay(void) {
  @autoreleasepool {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

    // Calculate initial height based on enabled sections
    CGFloat estimatedHeight = 550; // Base height for header + always-on sections
    // Each section adds roughly 28px with larger text
    if (g_overlay_config.show_fans)
      estimatedHeight += 28;
    if (g_overlay_config.show_network)
      estimatedHeight += 28;
    if (g_overlay_config.show_bandwidth)
      estimatedHeight += 28;
    if (g_overlay_config.show_gpu_freq)
      estimatedHeight += 28;

    CGFloat overlayW = overlayTargetWidth();
    CGFloat overlayH = estimatedHeight;

    NSScreen *screen = [NSScreen mainScreen];
    NSRect screenFrame = screen.visibleFrame;
    CGFloat posX = screenFrame.origin.x + 16;
    CGFloat posY = screenFrame.origin.y + screenFrame.size.height - overlayH - 16;

    NSRect frame = NSMakeRect(posX, posY, overlayW, overlayH);

    g_overlayWindow = [[OverlayWindow alloc]
        initWithContentRect:frame
                  styleMask:NSWindowStyleMaskBorderless
                    backing:NSBackingStoreBuffered
                      defer:NO];

    g_overlayWindow.level = NSStatusWindowLevel + 1;
    g_overlayWindow.opaque = NO;
    g_overlayWindow.hasShadow = YES;
    g_overlayWindow.ignoresMouseEvents = NO;
    g_overlayWindow.backgroundColor = [NSColor clearColor];
    g_overlayWindow.alphaValue = g_overlay_config.opacity;

    g_overlayWindow.collectionBehavior =
        NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorStationary |
        NSWindowCollectionBehaviorFullScreenAuxiliary |
        NSWindowCollectionBehaviorIgnoresCycle;

    g_bgEffectView = [[NSVisualEffectView alloc]
        initWithFrame:NSMakeRect(0, 0, overlayW, overlayH)];
    g_bgEffectView.material = NSVisualEffectMaterialHUDWindow;
    g_bgEffectView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    g_bgEffectView.state = NSVisualEffectStateActive;
    g_bgEffectView.wantsLayer = YES;
    g_bgEffectView.layer.cornerRadius = 16.0;
    g_bgEffectView.layer.masksToBounds = YES;
    g_bgEffectView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    g_overlayWindow.contentView = g_bgEffectView;

    g_bgTintView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, overlayW, overlayH)];
    g_bgTintView.wantsLayer = YES;
    g_bgTintView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [g_bgEffectView addSubview:g_bgTintView];

    g_contentView = [[OverlayContentView alloc]
        initWithFrame:NSMakeRect(0, 0, overlayW, overlayH)];
    g_contentView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [g_bgEffectView addSubview:g_contentView];

    applyOverlayAppearance();
    snapOverlayToPosition();

    [g_overlayWindow orderFrontRegardless];

    // Start FPS counter
    startFPSCounter();

    return 0;
  }
}

void setOverlayConfig(overlay_config_t *cfg) {
  if (cfg) {
    g_overlay_config = *cfg;
    // Parse ordered section lists from the config strings
    parseSectionList(g_overlay_config.collapsed_sections, g_collapsedSections, &g_collapsedCount);
    parseSectionList(g_overlay_config.expanded_order, g_expandedSections, &g_expandedCount);
  }
}

void updateOverlayMetrics(overlay_metrics_t *m) {
  if (!m)
    return;
  // Copy the metrics struct BEFORE dispatching to avoid use-after-free.
  // The pointer m comes from a Go stack variable that may be deallocated
  // before dispatch_async fires on the main queue.
  overlay_metrics_t localMetrics = *m;
  dispatch_async(dispatch_get_main_queue(), ^{
    g_overlay_metrics = localMetrics;
    pushSparkHistory(cpuSparkHistory, localMetrics.cpu_percent);
    pushSparkHistory(gpuSparkHistory, localMetrics.gpu_percent);
    pushSparkHistory(aneSparkHistory, localMetrics.ane_percent);
    pushSparkHistory(fpsSparkHistory, (double)atomic_load(&g_fpsValue));
    pushSparkHistory(frameIntSparkHistory, atomic_load(&g_frameIntervalUs) / 1000.0);

    CGFloat sc = overlayScaleFactor();
    CGFloat targetW = overlayTargetWidth();
    CGFloat rowH = round(26 * sc);
    CGFloat topPad = round(14 * sc);
    BOOL showHeader = g_showSettings || g_overlay_config.show_header != 0;
    CGFloat baseH = showHeader ? (topPad + round(44 * sc) + round(7 * sc)) : (topPad + 22);
    int rows = 0;

    if (g_showSettings) {
      CGFloat settingsH = topPad + round(44 * sc) + 11 + 18 + 34 + 18 + 32 + 18 + 32 + 18 + 24 + 11 + 30 + (14 * 22) + 10 + 28 + 14;
      CGFloat newH = settingsH;
      NSRect frame = g_overlayWindow.frame;
      if ((int)frame.size.height != (int)newH || (int)frame.size.width != (int)targetW) {
        CGFloat dy = newH - frame.size.height;
        frame.origin.y -= dy;
        frame.size.width = targetW;
        frame.size.height = newH;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = 0.22;
            context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [[g_overlayWindow animator] setFrame:frame display:YES];
        } completionHandler:^{
            NSView *bgView = g_overlayWindow.contentView;
            bgView.frame = NSMakeRect(0, 0, targetW, newH);
            if (g_bgTintView) g_bgTintView.frame = NSMakeRect(0, 0, targetW, newH);
            g_contentView.frame = NSMakeRect(0, 0, targetW, newH);
            [g_contentView setNeedsDisplay:YES];
        }];
      } else {
        [g_contentView setNeedsDisplay:YES];
      }
      return;
    }

    if (g_overlay_expanded) {
      BOOL addedDetailSep = NO;
      for (int i = 0; i < g_expandedCount; i++) {
        OverlaySectionID sid = g_expandedSections[i];

        if (!addedDetailSep && (sid == kSectionPower || sid == kSectionBandwidth || sid == kSectionGPUFreq)) {
          baseH += 10;
          addedDetailSep = YES;
        }

        rows += sectionRowCount(sid, localMetrics);
      }
    } else {
      for (int i = 0; i < g_collapsedCount; i++) {
        OverlaySectionID sid = g_collapsedSections[i];
        rows += sectionRowCount(sid, localMetrics);
      }
    }

    CGFloat botPad = 28;
    CGFloat newH = baseH + rows * rowH + botPad;

    NSRect frame = g_overlayWindow.frame;
    if ((int)frame.size.height != (int)newH || (int)frame.size.width != (int)targetW) {
      CGFloat dy = newH - frame.size.height;
      frame.origin.y -= dy;
      frame.size.width = targetW;
      frame.size.height = newH;

      [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
          context.duration = 0.22;
          context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
          [[g_overlayWindow animator] setFrame:frame display:YES];
      } completionHandler:^{
          NSView *bgView = g_overlayWindow.contentView;
          bgView.frame = NSMakeRect(0, 0, targetW, newH);
          if (g_bgTintView) g_bgTintView.frame = NSMakeRect(0, 0, targetW, newH);
          g_contentView.frame = NSMakeRect(0, 0, targetW, newH);
          [g_contentView setNeedsDisplay:YES];
      }];
    } else {
      [g_contentView setNeedsDisplay:YES];
    }
  });
}

void runOverlayLoop(void) { [NSApp run]; }

void cleanupOverlay(void) {
  stopFPSCounter();
  if (g_overlayWindow) {
    [g_overlayWindow close];
    g_overlayWindow = nil;
  }
  g_contentView = nil;
}
