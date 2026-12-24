// Copyright (c) 2024-2026 Carsen Klock under MIT License
// menubar.m - Native macOS menu bar status item using AppKit

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <dispatch/dispatch.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/time.h>


// Metrics structure passed from Go
typedef struct {
  double cpu_percent;
  double gpu_percent;
  double cpu_effective_percent;
  double gpu_effective_percent;
  int gpu_freq_max_mhz;
  int ecluster_max_mhz;
  int pcluster_max_mhz;
  int scluster_max_mhz;
  int core_count;
  double core_percent[64];
  double core_effective_percent[64];
  double ane_percent;
  int gpu_freq_mhz;
  uint64_t mem_used_bytes;
  uint64_t mem_total_bytes;
  uint64_t swap_used_bytes;
  uint64_t swap_total_bytes;
  uint64_t mem_compressed_bytes;
  uint64_t mem_uncompressed_bytes;
  uint64_t swap_in_bytes;
  uint64_t swap_out_bytes;
  double load_avg[3];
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
  double ane_bw_combined_gbs;
  int fan_count;
  int fan_rpm[4];
  char fan_name[4][32];
  int temp_group_count;
  char temp_group_id[6][8];
  double temp_group_avg[6];
  double temp_group_max[6];
  int mem_pressure_level;
  double mem_pressure_percent;
  char mem_pressure_state[24];
  double chip_watts;
  double display_watts;
  double ssd_watts;
  double keyboard_watts;
  double display_other_watts;
  double wifi_watts;
  double fan_watts;
  int on_battery;
  int battery_present;
  double battery_watts;
  int adapter_shown;
  double adapter_in_watts;
  int adapter_rated_watts;
  char disk_name[32];
  double disk_free_gb;
  double disk_total_gb;
  int net_link_kind;
  char net_link_text[48];
} menubar_metrics_t;

// Config passed from Go
typedef struct {
  int sparkline_width;
  int sparkline_height;
  int show_cpu;
  int show_gpu;
  int show_ane;
  int show_memory;
  int show_power;
  int show_percent;
  int show_effective;
  int show_cpu_cores;
  int show_temp_fans;
  int gpu_area;
  int font_size;
  int power_font_size;
  int history_minutes;
  int item_spacing;
  int system_colors;
  int color_graphs;
  char cpu_color[8];
  char gpu_color[8];
  char ane_color[8];
  char mem_color[8];
  char label_color[8];
  char bar_order[64];
  char panel_sections[160];
  char panel_graphs[96];
  char cpu_icon[48];
  char gpu_icon[48];
  char ane_icon[48];
  char mem_icon[48];
  char power_icon[48];
} menubar_config_t;

extern void GoSaveMenuBarConfig(
                                int sparklineWidth, int sparklineHeight,
                                int showCPU, int showGPU, int showANE,
                                int showMem, int showPower, int showPercent,
                                int showEffective, int showCPUCores,
                                int showTempFans, int gpuArea,
                                int fontSize, int powerFontSize,
                                int historyMinutes,
                                int itemSpacing, int systemColors,
                                int colorGraphs,
                                const char *cpuHex, const char *gpuHex,
                                const char *aneHex, const char *memHex,
                                const char *labelHex,
                                const char *cpuIcon, const char *gpuIcon,
                                const char *aneIcon, const char *memIcon,
                                const char *powerIcon);

extern void GoSaveMenuBarPanelLayout(const char *sections, const char *graphs);

// One row of the panel's process list, as GoMenuBarProcesses fills it.
typedef struct {
  int pid;
  double cpu_percent;
  double gpu_percent;
  unsigned long long rss_bytes;
  char name[64];
  char user[24];
} menubar_proc_t;

enum { ProcessByCPU = 0, ProcessByMemory = 1, ProcessByGPU = 2 };

extern int GoMenuBarProcesses(menubar_proc_t *out, int limit, int order,
                              double systemGPUPercent);

// Global state
static menubar_config_t g_config = {
    .sparkline_width = 420,
    .sparkline_height = 80,
    .show_cpu = 1,
    .show_gpu = 1,
    .show_ane = 1,
    .show_memory = 0,
    .show_power = 1,
    .show_percent = 0,
    .show_effective = 0,
    .show_cpu_cores = 0,
    .show_temp_fans = 0,
    .gpu_area = 0,
    .font_size = 10,
    .power_font_size = 11,
    .history_minutes = 5,
    .item_spacing = 6,
    .system_colors = 1,
    .color_graphs = 1,
    .cpu_color = "",
    .gpu_color = "",
    .ane_color = "",
    .mem_color = "",
    .label_color = "",
    .bar_order = "cpu,gpu,ane,memory",
    .cpu_icon = "",
    .gpu_icon = "",
    .ane_icon = "",
    .mem_icon = "",
    .power_icon = "",
};

// ---- History ----
// Samples are kept with the time they arrived, so a graph covers a span of
// minutes whatever the sampling interval is, and can be drawn against a
// continuous time axis.
// The three CPU cluster series each take one slot per cluster, in the order
// efficiency, performance, super. Clocks are kept in MHz.
enum { ClusterCount = 3 };
typedef enum {
  SeriesClusterPlain,
  SeriesClusterEffective = SeriesClusterPlain + ClusterCount,
  SeriesClusterFreq = SeriesClusterEffective + ClusterCount,
  SeriesGPU = SeriesClusterFreq + ClusterCount,
  SeriesGPUPlain,
  SeriesGPUFreq,
  SeriesANE,
  SeriesANEWatts,
  SeriesANEBW,
  SeriesMem,
  SeriesMemBW,
  SeriesMemPressure,
  SeriesNetIn,
  SeriesNetOut,
  SeriesDiskRead,
  SeriesDiskWrite,
  SeriesPowerTotal,
  SeriesPowerCPU,
  SeriesPowerGPU,
  SeriesPowerDRAM,
  SeriesPowerLED,
  SeriesCPUTemp,
  SeriesFanRPM,
  SeriesLoad,
  SeriesSwapUsed,
  SeriesCount
} history_series_t;
static const int kNoSeries = -1;

#define HISTORY_CAPACITY 8192
static double g_historyTime[HISTORY_CAPACITY];
static double g_history[SeriesCount][HISTORY_CAPACITY];
static int g_historyNext = 0;
static int g_historyCount = 0;

static const double kGigabyte = 1024.0 * 1024.0 * 1024.0;

static double historyNow(void) {
  return [NSProcessInfo processInfo].systemUptime;
}

static void historyPush(const double values[SeriesCount]) {
  g_historyTime[g_historyNext] = historyNow();
  for (int i = 0; i < SeriesCount; i++)
    g_history[i][g_historyNext] = values[i];
  g_historyNext = (g_historyNext + 1) % HISTORY_CAPACITY;
  if (g_historyCount < HISTORY_CAPACITY)
    g_historyCount++;
}

// Slot of the i-th stored sample, oldest first.
static int historySlot(int i) {
  return (g_historyNext - g_historyCount + i + HISTORY_CAPACITY) %
         HISTORY_CAPACITY;
}

static double historyLatest(int series) {
  return g_historyCount > 0 ? g_history[series][historySlot(g_historyCount - 1)]
                            : 0;
}

// Forward declarations
static NSFont *metricFont(void);
static NSFont *headerFont(void);
static NSColor *labelDimColor(void);
static NSColor *valueColor(void);
static NSColor *headerColor(void);
static NSImage *drawStatusBarImage(double cpu, double gpu, double ane,
                                   double memPct, double watts,
                                   const double *cores, int coreCount,
                                   double temp, const int *fanRpm,
                                   int fanCount, double cpuBase,
                                   double gpuBase, const double *coresBase);
static NSString *formatThroughput(double bps);
static void buildMenu(void);
static void persistConfig(void);
static void refreshAllMenuColors(void);
static void layoutPanel(void);
static void closePanel(void);
static void resetPanelLayout(void);
static void syncArrangeMode(void);
static NSString *historyHeaderTitle(void);
static NSString *panelFansLabel(void);
static NSString *panelDisplayOtherLabel(void);

// ---- Status item geometry ----
// Bars have one fixed width. The per-core CPU bar is the exception: it gets a
// column of fixed width per core, so its width follows the core count and
// every core stays readable whatever the chip.
static const CGFloat kStatusBarWidth = 16;

// The status item is always as tall as the menu bar allows. A taller image
// is scaled down by the button anyway, which also shrinks its text, so a
// height setting above this only made everything smaller.
static CGFloat statusItemHeight(void) {
  CGFloat thickness = [NSStatusBar systemStatusBar].thickness;
  return thickness > 0 ? thickness : 22;
}
static const CGFloat kCoreColumnW = 2;
static const CGFloat kCoreColumnGap = 1;
static const CGFloat kCoreClusterGap = 3;

// Core counts per cluster in the order cores are listed (efficiency,
// performance, super), refreshed with every sample. The per-core bar leaves a
// wider gap where one cluster ends and the next begins.
static int g_coreClusters[3] = {0, 0, 0};

static BOOL coreStartsCluster(int index, int coreCount) {
  int first = g_coreClusters[0];
  int second = first + g_coreClusters[1];
  if (second + g_coreClusters[2] != coreCount || index <= 0)
    return NO;
  return index == first || index == second;
}

static CGFloat coreBarWidth(int coreCount) {
  CGFloat width = coreCount * kCoreColumnW;
  for (int i = 1; i < coreCount; i++) {
    width += coreStartsCluster(i, coreCount) ? kCoreClusterGap : kCoreColumnGap;
  }
  return width;
}

// A stopped fan reads "0 RPM" rather than a lone "0": next to a temperature
// a bare zero is not obviously a fan speed, and the unit fills about the same
// width as a four-digit reading.
static NSString *fanSpeedText(int rpm) {
  return rpm > 0 ? [NSString stringWithFormat:@"%d", rpm] : @"0 RPM";
}

// Where drawStatusBarImage left room for the fan symbol, in the image's
// coordinates; empty when the status item shows no fans. The symbol is not
// part of that image: it sits in a layer of its own over the status item,
// so that it can turn without the status item being redrawn.
static NSRect g_fanSymbolRect = {{0, 0}, {0, 0}};

// ---- Panel geometry ----
// The dropdown is a panel laid out in three columns of rows, a 2x2 grid of
// history graphs and a row of actions, so it fits on screen without scrolling.
static const CGFloat kPanelPad = 10;
static const CGFloat kPanelColGap = 14;
static const CGFloat kPanelRowH = 20;
static const CGFloat kPanelSectionGap = 10;
static const CGFloat kPanelHeaderH = 24;
static const CGFloat kPanelActionH = 30;
static const CGFloat kPanelMinContentW = 780;
static const CGFloat kPanelRowInset = 8;
static const CGFloat kPanelSparkPadY = 6;

static CGFloat panelContentWidth(void) {
  // sparkline_width is the minimum width of one history graph; two sit side
  // by side.
  CGFloat wanted = 2 * (CGFloat)g_config.sparkline_width + kPanelColGap +
                   2 * kPanelRowInset;
  return MAX(kPanelMinContentW, wanted);
}
static CGFloat panelColumnWidth(void) {
  return floor((panelContentWidth() - 2 * kPanelColGap) / 3.0);
}
// Height of one history graph. The configured height is used unless the
// panel would then be taller than the screen; layoutPanel lowers it to fit.
static CGFloat g_panelSparkHeight = 0;
static CGFloat panelSparkHeight(void) {
  return g_panelSparkHeight > 0 ? g_panelSparkHeight
                                : (CGFloat)g_config.sparkline_height;
}
static CGFloat panelSparkWidth(void) {
  return floor((panelContentWidth() - 2 * kPanelRowInset - kPanelColGap) / 2.0);
}

// ---- Color helpers ----

static NSColor *colorFromHex(const char *hex) {
  if (hex == NULL || hex[0] == '\0')
    return nil;
  NSString *str = [NSString stringWithUTF8String:hex];
  if ([str hasPrefix:@"#"])
    str = [str substringFromIndex:1];
  if (str.length != 6)
    return nil;
  unsigned int rgb = 0;
  [[NSScanner scannerWithString:str] scanHexInt:&rgb];
  return [NSColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                         green:((rgb >> 8) & 0xFF) / 255.0
                          blue:(rgb & 0xFF) / 255.0
                         alpha:1.0];
}

static NSString *hexFromColor(NSColor *color) {
  NSColor *c = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
  if (!c)
    return @"";
  int r = (int)(c.redComponent * 255 + 0.5);
  int g = (int)(c.greenComponent * 255 + 0.5);
  int b = (int)(c.blueComponent * 255 + 0.5);
  return [NSString stringWithFormat:@"#%02X%02X%02X", r, g, b];
}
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

static NSColor *cpuColor(void) {
  NSColor *c = colorFromHex(g_config.cpu_color);
  return c ?: [NSColor systemGreenColor];
}
static NSColor *gpuColor(void) {
  NSColor *c = colorFromHex(g_config.gpu_color);
  return c ?: [NSColor systemOrangeColor];
}
static NSColor *aneColor(void) {
  NSColor *c = colorFromHex(g_config.ane_color);
  return c ?: [NSColor systemCyanColor];
}
static NSColor *memColor(void) {
  NSColor *c = colorFromHex(g_config.mem_color);
  return c ?: [NSColor systemPurpleColor];
}
static BOOL useSystemColors(void) { return g_config.system_colors != 0; }

static NSColor *menuBarLabelColor(void) {
  if (useSystemColors())
    return [NSColor labelColor];
  NSColor *c = colorFromHex(g_config.label_color);
  return c ?: [NSColor labelColor];
}

// Colors for the status item image. With system colors the image is a
// template: only alpha matters and macOS tints it black or white to suit
// whatever is behind the menu bar.
//
// A template cannot carry a colour, and the memory bar always has one: it
// shows memory pressure. So while that bar is shown the image is drawn as an
// ordinary one, in the black or white the menu bar would have tinted it, and
// only the memory bar differs.
static int g_statusPressureLevel = 0;
static BOOL g_statusBarIsDark = NO;
// Set while the memory bar is drawn, to the colour it takes instead of ink.
static NSColor *g_statusFillOverride = nil;

// The colour of the memory bar, by memory pressure: green while it is
// normal, yellow at the kernel's warning level, red at critical, as Activity
// Monitor's graph has them. With colours of the user's own the normal one is
// theirs, and this is nil for it.
static NSColor *memoryPressureColor(void) {
  if (g_statusPressureLevel >= 4)
    return [NSColor systemRedColor];
  if (g_statusPressureLevel >= 2)
    return [NSColor systemYellowColor];
  return useSystemColors() ? [NSColor systemGreenColor] : nil;
}
// The GPU bar drawn as an area is coloured too, blue to red from left to
// right: see drawAreaGradient.
static BOOL statusGpuAreaIsColored(void) {
  return useSystemColors() && g_config.show_gpu && g_config.gpu_area &&
         g_config.show_effective;
}
// Set while the GPU bar is drawn.
static BOOL g_statusAreaGradient = NO;
// Whether the status image is a template: with system colours, unless the
// memory bar or the coloured GPU area is in it.
static BOOL statusImageIsTemplate(void) {
  return useSystemColors() && !g_config.show_memory &&
         !statusGpuAreaIsColored();
}
// What a template's black stands for.
static NSColor *statusInkColor(void) {
  if (statusImageIsTemplate() || !g_statusBarIsDark)
    return [NSColor blackColor];
  return [NSColor whiteColor];
}
static NSColor *statusTextColor(void) {
  return useSystemColors() ? statusInkColor() : menuBarLabelColor();
}
static NSColor *statusBarFillColor(NSColor *configured) {
  if (g_statusFillOverride)
    return g_statusFillOverride;
  return useSystemColors() ? statusInkColor() : configured;
}
// The lighter fill drawn under the solid one when a bar shows two values.
static NSColor *statusBarBaseFillColor(NSColor *configured) {
  return useSystemColors() ? [statusInkColor() colorWithAlphaComponent:0.4]
                           : [configured colorWithAlphaComponent:0.4];
}
static NSColor *statusBarTrackColor(void) {
  return useSystemColors() ? [statusInkColor() colorWithAlphaComponent:0.25]
                           : [NSColor colorWithWhite:0.5 alpha:0.2];
}

static NSColor *labelDimColor(void) {
  // Dimmed variant of the configured label color (or system secondaryLabelColor
  // when no override is set, to preserve the default appearance).
  if (useSystemColors() || g_config.label_color[0] == '\0')
    return [NSColor secondaryLabelColor];
  return [menuBarLabelColor() colorWithAlphaComponent:0.7];
}
static NSColor *valueColor(void) { return menuBarLabelColor(); }

// ---- Graph colours ----
// The history graphs are drawn in colour when the option is on, and in the
// label colour alone when it is off.
static BOOL useColorGraphs(void) { return g_config.color_graphs != 0; }

static NSColor *colorFromRGB(uint32_t rgb) {
  return [NSColor colorWithSRGBRed:((rgb >> 16) & 0xFF) / 255.0
                             green:((rgb >> 8) & 0xFF) / 255.0
                              blue:(rgb & 0xFF) / 255.0
                             alpha:1.0];
}
// A colour with a step for the light panel and one for the dark: the same
// hue, darker where the background is light. It is resolved when drawn.
static NSColor *graphColor(uint32_t light, uint32_t dark) {
  if (@available(macOS 10.15, *)) {
    return [NSColor
        colorWithName:nil
        dynamicProvider:^NSColor *(NSAppearance *appearance) {
          NSAppearanceName match = [appearance
              bestMatchFromAppearancesWithNames:@[
                NSAppearanceNameAqua, NSAppearanceNameDarkAqua
              ]];
          return colorFromRGB(
              [match isEqualToString:NSAppearanceNameDarkAqua] ? dark : light);
        }];
  }
  return colorFromRGB(dark);
}
// One hue per thing measured, the same on every graph it appears on: the
// CPU is blue on its own graphs and in the stack of the power graph. The
// four that are stacked there are told apart by people who do not see red
// from green as well, in this order. With colours of the user's own, theirs.
static NSColor *graphCpuColor(void) {
  return useSystemColors() ? graphColor(0x257DE0, 0x338CED) : cpuColor();
}
static NSColor *graphGpuColor(void) {
  return useSystemColors() ? graphColor(0xF47230, 0xE76624) : gpuColor();
}
static NSColor *graphAneColor(void) {
  return useSystemColors() ? graphColor(0x00B894, 0x00A888) : aneColor();
}
static NSColor *graphMemColor(void) {
  return useSystemColors() ? graphColor(0x6A4CE2, 0x9887EF) : memColor();
}
// What comes in - read from the disk, received from the network - and what
// goes out, on both graphs that have the two.
static NSColor *graphInColor(void) { return graphColor(0x008A17, 0x0AAC23); }
static NSColor *graphOutColor(void) { return graphColor(0xEE7FAC, 0xE24D8B); }
static NSColor *graphHeatColor(void) { return graphColor(0xEC4647, 0xEB6263); }
// Memory pressure, as the bar in the menu bar has it: 0 normal, 1 warning,
// 2 critical. These are states, not things measured, and keep the colours
// states have everywhere; the normal one is the user's own for memory when
// they have set colours of their own.
static int memoryPressureClass(double level) {
  return level >= 4 ? 2 : level >= 2 ? 1 : 0;
}
static NSColor *graphPressureColor(int pressureClass) {
  switch (pressureClass) {
  case 2:
    return graphColor(0xDC3C3D, 0xEB6263);
  case 1:
    return graphColor(0xC98500, 0xFBB315);
  default:
    return useSystemColors() ? graphColor(0x008A17, 0x0AAC23) : memColor();
  }
}
// The backlights: the colour of light.
static NSColor *graphLedColor(void) { return graphColor(0xF2A600, 0xD28E05); }
static NSColor *graphFanColor(void) { return graphColor(0x257DE0, 0x338CED); }
static NSColor *headerColor(void) { return menuBarLabelColor(); }

// ---- Settings Window Controller & Delegate Forward Declarations ----

@class SettingsWindowController;
@class MactopMenuBarDelegate;

// ---- Views ----

@interface MactopLabelView : NSView
@property(strong, nonatomic) NSTextField *label;
- (void)refreshColors;
- (void)setRowWidth:(CGFloat)width;
@end
@implementation MactopLabelView
- (instancetype)initWithText:(NSString *)text
                        font:(NSFont *)font
                       color:(NSColor *)color {
  CGFloat chartW = (CGFloat)g_config.sparkline_width;
  CGFloat width = chartW + 16;
  CGFloat height = 24;
  self = [super initWithFrame:NSMakeRect(0, 0, width, height)];
  if (self) {
    _label = [NSTextField labelWithString:text];
    _label.font = font;
    _label.textColor = color;
    _label.frame = NSMakeRect(8, 0, width - 16, height);
    _label.drawsBackground = NO;
    _label.bordered = NO;
    _label.editable = NO;
    _label.selectable = NO;
    [self addSubview:_label];
    self.autoresizingMask = NSViewNotSizable;
  }
  return self;
}
- (void)refreshColors {
  _label.textColor = headerColor();
}
- (void)setRowWidth:(CGFloat)width {
  [self setFrameSize:NSMakeSize(width, kPanelRowH)];
  _label.frame = NSMakeRect(kPanelRowInset, 0, width - 2 * kPanelRowInset,
                            kPanelRowH);
  _label.lineBreakMode = NSLineBreakByTruncatingTail;
}
@end

@interface MactopMetricView : NSView
@property(strong, nonatomic) NSTextField *labelField;
@property(strong, nonatomic) NSTextField *valueField;
@property(strong, nonatomic) NSBox *rule;
- (void)refreshColors;
- (void)setRowWidth:(CGFloat)width;
- (void)showRuleAbove;
@end
@implementation MactopMetricView
- (instancetype)initWithLabel:(NSString *)lbl value:(NSString *)val {
  CGFloat chartW = (CGFloat)g_config.sparkline_width;
  CGFloat width = chartW + 16;
  CGFloat height = 24;
  self = [super initWithFrame:NSMakeRect(0, 0, width, height)];
  if (self) {
    CGFloat halfW = (width - 16) / 2.0;
    _labelField =
        [[NSTextField alloc] initWithFrame:NSMakeRect(8, 0, halfW, height)];
    _labelField.drawsBackground = NO;
    _labelField.bordered = NO;
    _labelField.editable = NO;
    _labelField.selectable = NO;
    _labelField.font = metricFont();
    _labelField.textColor = labelDimColor();
    _labelField.alignment = NSTextAlignmentLeft;

    _valueField = [[NSTextField alloc]
        initWithFrame:NSMakeRect(8 + halfW, 0, halfW, height)];
    _valueField.drawsBackground = NO;
    _valueField.bordered = NO;
    _valueField.editable = NO;
    _valueField.selectable = NO;
    _valueField.font = metricFont();
    _valueField.textColor = valueColor();
    _valueField.alignment = NSTextAlignmentRight;

    [self addSubview:_labelField];
    [self addSubview:_valueField];
    self.autoresizingMask = NSViewNotSizable;

    [self setTwoToneLabel:lbl value:val];
  }
  return self;
}
- (void)setTwoToneLabel:(NSString *)lbl value:(NSString *)val {
  _labelField.stringValue = lbl;
  _valueField.stringValue = val;
  [self layoutFields];
}
// A hairline along the row's top edge: the row under it is the sum of the
// rows over it. It is part of the row, so the column is no taller for it.
- (void)showRuleAbove {
  if (_rule)
    return;
  _rule = [[NSBox alloc] initWithFrame:NSZeroRect];
  _rule.boxType = NSBoxSeparator;
  [self addSubview:_rule];
  [self layoutFields];
}
- (void)setRowWidth:(CGFloat)width {
  [self setFrameSize:NSMakeSize(width, kPanelRowH)];
  _labelField.lineBreakMode = NSLineBreakByTruncatingTail;
  _valueField.lineBreakMode = NSLineBreakByTruncatingHead;
  [self layoutFields];
}
// The label takes what its text needs and the value gets the rest, so long
// values (network, disk) are not cut in half-width columns.
- (void)layoutFields {
  CGFloat inner = self.frame.size.width - 2 * kPanelRowInset;
  CGFloat h = self.frame.size.height;
  CGFloat labelW = ceil([_labelField.cell cellSize].width) + 2;
  if (labelW > inner * 0.6)
    labelW = inner * 0.6;
  _labelField.frame = NSMakeRect(kPanelRowInset, 0, labelW, h);
  _valueField.frame = NSMakeRect(kPanelRowInset + labelW, 0, inner - labelW, h);
  _rule.frame = NSMakeRect(kPanelRowInset, h - 1, inner, 1);
}
- (void)refreshColors {
  _labelField.textColor = labelDimColor();
  _valueField.textColor = valueColor();
}
@end

@interface MactopBrandingView : NSView
@property(strong, nonatomic) NSTextField *field;
- (void)refreshColors;
@end
@implementation MactopBrandingView
- (instancetype)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  if (self) {
    _field = [[NSTextField alloc] initWithFrame:frame];
    _field.drawsBackground = NO;
    _field.bordered = NO;
    _field.editable = NO;
    _field.selectable = NO;
    _field.alignment = NSTextAlignmentCenter;
    [self addSubview:_field];
    self.autoresizingMask = NSViewNotSizable;
    [self refreshColors];
  }
  return self;
}
- (void)refreshColors {
  NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
  style.alignment = NSTextAlignmentCenter;
  NSAttributedString *as = [[NSAttributedString alloc]
      initWithString:@"mactop"
          attributes:@{
            NSFontAttributeName :
                [NSFont systemFontOfSize:14 weight:NSFontWeightHeavy],
            NSForegroundColorAttributeName : menuBarLabelColor(),
            NSParagraphStyleAttributeName : style
          }];
  _field.attributedStringValue = as;
}
@end

// One history graph. It draws itself through `draw` each time it is asked to
// display, which lets the panel animate the graphs by invalidating them.
@interface MactopChartView : NSView
@property(copy, nonatomic) void (^draw)(MactopChartView *view, NSSize size);
// Top of an auto-scaled graph as currently shown; eased towards the real
// maximum so the scale glides instead of snapping.
@property(assign, nonatomic) double shownMax;
// The same for the second scale, when that one is automatic.
@property(assign, nonatomic) double shownAltMax;
- (void)setCellWidth:(CGFloat)width;
@end
@implementation MactopChartView
- (instancetype)initWithDraw:(void (^)(MactopChartView *view, NSSize size))draw {
  self = [super initWithFrame:NSMakeRect(0, 0, 100, 100)];
  if (self) {
    _draw = [draw copy];
    self.autoresizingMask = NSViewNotSizable;
  }
  return self;
}
- (void)setCellWidth:(CGFloat)width {
  [self setFrameSize:NSMakeSize(width,
                                panelSparkHeight() + 2 * kPanelSparkPadY)];
}
- (void)drawRect:(NSRect)dirtyRect {
  if (!self.draw)
    return;
  NSSize size = NSMakeSize(self.bounds.size.width,
                           self.bounds.size.height - 2 * kPanelSparkPadY);
  [NSGraphicsContext saveGraphicsState];
  NSAffineTransform *shift = [NSAffineTransform transform];
  [shift translateXBy:0 yBy:kPanelSparkPadY];
  [shift concat];
  self.draw(self, size);
  [NSGraphicsContext restoreGraphicsState];
}
@end

// A row of the panel: the view that draws it and whether it is shown. Kept
// separate from the view so a row can be hidden before layout places it.
@interface MactopRow : NSObject
@property(strong, nonatomic) NSView *view;
@property(assign, nonatomic) BOOL hidden;
@end
@implementation MactopRow
@end

// ---- Delegate Interface ----

@interface MactopMenuBarDelegate : NSObject <NSApplicationDelegate>
@property(strong, nonatomic) NSStatusItem *statusItem;
@property(strong, nonatomic) MactopRow *modelItem;
@property(strong, nonatomic) MactopRow *cpuUsageItem;
@property(strong, nonatomic) MactopRow *cpuEClusterItem;
@property(strong, nonatomic) MactopRow *cpuPClusterItem;
@property(strong, nonatomic) MactopRow *cpuSClusterItem;
@property(strong, nonatomic) MactopRow *thermalHeaderItem;
@property(strong, nonatomic) MactopRow *tempCpuItem;
@property(strong, nonatomic) MactopRow *tempEItem;
@property(strong, nonatomic) MactopRow *tempPItem;
@property(strong, nonatomic) MactopRow *tempSItem;
@property(strong, nonatomic) MactopRow *tempGpuItem;
@property(strong, nonatomic) MactopRow *tempSsdItem;
@property(strong, nonatomic) MactopRow *tempDisplayItem;
@property(strong, nonatomic) MactopRow *gpuUsageItem;
@property(strong, nonatomic) MactopRow *gpuEffectiveItem;
@property(strong, nonatomic) MactopRow *gpuTflopsItem;
@property(strong, nonatomic) MactopRow *memUsageItem;
@property(strong, nonatomic) MactopRow *memCompressedItem;
@property(strong, nonatomic) MactopRow *swapUsedItem;
@property(strong, nonatomic) MactopRow *swapInItem;
@property(strong, nonatomic) MactopRow *swapOutItem;
@property(strong, nonatomic) MactopRow *cpuLoadItem;
@property(strong, nonatomic) MactopRow *memPressureItem;
@property(strong, nonatomic) MactopRow *dramBwItem;
@property(strong, nonatomic) MactopRow *netItem;
@property(strong, nonatomic) MactopRow *netOutItem;
@property(strong, nonatomic) MactopRow *netLinkItem;
@property(strong, nonatomic) MactopRow *rdmaItem;
@property(strong, nonatomic) MactopRow *diskItem;
@property(strong, nonatomic) MactopRow *diskWriteItem;
@property(strong, nonatomic) MactopRow *diskFreeItem;
@property(strong, nonatomic) MactopRow *powerTotalItem;
@property(strong, nonatomic) MactopRow *powerPackageItem;
@property(strong, nonatomic) MactopRow *powerCpuItem;
@property(strong, nonatomic) MactopRow *powerGpuItem;
@property(strong, nonatomic) MactopRow *powerAneItem;
@property(strong, nonatomic) MactopRow *powerDramItem;
@property(strong, nonatomic) MactopRow *powerBatteryItem;
@property(strong, nonatomic) MactopRow *powerChipRestItem;
@property(strong, nonatomic) MactopRow *powerDisplayItem;
@property(strong, nonatomic) MactopRow *powerDisplayOtherItem;
@property(strong, nonatomic) MactopRow *powerKeyboardItem;
@property(strong, nonatomic) MactopRow *powerSsdItem;
@property(strong, nonatomic) MactopRow *powerWifiItem;
@property(strong, nonatomic) MactopRow *powerFansItem;
@property(strong, nonatomic) MactopRow *powerHeaderItem;
@property(strong, nonatomic) MactopRow *powerAdapterItem;
@property(strong, nonatomic) MactopRow *cpuESparkItem;
@property(strong, nonatomic) MactopRow *cpuPSparkItem;
@property(strong, nonatomic) MactopRow *cpuSSparkItem;
@property(strong, nonatomic) MactopRow *gpuSparkItem;
@property(strong, nonatomic) MactopRow *aneSparkItem;
@property(strong, nonatomic) MactopRow *thermalSparkItem;
@property(strong, nonatomic) MactopRow *memSparkItem;
@property(strong, nonatomic) MactopRow *diskSparkItem;
@property(strong, nonatomic) MactopRow *netSparkItem;
@property(strong, nonatomic) MactopRow *powerSparkItem;
@property(strong, nonatomic) MactopRow *loadSparkItem;
@property(strong, nonatomic) MactopRow *fanHeaderItem;
@property(strong, nonatomic) MactopRow *fan0Item;
@property(strong, nonatomic) MactopRow *fan1Item;
@property(strong, nonatomic) MactopRow *fan2Item;
@property(strong, nonatomic) MactopRow *fan3Item;
@property(strong, nonatomic) MactopRow *fanSepItem;
- (void)performMetricUpdate:(NSValue *)val;
- (void)openSettings:(id)sender;
- (void)showHistoryTab:(id)sender;
- (void)showProcessTab:(id)sender;
- (void)statusBarClicked:(id)sender;
@end

@interface MactopFlippedView : NSView
@end
@implementation MactopFlippedView
- (BOOL)isFlipped {
  return YES;
}
@end

// ---- Settings Window Controller ----

@interface MactopSettingsCardView : NSView
@end
@implementation MactopSettingsCardView
- (BOOL)isFlipped {
  return YES;
}
- (void)drawRect:(NSRect)dirtyRect {
  BOOL dark = NO;
  if (@available(macOS 10.14, *)) {
    NSAppearanceName match = [self.effectiveAppearance
        bestMatchFromAppearancesWithNames:@[
          NSAppearanceNameAqua, NSAppearanceNameDarkAqua
        ]];
    dark = [match isEqualToString:NSAppearanceNameDarkAqua];
  }
  NSRect r = NSInsetRect(self.bounds, 0.5, 0.5);
  NSBezierPath *path =
      [NSBezierPath bezierPathWithRoundedRect:r xRadius:12 yRadius:12];
  [[NSColor colorWithWhite:dark ? 1.0 : 0.0 alpha:dark ? 0.055 : 0.035] set];
  [path fill];
  [[NSColor colorWithWhite:dark ? 1.0 : 0.0 alpha:dark ? 0.11 : 0.08] set];
  [path setLineWidth:1.0];
  [path stroke];
}
@end

@interface SettingsWindowController : NSWindowController <NSWindowDelegate>
@property(strong) NSSwitch *cpuCheck;
@property(strong) NSSwitch *gpuCheck;
@property(strong) NSSwitch *aneCheck;
@property(strong) NSSwitch *memCheck;
@property(strong) NSSwitch *powerCheck;
@property(strong) NSSwitch *percentCheck;
@property(strong) NSSwitch *effectiveCheck;
@property(strong) NSSwitch *gpuAreaCheck;
@property(strong) NSSwitch *coresCheck;
@property(strong) NSSwitch *tempFansCheck;
@property(strong) NSSwitch *systemColorsCheck;
@property(strong) NSSwitch *colorGraphsCheck;
@property(strong) NSTextField *coresLabel;
@property(strong) NSTextField *gpuAreaLabel;
@property(strong) NSSlider *spacingSlider;
@property(strong) NSTextField *spacingLabel;
@property(strong) NSSlider *fontSizeSlider;
@property(strong) NSTextField *fontSizeLabel;
@property(strong) NSSlider *powerFontSlider;
@property(strong) NSTextField *powerFontLabel;
@property(strong) NSSlider *historySlider;
@property(strong) NSTextField *historyLabel;
@property(strong) NSColorWell *cpuColorWell;
@property(strong) NSColorWell *gpuColorWell;
@property(strong) NSColorWell *aneColorWell;
@property(strong) NSColorWell *memColorWell;
@property(strong) NSColorWell *labelColorWell;
@property(strong) NSMutableArray<NSTextField *> *colorLabels;
@property(strong) NSPopUpButton *cpuIconPopup;
@property(strong) NSPopUpButton *gpuIconPopup;
@property(strong) NSPopUpButton *aneIconPopup;
@property(strong) NSPopUpButton *memIconPopup;
@property(strong) NSPopUpButton *powerIconPopup;
@end

@implementation SettingsWindowController

- (instancetype)init {
  NSRect frame = NSMakeRect(0, 0, 660, 500);
  NSWindow *window = [[NSWindow alloc]
      initWithContentRect:frame
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                          NSWindowStyleMaskMiniaturizable |
                          NSWindowStyleMaskFullSizeContentView
                  backing:NSBackingStoreBuffered
                    defer:NO];
  window.title = localize(@"Menu_SettingsTitle");
  window.titlebarAppearsTransparent = YES;
  if (@available(macOS 11.0, *)) {
    window.toolbarStyle = NSWindowToolbarStyleUnified;
  }

  NSVisualEffectView *effectView =
      [[NSVisualEffectView alloc] initWithFrame:frame];
  effectView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  effectView.material = NSVisualEffectMaterialUnderWindowBackground;
  effectView.state = NSVisualEffectStateActive;
  window.contentView = effectView;
  window.opaque = NO;
  window.backgroundColor = [NSColor clearColor];

  self = [super initWithWindow:window];
  if (self) {
    MactopFlippedView *content = [[MactopFlippedView alloc] initWithFrame:frame];
    [effectView addSubview:content];
    NSSize size = [self buildUI:content];
    CGFloat titleBarH =
        window.frame.size.height - window.contentLayoutRect.size.height;
    [window setContentSize:NSMakeSize(size.width, size.height + titleBarH)];
    content.frame = NSMakeRect(0, 0, size.width, size.height);
    [window center];
  }
  return self;
}

static NSString *settingsHeaderTitle(NSString *key) {
  NSString *title = localize(key);
  for (NSString *colon in @[ @":", @"：" ]) {
    if ([title hasSuffix:colon])
      title = [title substringToIndex:title.length - colon.length];
  }
  return [title stringByTrimmingCharactersInSet:[NSCharacterSet
                                                    whitespaceCharacterSet]];
}

static NSImage *settingsSymbol(NSString *name, CGFloat pt, NSColor *tint) {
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

- (void)addSectionHeader:(NSString *)key
                  symbol:(NSString *)symbolName
                      to:(NSView *)view
                     atX:(CGFloat)x
                       y:(CGFloat)y
                   width:(CGFloat)width {
  CGFloat tx = x;
  NSImage *sym =
      settingsSymbol(symbolName, 12.5, [NSColor secondaryLabelColor]);
  if (sym) {
    NSImageView *iv =
        [[NSImageView alloc] initWithFrame:NSMakeRect(x, y + 1, 16, 16)];
    iv.image = sym;
    iv.imageScaling = NSImageScaleProportionallyDown;
    [view addSubview:iv];
    tx += 20;
  }
  NSTextField *header = [NSTextField labelWithString:settingsHeaderTitle(key)];
  header.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
  header.textColor = [NSColor secondaryLabelColor];
  header.frame = NSMakeRect(tx, y, width - (tx - x), 18);
  [view addSubview:header];
}

- (void)addCardDividerTo:(NSView *)card atY:(CGFloat)y width:(CGFloat)width {
  NSBox *div =
      [[NSBox alloc] initWithFrame:NSMakeRect(14, y, width - 28, 1)];
  div.boxType = NSBoxSeparator;
  div.alphaValue = 0.65;
  [card addSubview:div];
}

- (NSSwitch *)addSwitchRow:(NSString *)key
                    symbol:(NSString *)symbolName
                    indent:(CGFloat)indent
                        to:(NSView *)card
                       atY:(CGFloat)y
                     width:(CGFloat)width
                  outLabel:(NSTextField *__strong *)outLabel {
  CGFloat padX = 14 + indent;
  CGFloat tx = padX;
  NSImage *sym = settingsSymbol(symbolName, 13, [NSColor secondaryLabelColor]);
  if (sym) {
    NSImageView *iv =
        [[NSImageView alloc] initWithFrame:NSMakeRect(padX, y + 7, 16, 16)];
    iv.image = sym;
    iv.imageScaling = NSImageScaleProportionallyDown;
    [card addSubview:iv];
    tx += 22;
  }

  NSSwitch *sw = [[NSSwitch alloc] initWithFrame:NSMakeRect(0, 0, 38, 22)];
  sw.controlSize = NSControlSizeMini;
  NSSize ss = sw.intrinsicContentSize;
  if (ss.width <= 0 || ss.height <= 0) {
    [sw sizeToFit];
    ss = sw.frame.size;
  }
  sw.frame = NSMakeRect(width - 14 - ss.width, y + (30 - ss.height) / 2.0,
                        ss.width, ss.height);
  sw.target = self;
  sw.action = @selector(toggleChanged:);
  [card addSubview:sw];

  NSTextField *label = [NSTextField labelWithString:localize(key)];
  label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
  label.textColor = [NSColor labelColor];
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  label.frame = NSMakeRect(tx, y + 6, sw.frame.origin.x - tx - 10, 18);
  [card addSubview:label];
  if (outLabel)
    *outLabel = label;
  return sw;
}

- (NSSlider *)addSliderRow:(NSString *)key
                        to:(NSView *)card
                       atY:(CGFloat)y
                     width:(CGFloat)width
                       min:(double)min
                       max:(double)max
                valueLabel:(NSTextField *__strong *)valueLabel {
  CGFloat padX = 14;
  CGFloat innerW = width - 2 * padX;
  CGFloat badgeW = 54;

  NSTextField *label = [NSTextField labelWithString:settingsHeaderTitle(key)];
  label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
  label.textColor = [NSColor labelColor];
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  label.frame = NSMakeRect(padX, y + 12, innerW - badgeW - 8, 18);
  [card addSubview:label];

  NSTextField *value = [NSTextField labelWithString:@""];
  value.font = [NSFont monospacedDigitSystemFontOfSize:12
                                                weight:NSFontWeightMedium];
  value.textColor = [NSColor secondaryLabelColor];
  value.alignment = NSTextAlignmentRight;
  value.frame = NSMakeRect(width - padX - badgeW, y + 12, badgeW, 18);
  [card addSubview:value];
  *valueLabel = value;

  NSSlider *slider =
      [[NSSlider alloc] initWithFrame:NSMakeRect(padX, y + 36, innerW, 20)];
  slider.minValue = min;
  slider.maxValue = max;
  slider.controlSize = NSControlSizeSmall;
  slider.target = self;
  slider.action = @selector(sliderChanged:);
  [card addSubview:slider];
  return slider;
}

- (NSColorWell *)addColorChip:(NSString *)key
                           to:(NSView *)card
                          atX:(CGFloat)x
                            y:(CGFloat)y
                        width:(CGFloat)chipW {
  NSColorWell *well =
      [[NSColorWell alloc] initWithFrame:NSMakeRect(x + (chipW - 38) / 2.0, y,
                                                    38, 24)];
  if (@available(macOS 13.0, *)) {
    well.colorWellStyle = NSColorWellStyleMinimal;
  }
  well.target = self;
  well.action = @selector(colorChanged:);
  [card addSubview:well];

  NSTextField *label =
      [NSTextField labelWithString:settingsHeaderTitle(key)];
  label.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  label.alignment = NSTextAlignmentCenter;
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  label.frame = NSMakeRect(x, y + 27, chipW, 16);
  [card addSubview:label];
  if (!_colorLabels)
    _colorLabels = [NSMutableArray array];
  [_colorLabels addObject:label];
  return well;
}

static NSArray<NSArray<NSString *> *> *sharedIconCatalog(void) {
  static NSArray<NSArray<NSString *> *> *catalog = nil;
  if (!catalog) {
    catalog = @[
      @[ @"", @"Compute" ],
      @[ @"cpu", @"Chip" ],
      @[ @"cpu.fill", @"Chip Fill" ],
      @[ @"square.grid.2x2", @"4-Core" ],
      @[ @"square.grid.2x2.fill", @"4-Core Fill" ],
      @[ @"square.grid.3x3", @"Grid" ],
      @[ @"square.grid.3x3.fill", @"Grid Fill" ],
      @[ @"desktopcomputer", @"Desktop" ],
      @[ @"laptopcomputer", @"Laptop" ],
      @[ @"macmini", @"Mac mini" ],
      @[ @"server.rack", @"Server" ],
      @[ @"terminal", @"Terminal" ],
      @[ @"terminal.fill", @"Term Fill" ],
      @[ @"gearshape", @"Gear" ],
      @[ @"gearshape.fill", @"Gear Fill" ],
      @[ @"", @"Graphics" ],
      @[ @"cube", @"Cube" ],
      @[ @"cube.fill", @"Cube Fill" ],
      @[ @"cube.transparent", @"Wireframe" ],
      @[ @"square.3.layers.3d", @"3D Layers" ],
      @[ @"display", @"Display" ],
      @[ @"sparkles", @"Sparkles" ],
      @[ @"sparkle", @"Sparkle" ],
      @[ @"wand.and.stars", @"Magic" ],
      @[ @"paintpalette", @"Palette" ],
      @[ @"gamecontroller", @"Gaming" ],
      @[ @"gamecontroller.fill", @"Game Fill" ],
      @[ @"hexagon", @"Hexagon" ],
      @[ @"hexagon.fill", @"Hex Fill" ],
      @[ @"", @"Neural & Data" ],
      @[ @"brain", @"Brain" ],
      @[ @"brain.head.profile", @"Neural" ],
      @[ @"atom", @"Atom" ],
      @[ @"network", @"Network" ],
      @[ @"waveform.path.ecg", @"Pulse" ],
      @[ @"waveform", @"Waveform" ],
      @[ @"chart.bar.fill", @"Bars" ],
      @[ @"chart.xyaxis.line", @"Chart" ],
      @[ @"function", @"Math" ],
      @[ @"", @"Memory & Storage" ],
      @[ @"memorychip", @"Memory" ],
      @[ @"memorychip.fill", @"Mem Fill" ],
      @[ @"internaldrive", @"Drive" ],
      @[ @"internaldrive.fill", @"Drive Fill" ],
      @[ @"externaldrive", @"Ext Drive" ],
      @[ @"cylinder", @"Cylinder" ],
      @[ @"cylinder.split.1x2", @"Split" ],
      @[ @"square.stack.3d.up", @"Stack" ],
      @[ @"square.stack.3d.up.fill", @"Stack Fill" ],
      @[ @"tray.full", @"Buffer" ],
      @[ @"", @"Power & Thermal" ],
      @[ @"bolt.fill", @"Bolt" ],
      @[ @"bolt", @"Bolt Line" ],
      @[ @"bolt.circle.fill", @"Bolt Ring" ],
      @[ @"bolt.horizontal.fill", @"Surge" ],
      @[ @"flame", @"Flame" ],
      @[ @"flame.fill", @"Flame Fill" ],
      @[ @"powerplug.fill", @"Plug" ],
      @[ @"battery.100", @"Battery" ],
      @[ @"thermometer", @"Thermal" ],
      @[ @"fanblades.fill", @"Fan" ],
      @[ @"gauge", @"Gauge" ],
      @[ @"speedometer", @"Speed" ],
      @[ @"", @"Symbols" ],
      @[ @"hare.fill", @"Fast" ],
      @[ @"tortoise.fill", @"Slow" ],
      @[ @"star.fill", @"Star" ],
      @[ @"diamond.fill", @"Diamond" ],
      @[ @"circle.fill", @"Dot" ],
      @[ @"shield.fill", @"Shield" ],
      @[ @"crown.fill", @"Crown" ],
      @[ @"heart.fill", @"Heart" ],
      @[ @"applelogo", @"Apple" ],
    ];
  }
  return catalog;
}

static const NSInteger kCustomIconItemTag = 9999;

- (NSPopUpButton *)addIconPicker:(NSString *)key
                     letterLabel:(NSString *)letterLabel
                              to:(NSView *)card
                             atX:(CGFloat)x
                               y:(CGFloat)y
                           width:(CGFloat)chipW {
  NSPopUpButton *popup = [[NSPopUpButton alloc]
      initWithFrame:NSMakeRect(x + 4, y, chipW - 8, 24)
          pullsDown:NO];
  popup.controlSize = NSControlSizeSmall;
  popup.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  popup.target = self;
  popup.action = @selector(iconChanged:);

  if (letterLabel.length > 0) {
    NSMenuItem *letterItem = [[NSMenuItem alloc]
        initWithTitle:[NSString stringWithFormat:@"Letter %@", letterLabel]
               action:nil
        keyEquivalent:@""];
    letterItem.representedObject = @"letter";
    [popup.menu addItem:letterItem];
  }

  NSMenuItem *noneItem = [[NSMenuItem alloc] initWithTitle:@"None"
                                                    action:nil
                                             keyEquivalent:@""];
  noneItem.representedObject = @"none";
  [popup.menu addItem:noneItem];

  NSMenuItem *customItem = [[NSMenuItem alloc] initWithTitle:@"Custom…"
                                                      action:nil
                                               keyEquivalent:@""];
  customItem.representedObject = @"__custom__";
  NSImage *customImg = settingsSymbol(@"magnifyingglass", 12, [NSColor labelColor]);
  if (customImg)
    customItem.image = customImg;
  [popup.menu addItem:customItem];

  for (NSArray<NSString *> *entry in sharedIconCatalog()) {
    NSString *sym = entry[0];
    NSString *title = entry[1];
    if (sym.length == 0) {
      [popup.menu addItem:[NSMenuItem separatorItem]];
      if (@available(macOS 14.0, *)) {
        [popup.menu addItem:[NSMenuItem sectionHeaderWithTitle:title]];
      }
      continue;
    }
    NSImage *img = settingsSymbol(sym, 12, [NSColor labelColor]);
    if (!img)
      continue;
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title
                                                  action:nil
                                           keyEquivalent:@""];
    item.representedObject = sym;
    item.image = img;
    [popup.menu addItem:item];
  }
  [card addSubview:popup];

  NSTextField *label =
      [NSTextField labelWithString:settingsHeaderTitle(key)];
  label.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  label.textColor = [NSColor secondaryLabelColor];
  label.alignment = NSTextAlignmentCenter;
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  label.frame = NSMakeRect(x, y + 28, chipW, 16);
  [card addSubview:label];
  return popup;
}

static void selectIconPopup(NSPopUpButton *popup, const char *rawValue,
                            NSString *defaultSym) {
  for (NSInteger i = popup.numberOfItems - 1; i >= 0; i--) {
    if ([popup itemAtIndex:i].tag == kCustomIconItemTag) {
      [popup removeItemAtIndex:i];
    }
  }
  NSString *cur =
      (rawValue && rawValue[0]) ? [NSString stringWithUTF8String:rawValue] : @"";
  if (cur.length == 0)
    cur = defaultSym;
  for (NSInteger i = 0; i < popup.numberOfItems; i++) {
    NSString *rep = [popup itemAtIndex:i].representedObject;
    if (rep && [rep caseInsensitiveCompare:cur] == NSOrderedSame) {
      [popup selectItemAtIndex:i];
      return;
    }
  }
  if (cur.length > 0) {
    NSMenuItem *custom = [[NSMenuItem alloc] initWithTitle:cur
                                                    action:nil
                                             keyEquivalent:@""];
    custom.representedObject = cur;
    custom.tag = kCustomIconItemTag;
    NSImage *img = settingsSymbol(cur, 12, [NSColor labelColor]);
    if (img)
      custom.image = img;
    [popup.menu insertItem:custom atIndex:0];
    [popup selectItem:custom];
  } else {
    [popup selectItemAtIndex:0];
  }
}

- (NSSize)buildUI:(NSView *)view {
  const CGFloat margin = 20, colGap = 16;
  const CGFloat leftW = 316, rightW = 292;
  const CGFloat leftX = margin, rightX = margin + leftW + colGap;
  const CGFloat totalW = rightX + rightW + margin;
  const CGFloat rowH = 30;
  const CGFloat sliderRowH = 75;

  CGFloat y = 14;
  [self addSectionHeader:@"Menu_SectionItems"
                  symbol:@"menubar.rectangle"
                      to:view
                     atX:leftX + 4
                       y:y
                   width:leftW];
  [self addSectionHeader:@"Menu_SectionSize"
                  symbol:@"slider.horizontal.3"
                      to:view
                     atX:rightX + 4
                       y:y
                   width:rightW];
  y += 22;

  CGFloat leftCardH = 10 * rowH + 12;
  MactopSettingsCardView *leftCard = [[MactopSettingsCardView alloc]
      initWithFrame:NSMakeRect(leftX, y, leftW, leftCardH)];
  [view addSubview:leftCard];

  CGFloat cy = 6;
  NSTextField *tmpLbl = nil;
  _cpuCheck = [self addSwitchRow:@"Menu_ShowCPUBar"
                          symbol:@"cpu"
                          indent:0
                              to:leftCard
                             atY:cy
                           width:leftW
                        outLabel:NULL];
  cy += rowH;
  [self addCardDividerTo:leftCard atY:cy width:leftW];
  _coresCheck = [self addSwitchRow:@"Menu_ShowCPUCores"
                            symbol:@"square.grid.3x3"
                            indent:14
                                to:leftCard
                               atY:cy
                             width:leftW
                          outLabel:&tmpLbl];
  _coresLabel = tmpLbl;
  cy += rowH;
  [self addCardDividerTo:leftCard atY:cy width:leftW];
  _gpuCheck = [self addSwitchRow:@"Menu_ShowGPUBar"
                          symbol:@"cube"
                          indent:0
                              to:leftCard
                             atY:cy
                           width:leftW
                        outLabel:NULL];
  cy += rowH;
  [self addCardDividerTo:leftCard atY:cy width:leftW];
  _aneCheck = [self addSwitchRow:@"Menu_ShowANEBar"
                          symbol:@"brain"
                          indent:0
                              to:leftCard
                             atY:cy
                           width:leftW
                        outLabel:NULL];
  cy += rowH;
  [self addCardDividerTo:leftCard atY:cy width:leftW];
  _memCheck = [self addSwitchRow:@"Menu_ShowMemoryBar"
                          symbol:@"memorychip"
                          indent:0
                              to:leftCard
                             atY:cy
                           width:leftW
                        outLabel:NULL];
  cy += rowH;
  [self addCardDividerTo:leftCard atY:cy width:leftW];
  _tempFansCheck = [self addSwitchRow:@"Menu_ShowTempFans"
                               symbol:@"thermometer.medium"
                               indent:0
                                   to:leftCard
                                  atY:cy
                                width:leftW
                             outLabel:NULL];
  cy += rowH;
  [self addCardDividerTo:leftCard atY:cy width:leftW];
  _powerCheck = [self addSwitchRow:@"Menu_ShowWattageInMenuBar"
                            symbol:@"bolt.fill"
                            indent:0
                                to:leftCard
                               atY:cy
                             width:leftW
                          outLabel:NULL];
  cy += rowH;
  [self addCardDividerTo:leftCard atY:cy width:leftW];
  _percentCheck = [self addSwitchRow:@"Menu_ShowPercentages"
                              symbol:@"percent"
                              indent:0
                                  to:leftCard
                                 atY:cy
                               width:leftW
                            outLabel:NULL];
  cy += rowH;
  [self addCardDividerTo:leftCard atY:cy width:leftW];
  _effectiveCheck = [self addSwitchRow:@"Menu_ShowEffectiveUsage"
                                symbol:@"gauge.with.dots.needle.67percent"
                                indent:0
                                    to:leftCard
                                   atY:cy
                                 width:leftW
                              outLabel:NULL];
  _effectiveCheck.toolTip = localize(@"Menu_EffectiveUsageHint");
  cy += rowH;
  [self addCardDividerTo:leftCard atY:cy width:leftW];
  _gpuAreaCheck = [self addSwitchRow:@"Menu_GPUArea"
                              symbol:@"chart.bar.xaxis"
                              indent:14
                                  to:leftCard
                                 atY:cy
                               width:leftW
                            outLabel:&tmpLbl];
  _gpuAreaLabel = tmpLbl;
  _gpuAreaCheck.toolTip = localize(@"Menu_GPUAreaHint");

  CGFloat rightCardH = 4 * sliderRowH + 12;
  MactopSettingsCardView *rightCard = [[MactopSettingsCardView alloc]
      initWithFrame:NSMakeRect(rightX, y, rightW, rightCardH)];
  [view addSubview:rightCard];

  CGFloat ry = 6;
  NSTextField *value = nil;
  _spacingSlider = [self addSliderRow:@"Menu_ItemSpacing"
                                   to:rightCard
                                  atY:ry
                                width:rightW
                                  min:0
                                  max:24
                           valueLabel:&value];
  _spacingLabel = value;
  ry += sliderRowH;
  [self addCardDividerTo:rightCard atY:ry width:rightW];
  _fontSizeSlider = [self addSliderRow:@"Menu_BarFontSize"
                                    to:rightCard
                                   atY:ry
                                 width:rightW
                                   min:8
                                   max:16
                            valueLabel:&value];
  _fontSizeLabel = value;
  ry += sliderRowH;
  [self addCardDividerTo:rightCard atY:ry width:rightW];
  _powerFontSlider = [self addSliderRow:@"Menu_WattageFontSize"
                                     to:rightCard
                                    atY:ry
                                  width:rightW
                                    min:8
                                    max:16
                             valueLabel:&value];
  _powerFontLabel = value;
  ry += sliderRowH;
  [self addCardDividerTo:rightCard atY:ry width:rightW];
  _historySlider = [self addSliderRow:@"Menu_HistoryMinutes"
                                   to:rightCard
                                  atY:ry
                                width:rightW
                                  min:1
                                  max:30
                           valueLabel:&value];
  _historyLabel = value;

  CGFloat colorY = y + MAX(leftCardH, rightCardH) + 16;
  [self addSectionHeader:@"Menu_Colors"
                  symbol:@"paintpalette"
                      to:view
                     atX:leftX + 4
                       y:colorY
                   width:totalW - 2 * margin];
  colorY += 22;

  CGFloat colorCardW = totalW - 2 * margin;
  CGFloat colorCardH = rowH * 2 + 58 + 12;
  MactopSettingsCardView *colorCard = [[MactopSettingsCardView alloc]
      initWithFrame:NSMakeRect(leftX, colorY, colorCardW, colorCardH)];
  [view addSubview:colorCard];

  CGFloat ccy = 6;
  _systemColorsCheck = [self addSwitchRow:@"Menu_UseSystemColors"
                                   symbol:@"circle.lefthalf.filled"
                                   indent:0
                                       to:colorCard
                                      atY:ccy
                                    width:colorCardW
                                 outLabel:NULL];
  ccy += rowH;
  [self addCardDividerTo:colorCard atY:ccy width:colorCardW];
  _colorGraphsCheck = [self addSwitchRow:@"Menu_ColorGraphs"
                                  symbol:@"waveform.path.ecg"
                                  indent:0
                                      to:colorCard
                                     atY:ccy
                                   width:colorCardW
                                outLabel:NULL];
  ccy += rowH;
  [self addCardDividerTo:colorCard atY:ccy width:colorCardW];
  ccy += 10;

  CGFloat chipW = floor((colorCardW - 28) / 5.0);
  CGFloat chipX = 14;
  _cpuColorWell =
      [self addColorChip:@"Menu_CPU" to:colorCard atX:chipX y:ccy width:chipW];
  chipX += chipW;
  _gpuColorWell =
      [self addColorChip:@"Menu_GPU" to:colorCard atX:chipX y:ccy width:chipW];
  chipX += chipW;
  _aneColorWell = [self addColorChip:@"Overlay_ANE"
                                  to:colorCard
                                 atX:chipX
                                   y:ccy
                               width:chipW];
  chipX += chipW;
  _memColorWell =
      [self addColorChip:@"Menu_RAM" to:colorCard atX:chipX y:ccy width:chipW];
  chipX += chipW;
  _labelColorWell = [self addColorChip:@"Menu_LabelText"
                                    to:colorCard
                                   atX:chipX
                                     y:ccy
                                 width:chipW];

  CGFloat iconY = colorY + colorCardH + 16;
  [self addSectionHeader:@"Menu_Icons"
                  symbol:@"sparkles.rectangle.stack"
                      to:view
                     atX:leftX + 4
                       y:iconY
                   width:colorCardW];
  iconY += 22;

  CGFloat iconCardH = 66;
  MactopSettingsCardView *iconCard = [[MactopSettingsCardView alloc]
      initWithFrame:NSMakeRect(leftX, iconY, colorCardW, iconCardH)];
  [view addSubview:iconCard];

  CGFloat ix = 14;
  CGFloat iy = 12;
  _cpuIconPopup = [self addIconPicker:@"Menu_CPU"
                          letterLabel:@"C"
                                   to:iconCard
                                  atX:ix
                                    y:iy
                                width:chipW];
  ix += chipW;
  _gpuIconPopup = [self addIconPicker:@"Menu_GPU"
                          letterLabel:@"G"
                                   to:iconCard
                                  atX:ix
                                    y:iy
                                width:chipW];
  ix += chipW;
  _aneIconPopup = [self addIconPicker:@"Overlay_ANE"
                          letterLabel:@"A"
                                   to:iconCard
                                  atX:ix
                                    y:iy
                                width:chipW];
  ix += chipW;
  _memIconPopup = [self addIconPicker:@"Menu_RAM"
                          letterLabel:@"M"
                                   to:iconCard
                                  atX:ix
                                    y:iy
                                width:chipW];
  ix += chipW;
  _powerIconPopup = [self addIconPicker:@"Menu_Power"
                            letterLabel:nil
                                     to:iconCard
                                    atX:ix
                                      y:iy
                                  width:chipW];

  CGFloat footerY = iconY + iconCardH + 16;
  NSButton *resetBtn = [NSButton buttonWithTitle:localize(@"Menu_ResetDefaults")
                                          target:self
                                          action:@selector(resetDefaults:)];
  resetBtn.bezelStyle = NSBezelStylePush;
  resetBtn.controlSize = NSControlSizeRegular;
  [resetBtn sizeToFit];
  resetBtn.frame = NSMakeRect(margin, footerY,
                              MAX(116, resetBtn.frame.size.width + 12), 28);
  [view addSubview:resetBtn];

  NSButton *doneBtn = [NSButton buttonWithTitle:localize(@"Overlay_Done")
                                         target:self
                                         action:@selector(closeSettings:)];
  doneBtn.bezelStyle = NSBezelStylePush;
  doneBtn.keyEquivalent = @"\r";
  if (@available(macOS 11.0, *)) {
    doneBtn.hasDestructiveAction = NO;
  }
  [doneBtn sizeToFit];
  CGFloat doneW = MAX(84, doneBtn.frame.size.width + 24);
  doneBtn.frame = NSMakeRect(totalW - margin - doneW, footerY, doneW, 28);
  [view addSubview:doneBtn];

  return NSMakeSize(totalW, footerY + 28 + 18);
}

- (void)closeSettings:(id)sender {
  [self.window close];
}

- (void)resetDefaults:(id)sender {
  g_config.show_cpu = 1;
  g_config.show_gpu = 1;
  g_config.show_ane = 1;
  g_config.show_memory = 1;
  g_config.show_power = 1;
  g_config.show_percent = 0;
  g_config.show_effective = 0;
  g_config.show_cpu_cores = 0;
  g_config.show_temp_fans = 0;
  g_config.gpu_area = 0;
  g_config.item_spacing = 6;
  g_config.font_size = 10;
  g_config.power_font_size = 11;
  g_config.history_minutes = 5;
  g_config.system_colors = 1;
  g_config.color_graphs = 1;
  g_config.cpu_color[0] = '\0';
  g_config.gpu_color[0] = '\0';
  g_config.ane_color[0] = '\0';
  g_config.mem_color[0] = '\0';
  g_config.label_color[0] = '\0';
  strlcpy(g_config.bar_order, "cpu,gpu,ane,memory", sizeof(g_config.bar_order));
  g_config.cpu_icon[0] = '\0';
  g_config.gpu_icon[0] = '\0';
  g_config.ane_icon[0] = '\0';
  g_config.mem_icon[0] = '\0';
  g_config.power_icon[0] = '\0';
  [self syncUI];
  refreshAllMenuColors();
  persistConfig();
  resetPanelLayout();
}

- (void)showWindow:(id)sender {
  [self syncUI];
  [super showWindow:sender];
  [NSApp activateIgnoringOtherApps:YES];
}

- (void)syncUI {
  _cpuCheck.state =
      g_config.show_cpu ? NSControlStateValueOn : NSControlStateValueOff;
  _gpuCheck.state =
      g_config.show_gpu ? NSControlStateValueOn : NSControlStateValueOff;
  _aneCheck.state =
      g_config.show_ane ? NSControlStateValueOn : NSControlStateValueOff;
  _memCheck.state =
      g_config.show_memory ? NSControlStateValueOn : NSControlStateValueOff;
  _powerCheck.state =
      g_config.show_power ? NSControlStateValueOn : NSControlStateValueOff;
  _percentCheck.state =
      g_config.show_percent ? NSControlStateValueOn : NSControlStateValueOff;
  _effectiveCheck.state =
      g_config.show_effective ? NSControlStateValueOn : NSControlStateValueOff;
  _coresCheck.state =
      g_config.show_cpu_cores ? NSControlStateValueOn : NSControlStateValueOff;
  _tempFansCheck.state =
      g_config.show_temp_fans ? NSControlStateValueOn : NSControlStateValueOff;
  _gpuAreaCheck.state =
      g_config.gpu_area ? NSControlStateValueOn : NSControlStateValueOff;
  _gpuAreaCheck.enabled = g_config.show_effective != 0;
  _gpuAreaLabel.textColor = g_config.show_effective != 0
                                ? [NSColor labelColor]
                                : [NSColor disabledControlTextColor];
  _systemColorsCheck.state =
      useSystemColors() ? NSControlStateValueOn : NSControlStateValueOff;
  _colorGraphsCheck.state =
      useColorGraphs() ? NSControlStateValueOn : NSControlStateValueOff;
  _coresCheck.enabled = g_config.show_cpu != 0;
  _coresLabel.textColor = g_config.show_cpu != 0
                              ? [NSColor labelColor]
                              : [NSColor disabledControlTextColor];
  [self syncColorWellsEnabled];

  _spacingSlider.integerValue = g_config.item_spacing;
  _spacingLabel.stringValue =
      [NSString stringWithFormat:@"%d pt", g_config.item_spacing];

  _fontSizeSlider.integerValue = g_config.font_size;
  _fontSizeLabel.stringValue =
      [NSString stringWithFormat:@"%d pt", g_config.font_size];

  _powerFontSlider.integerValue = g_config.power_font_size;
  _powerFontLabel.stringValue =
      [NSString stringWithFormat:@"%d pt", g_config.power_font_size];

  _historySlider.integerValue = g_config.history_minutes;
  _historyLabel.stringValue =
      [NSString stringWithFormat:@"%d min", g_config.history_minutes];

  _cpuColorWell.color = cpuColor();
  _gpuColorWell.color = gpuColor();
  _aneColorWell.color = aneColor();
  _memColorWell.color = memColor();
  _labelColorWell.color = menuBarLabelColor();
  selectIconPopup(_cpuIconPopup, g_config.cpu_icon, @"cpu");
  selectIconPopup(_gpuIconPopup, g_config.gpu_icon, @"cube");
  selectIconPopup(_aneIconPopup, g_config.ane_icon, @"brain");
  selectIconPopup(_memIconPopup, g_config.mem_icon, @"memorychip");
  selectIconPopup(_powerIconPopup, g_config.power_icon, @"bolt.fill");
}

- (void)syncColorWellsEnabled {
  BOOL custom = !useSystemColors();
  for (NSColorWell *well in @[
         _cpuColorWell, _gpuColorWell, _aneColorWell, _memColorWell,
         _labelColorWell
       ]) {
    well.enabled = custom;
    well.alphaValue = custom ? 1.0 : 0.35;
    if (!custom && well.active)
      [well deactivate];
  }
  for (NSTextField *label in _colorLabels) {
    label.textColor = custom ? [NSColor secondaryLabelColor]
                             : [NSColor disabledControlTextColor];
  }
}

- (void)toggleChanged:(id)sender {
  g_config.show_cpu = _cpuCheck.state == NSControlStateValueOn;
  g_config.show_gpu = _gpuCheck.state == NSControlStateValueOn;
  g_config.show_ane = _aneCheck.state == NSControlStateValueOn;
  g_config.show_memory = _memCheck.state == NSControlStateValueOn;
  g_config.show_power = _powerCheck.state == NSControlStateValueOn;
  g_config.show_percent = _percentCheck.state == NSControlStateValueOn;
  g_config.show_effective = _effectiveCheck.state == NSControlStateValueOn;
  g_config.show_cpu_cores = _coresCheck.state == NSControlStateValueOn;
  g_config.show_temp_fans = _tempFansCheck.state == NSControlStateValueOn;
  g_config.gpu_area = _gpuAreaCheck.state == NSControlStateValueOn;
  _gpuAreaCheck.enabled = g_config.show_effective != 0;
  _gpuAreaLabel.textColor = g_config.show_effective != 0
                                ? [NSColor labelColor]
                                : [NSColor disabledControlTextColor];
  g_config.system_colors = _systemColorsCheck.state == NSControlStateValueOn;
  g_config.color_graphs = _colorGraphsCheck.state == NSControlStateValueOn;
  _coresCheck.enabled = g_config.show_cpu != 0;
  _coresLabel.textColor = g_config.show_cpu != 0
                              ? [NSColor labelColor]
                              : [NSColor disabledControlTextColor];
  [self syncColorWellsEnabled];
  refreshAllMenuColors();
  persistConfig();
}

- (void)sliderChanged:(id)sender {
  g_config.item_spacing = _spacingSlider.intValue;
  _spacingLabel.stringValue =
      [NSString stringWithFormat:@"%d pt", g_config.item_spacing];

  g_config.font_size = _fontSizeSlider.intValue;
  _fontSizeLabel.stringValue =
      [NSString stringWithFormat:@"%d pt", g_config.font_size];

  g_config.power_font_size = _powerFontSlider.intValue;
  _powerFontLabel.stringValue =
      [NSString stringWithFormat:@"%d pt", g_config.power_font_size];

  g_config.history_minutes = _historySlider.intValue;
  _historyLabel.stringValue =
      [NSString stringWithFormat:@"%d min", g_config.history_minutes];

  MactopMenuBarDelegate *delegate = (MactopMenuBarDelegate *)[NSApp delegate];
  if (delegate && delegate.statusItem) {
    delegate.statusItem.button.font = [NSFont
        monospacedDigitSystemFontOfSize:(CGFloat)g_config.power_font_size
                                 weight:NSFontWeightMedium];
  }

  persistConfig();
}

- (void)colorChanged:(id)sender {
  void (^updateColor)(char *, NSColor *) = ^(char *dest, NSColor *c) {
    NSString *hex = hexFromColor(c);
    strlcpy(dest, [hex UTF8String], 8);
  };

  if (sender == _cpuColorWell)
    updateColor(g_config.cpu_color, _cpuColorWell.color);
  if (sender == _gpuColorWell)
    updateColor(g_config.gpu_color, _gpuColorWell.color);
  if (sender == _aneColorWell)
    updateColor(g_config.ane_color, _aneColorWell.color);
  if (sender == _memColorWell)
    updateColor(g_config.mem_color, _memColorWell.color);
  if (sender == _labelColorWell)
    updateColor(g_config.label_color, _labelColorWell.color);
  refreshAllMenuColors();
  persistConfig();
}

- (void)iconChanged:(id)sender {
  char *dest = NULL;
  NSString *defaultSym = @"";
  NSPopUpButton *popup = (NSPopUpButton *)sender;
  if (sender == _cpuIconPopup) {
    dest = g_config.cpu_icon;
    defaultSym = @"cpu";
  } else if (sender == _gpuIconPopup) {
    dest = g_config.gpu_icon;
    defaultSym = @"cube";
  } else if (sender == _aneIconPopup) {
    dest = g_config.ane_icon;
    defaultSym = @"brain";
  } else if (sender == _memIconPopup) {
    dest = g_config.mem_icon;
    defaultSym = @"memorychip";
  } else if (sender == _powerIconPopup) {
    dest = g_config.power_icon;
    defaultSym = @"bolt.fill";
  }
  if (!dest)
    return;

  NSString *val = popup.selectedItem.representedObject ?: @"";
  if ([val isEqualToString:@"__custom__"]) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Custom SF Symbol";
    alert.informativeText = @"Enter any macOS SF Symbol name (e.g. leaf.fill, paperplane.fill, pawprint.fill):";
    [alert addButtonWithTitle:@"Apply"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
    input.placeholderString = @"e.g. leaf.fill";
    if (dest[0] != '\0' && strcasecmp(dest, "letter") != 0 && strcasecmp(dest, "none") != 0) {
      input.stringValue = [NSString stringWithUTF8String:dest];
    }
    alert.accessoryView = input;
    [alert.window setInitialFirstResponder:input];
    BOOL updated = NO;
    NSModalResponse resp = [alert runModal];
    if (resp == NSAlertFirstButtonReturn) {
      NSString *entered = [input.stringValue
          stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
      const char *utf8 = [entered UTF8String];
      if (entered.length > 0 && utf8 && strlen(utf8) < 48 &&
          [NSImage imageWithSystemSymbolName:entered accessibilityDescription:nil] != nil) {
        if ([entered isEqualToString:defaultSym]) {
          dest[0] = '\0';
        } else {
          strlcpy(dest, utf8, 48);
        }
        updated = YES;
      } else {
        NSBeep();
      }
    }
    selectIconPopup(popup, dest, defaultSym);
    if (updated) {
      refreshAllMenuColors();
      persistConfig();
    }
    return;
  }

  if ([val isEqualToString:defaultSym]) {
    dest[0] = '\0';
  } else {
    strlcpy(dest, [val UTF8String], 48);
  }
  selectIconPopup(popup, dest, defaultSym);
  refreshAllMenuColors();
  persistConfig();
}

@end

static SettingsWindowController *g_settingsWindow = nil;

static MactopMenuBarDelegate *g_delegate = nil;

// ---- Typography ----
static NSFont *metricFont(void) {
  return [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightMedium];
}
static NSFont *headerFont(void) {
  return [NSFont systemFontOfSize:13 weight:NSFontWeightHeavy];
}

// Helpers
static MactopRow *makeHeaderItem(NSString *title) {
  MactopRow *item = [[MactopRow alloc] init];
  MactopLabelView *view = [[MactopLabelView alloc] initWithText:title
                                                           font:headerFont()
                                                          color:headerColor()];
  item.view = view;
  return item;
}
static MactopRow *makeMetricItem(NSString *label, NSString *value) {
  MactopRow *item = [[MactopRow alloc] init];
  MactopMetricView *view = [[MactopMetricView alloc] initWithLabel:label
                                                             value:value];
  item.view = view;
  return item;
}
static MactopRow *makeChartItem(void (^draw)(MactopChartView *view,
                                             NSSize size)) {
  MactopRow *item = [[MactopRow alloc] init];
  item.view = [[MactopChartView alloc] initWithDraw:draw];
  return item;
}
// ---- Drawing ----

// A system symbol in the colour of the status item's text; nil when the
// system has no symbol of that name. Symbols are cached: the status item is
// redrawn several times a second while the fan symbol turns.
static NSImage *statusSymbol(NSString *name, CGFloat pointSize) {
  if (@available(macOS 12.0, *)) {
    static NSMutableDictionary<NSString *, id> *cache = nil;
    if (!cache)
      cache = [NSMutableDictionary dictionary];
    NSString *key = [NSString
        stringWithFormat:@"%@|%.1f|%@", name, pointSize, statusTextColor()];
    id cached = cache[key];
    if (cached)
      return cached == [NSNull null] ? nil : cached;
    if (cache.count > 64)
      [cache removeAllObjects];
    NSImage *image = [NSImage imageWithSystemSymbolName:name
                               accessibilityDescription:nil];
    if (image) {
      NSImageSymbolConfiguration *config = [NSImageSymbolConfiguration
          configurationWithPointSize:pointSize
                              weight:NSFontWeightSemibold];
      config = [config
          configurationByApplyingConfiguration:
              [NSImageSymbolConfiguration
                  configurationWithHierarchicalColor:statusTextColor()]];
      image = [image imageWithSymbolConfiguration:config];
    }
    cache[key] = image ?: (id)[NSNull null];
    return image;
  }
  return nil;
}

// Size a symbol takes when fitted into `box` without being enlarged.
static NSSize statusSymbolFit(NSImage *image, NSSize box) {
  NSSize is = image.size;
  if (is.width <= 0 || is.height <= 0)
    return NSZeroSize;
  CGFloat k = MIN(1.0, MIN(box.width / is.width, box.height / is.height));
  return NSMakeSize(is.width * k, is.height * k);
}

// Draws a symbol centred in `box`, turned by `degrees` about its centre.
// Returns NO when the system has no such symbol.
static BOOL drawStatusSymbol(NSString *name, NSRect box, CGFloat pointSize,
                             CGFloat degrees, NSCompositingOperation op) {
  NSImage *image = statusSymbol(name, pointSize);
  if (!image)
    return NO;
  NSSize ds = statusSymbolFit(image, box.size);
  NSRect dest = NSMakeRect(NSMidX(box) - ds.width / 2.0,
                           NSMidY(box) - ds.height / 2.0, ds.width, ds.height);
  [NSGraphicsContext saveGraphicsState];
  if (degrees != 0) {
    NSAffineTransform *turn = [NSAffineTransform transform];
    [turn translateXBy:NSMidX(box) yBy:NSMidY(box)];
    [turn rotateByDegrees:degrees];
    [turn translateXBy:-NSMidX(box) yBy:-NSMidY(box)];
    [turn concat];
  }
  [image drawInRect:dest fromRect:NSZeroRect operation:op fraction:1.0];
  [NSGraphicsContext restoreGraphicsState];
  return YES;
}

static const char *barIconSetting(NSString *label) {
  if ([label isEqualToString:@"C"])
    return g_config.cpu_icon;
  if ([label isEqualToString:@"G"])
    return g_config.gpu_icon;
  if ([label isEqualToString:@"A"])
    return g_config.ane_icon;
  if ([label isEqualToString:@"M"])
    return g_config.mem_icon;
  return "";
}

static BOOL barIconHidden(NSString *label) {
  const char *cfg = barIconSetting(label);
  return cfg && strcasecmp(cfg, "none") == 0;
}

static CGFloat barLabelWidth(NSString *label, CGFloat fontSize) {
  return barIconHidden(label) ? 0.0 : (fontSize + 4);
}

static NSString *powerIconName(void) {
  if (g_config.power_icon[0] == '\0')
    return @"bolt.fill";
  if (strcasecmp(g_config.power_icon, "none") == 0)
    return nil;
  return [NSString stringWithUTF8String:g_config.power_icon];
}

static NSImage *barIcon(NSString *label, CGFloat pointSize) {
  const char *cfg = barIconSetting(label);
  if (cfg && cfg[0] != '\0') {
    if (strcasecmp(cfg, "none") == 0 || strcasecmp(cfg, "letter") == 0)
      return nil;
    NSImage *custom =
        statusSymbol([NSString stringWithUTF8String:cfg], pointSize);
    if (custom)
      return custom;
  }
  static NSDictionary<NSString *, NSString *> *symbols = nil;
  if (!symbols) {
    symbols = @{
      @"C" : @"cpu",
      @"G" : @"cube",
      @"A" : @"brain",
      @"M" : @"memorychip"
    };
  }
  NSString *name = symbols[label];
  return name ? statusSymbol(name, pointSize) : nil;
}

// A second, lighter value drawn under a bar's solid fill: plain usage under
// effective usage, so "busy but at a low clock" and "really at the limit" can
// be told apart. pct < 0 means the bar has no second value.
//
// With area set the two values are drawn as one rectangle instead: its width
// is plain usage and its height the clock ratio (effective / plain), so its
// area is effective usage. Wide and low is busy at a low clock, narrow and
// tall is short bursts at full clock.
//
// With upward set the bar fills from the bottom instead of from the left.
// That is for a level rather than a rate: memory in use is how full
// something is, and a bar growing sideways next to the CPU and GPU bars read
// as one more load.
//
// With partCount > 1 the bar area holds that many bars side by side, each
// with its own value in parts and, when partsBase is set, its own lighter
// second value. That is the CPU without its cores split out: one bar per
// cluster, as one figure for cores of different kinds says little.
typedef struct {
  double pct;
  const double *cores;
  BOOL area;
  BOOL upward;
  int partCount;
  const double *parts;
  const double *partsBase;
} bar_base_t;
static const bar_base_t kNoBarBase = {-1, NULL, NO, NO, 0, NULL, NULL};
static const CGFloat kBarPartGap = 2;

static CGFloat barFillLength(double pct, CGFloat full) {
  if (pct <= 0)
    return 0;
  if (pct > 100)
    pct = 100;
  CGFloat len = (pct / 100.0) * full;
  return len < 1.0 ? 1.0 : len;
}

// The percentage beside a bar: a column exactly as wide as "100%", a little
// way off the bar, and a hair of room after it so a full reading does not
// touch the next section when the configured spacing is 0.
static const CGFloat kPercentPadL = 3;
static const CGFloat kPercentPadR = 2;
static NSDictionary *percentAttrs(CGFloat fontSize) {
  return @{
    NSFontAttributeName :
        [NSFont monospacedDigitSystemFontOfSize:fontSize
                                         weight:NSFontWeightRegular],
    NSForegroundColorAttributeName : statusTextColor()
  };
}
static CGFloat percentColumnWidth(CGFloat fontSize) {
  return kPercentPadL +
         ceil([@"100%" sizeWithAttributes:percentAttrs(fontSize)].width) +
         kPercentPadR;
}

// Fills `area`, the lower left part of `bar`, with a colour that runs across
// the whole bar: a dark blue at its left edge, a dark red at its right,
// whatever the height - muted, so the bar does not outshout its neighbours. So the colour at the area's right edge says how loaded the GPU
// is, and the area's height is left to say its clock alone.
static void drawAreaGradient(NSRect area, NSRect bar) {
  NSGradient *gradient = [[NSGradient alloc]
      initWithStartingColor:[NSColor colorWithSRGBRed:0.14
                                                green:0.36
                                                 blue:0.80
                                                alpha:1.0]
                endingColor:[NSColor colorWithSRGBRed:0.80
                                                green:0.19
                                                 blue:0.16
                                                alpha:1.0]];
  [NSGraphicsContext saveGraphicsState];
  NSRectClip(area);
  // Over the whole width of the bar, of which the clip leaves the area.
  [gradient drawInRect:bar angle:0];
  [NSGraphicsContext restoreGraphicsState];
}

// With coreCount > 0 the bar area is split into one column per core, each
// filling bottom-up; pct is still what the percentage text shows.
static void drawHBar(NSString *label, double pct, NSColor *color, CGFloat x,
                     CGFloat barY, CGFloat barW, CGFloat barH, int showPercent,
                     const double *cores, int coreCount, bar_base_t base) {
  CGFloat fill = (pct / 100.0) * barW;
  if (fill < 1.0 && pct > 0)
    fill = 1.0;

  // Use configured font size, Bold
  CGFloat fontSize =
      (CGFloat)(g_config.font_size > 0 ? g_config.font_size : 10);
  NSFont *lf = [NSFont monospacedDigitSystemFontOfSize:fontSize
                                                weight:NSFontWeightBold];
  NSDictionary *la = @{
    NSFontAttributeName : lf,
    NSForegroundColorAttributeName : statusTextColor()
  };
  NSSize ls = [label sizeWithAttributes:la];
  CGFloat labelW = barLabelWidth(label, fontSize);
  if (!barIconHidden(label)) {
    NSImage *icon = barIcon(label, fontSize);
    if (icon) {
      CGFloat box = fontSize + 2;
      NSSize is = icon.size;
      CGFloat k = MIN(1.0, MIN(box / is.width, box / is.height));
      NSSize ds = NSMakeSize(is.width * k, is.height * k);
      [icon drawInRect:NSMakeRect(x + (box - ds.width) / 2.0,
                                  barY + (barH - ds.height) / 2.0, ds.width,
                                  ds.height)];
    } else {
      CGFloat ly = barY + (barH - ls.height) / 2.0 - 1;
      [label drawAtPoint:NSMakePoint(x, ly) withAttributes:la];
    }
  }

  CGFloat bx = x + labelW;

  if (coreCount > 0) {
    CGFloat colW = kCoreColumnW;
    CGFloat cx = bx;
    for (int i = 0; i < coreCount; i++) {
      if (i > 0) {
        cx += colW + (coreStartsCluster(i, coreCount) ? kCoreClusterGap
                                                      : kCoreColumnGap);
      }
      [statusBarTrackColor() set];
      NSRectFillUsingOperation(NSMakeRect(cx, barY, colW, barH),
                               NSCompositingOperationSourceOver);
      if (base.cores) {
        CGFloat baseH = barFillLength(base.cores[i], barH);
        if (baseH > 0) {
          [statusBarBaseFillColor(color) set];
          NSRectFillUsingOperation(NSMakeRect(cx, barY, colW, baseH),
                                   NSCompositingOperationSourceOver);
        }
      }
      CGFloat colH = barFillLength(cores[i], barH);
      if (colH > 0) {
        [statusBarFillColor(color) set];
        NSRectFillUsingOperation(NSMakeRect(cx, barY, colW, colH),
                                 NSCompositingOperationSourceOver);
      }
    }
  } else {
    int parts = base.partCount > 1 && base.parts ? base.partCount : 1;
    CGFloat fullW = barW, fullX = bx;
    barW = (fullW - (parts - 1) * kBarPartGap) / parts;
    for (int part = 0; part < parts; part++) {
      bx = fullX + part * (barW + kBarPartGap);
      if (parts > 1) {
        double partPct = base.parts[part];
        fill = (partPct / 100.0) * barW;
        if (fill < 1.0 && partPct > 0)
          fill = 1.0;
        if (fill > barW)
          fill = barW;
        base.pct = base.partsBase ? base.partsBase[part] : -1;
      }
      [statusBarTrackColor() set];
      NSBezierPath *track =
          [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bx, barY, barW, barH)
                                          xRadius:2
                                          yRadius:2];
      [track fill];

      if (base.area && base.pct >= 0) {
        CGFloat areaW = barFillLength(base.pct, barW);
        double ratio = base.pct > 0 ? pct / base.pct : 0;
        CGFloat areaH = barFillLength(ratio * 100.0, barH);
        if (areaW > 0 && areaH > 0) {
          [NSGraphicsContext saveGraphicsState];
          [track addClip];
          NSRect areaRect = NSMakeRect(bx, barY, areaW, areaH);
          if (g_statusAreaGradient) {
            drawAreaGradient(areaRect, NSMakeRect(bx, barY, barW, barH));
          } else {
            [statusBarFillColor(color) set];
            NSRectFillUsingOperation(areaRect,
                                     NSCompositingOperationSourceOver);
          }
          [NSGraphicsContext restoreGraphicsState];
        }
        fill = 0;
        base.pct = -1;
      }

      if (base.upward) {
        CGFloat fillH = barFillLength(pct, barH);
        if (fillH > 0) {
          [NSGraphicsContext saveGraphicsState];
          [track addClip];
          [statusBarFillColor(color) set];
          NSRectFillUsingOperation(NSMakeRect(bx, barY, barW, fillH),
                                   NSCompositingOperationSourceOver);
          [NSGraphicsContext restoreGraphicsState];
        }
        fill = 0;
      }

      CGFloat baseFill = barFillLength(base.pct, barW);
      if (baseFill > 0) {
        [statusBarBaseFillColor(color) set];
        [[NSBezierPath
            bezierPathWithRoundedRect:NSMakeRect(bx, barY, baseFill, barH)
                              xRadius:2
                              yRadius:2] fill];
      }

      if (fill > 0) {
        [statusBarFillColor(color) set];
        NSBezierPath *bar = [NSBezierPath
            bezierPathWithRoundedRect:NSMakeRect(bx, barY, fill, barH)
                              xRadius:2
                              yRadius:2];
        [bar fill];
      }
    }
    bx = fullX;
    barW = fullW;
  }

  if (showPercent) {
    NSDictionary *pa = percentAttrs(fontSize);
    NSString *pStr = [NSString stringWithFormat:@"%.0f%%", pct];
    CGFloat px = bx + barW + kPercentPadL;
    CGFloat py = barY + (barH - [pStr sizeWithAttributes:pa].height) / 2.0 - 1;
    [pStr drawAtPoint:NSMakePoint(px, py) withAttributes:pa];
  }
}

static NSImage *drawStatusBarImage(double cpu, double gpu, double ane,
                                   double memPct, double watts,
                                   const double *cores, int coreCount,
                                   double temp, const int *fanRpm,
                                   int fanCount, double cpuBase,
                                   double gpuBase, const double *coresBase) {
  // Font sizes
  CGFloat fontSize =
      (CGFloat)(g_config.font_size > 0 ? g_config.font_size : 10);
  CGFloat powerFontSize =
      (CGFloat)(g_config.power_font_size > 0 ? g_config.power_font_size : 11);

  // Calculate dimensions
  CGFloat h = statusItemHeight();
  // Ensure bounds accommodate largest font
  if (h < fontSize + 4)
    h = fontSize + 4;
  if (h < powerFontSize + 4)
    h = powerFontSize + 4;

  CGFloat gap = (CGFloat)(g_config.item_spacing >= 0 ? g_config.item_spacing : 6);
  // Every bar is as tall as the per-core CPU bar needs to be for its
  // columns to have some vertical resolution, so the bars line up whichever
  // of them are shown.
  CGFloat barH = h - 6;
  if (barH < 4)
    barH = 4;
  CGFloat barW = kStatusBarWidth;
  CGFloat percentW =
      g_config.show_percent ? percentColumnWidth(fontSize) : 0.0;
  CGFloat gpuSectionW = barLabelWidth(@"G", fontSize) + barW + percentW;
  CGFloat aneSectionW = barLabelWidth(@"A", fontSize) + barW + percentW;
  CGFloat memSectionW = barLabelWidth(@"M", fontSize) + barW + percentW;

  // Split CPU bar: as wide as its cores need.
  BOOL splitCores = g_config.show_cpu && g_config.show_cpu_cores &&
                    cores != NULL && coreCount > 0;
  // Without the split the CPU gets one bar per cluster instead of one for
  // the whole chip. Cores are listed efficiency, performance, super.
  double clusterShown[3] = {0, 0, 0}, clusterBase[3] = {0, 0, 0};
  int clusterBars = 0;
  if (g_config.show_cpu && !splitCores && cores != NULL && coreCount > 0 &&
      g_coreClusters[0] + g_coreClusters[1] + g_coreClusters[2] == coreCount) {
    for (int c = 0, first = 0; c < 3; first += g_coreClusters[c], c++) {
      if (g_coreClusters[c] <= 0)
        continue;
      double shown = 0, plain = 0;
      for (int i = first; i < first + g_coreClusters[c]; i++) {
        shown += cores[i];
        plain += coresBase ? coresBase[i] : 0;
      }
      clusterShown[clusterBars] = shown / g_coreClusters[c];
      clusterBase[clusterBars] = plain / g_coreClusters[c];
      clusterBars++;
    }
    if (clusterBars < 2)
      clusterBars = 0;
  }
  CGFloat cpuBarW = splitCores ? coreBarWidth(coreCount)
                    : clusterBars > 0
                          ? clusterBars * barW + (clusterBars - 1) * kBarPartGap
                          : barW;
  CGFloat cpuBarH = barH;
  CGFloat cpuSectionW = barLabelWidth(@"C", fontSize) + cpuBarW + percentW;

  CGFloat textW = 0;
  // A bolt before the wattage, a little lower than the digits are tall.
  CGFloat powerIconH = powerFontSize, powerIconW = 0;
  NSString *wattStr = nil;
  NSDictionary *wattAttrs = nil;

  if (g_config.show_power) {
    // Tenths up to 99.9 W, whole watts from 100 W: "123W" is no wider than
    // "99.9W", so the status item keeps no room for a digit it rarely needs.
    wattStr = watts < 99.95 ? [NSString stringWithFormat:@"%.1fW", watts]
                            : [NSString stringWithFormat:@"%.0fW", watts];
    NSFont *pf = [NSFont monospacedDigitSystemFontOfSize:powerFontSize
                                                  weight:NSFontWeightMedium];
    wattAttrs = @{
      NSFontAttributeName : pf,
      NSForegroundColorAttributeName : statusTextColor()
    };
    // Reserve room for the widest value seen so far (at least two integer
    // digits) so the status item does not resize when the reading crosses
    // 9 -> 10 W. Digits are monospaced, so only their count matters.
    static NSUInteger wattIntDigits = 2;
    NSUInteger intDigits = wattStr.length > 3 ? wattStr.length - 3 : 1;
    if (intDigits > wattIntDigits)
      wattIntDigits = intDigits;
    NSString *widest = [NSString
        stringWithFormat:@"%@.0W",
                         [@"" stringByPaddingToLength:wattIntDigits
                                           withString:@"0"
                                      startingAtIndex:0]];
    // The spacing between sections is the configured one; the text only
    // keeps a hair of room on its left so it never touches a bar.
    NSString *powerSym = powerIconName();
    NSImage *bolt = powerSym ? statusSymbol(powerSym, powerFontSize - 2) : nil;
    if (bolt)
      powerIconW =
          ceil(statusSymbolFit(bolt, NSMakeSize(powerIconH, powerIconH)).width) +
          1;
    textW = 2 + powerIconW + ceil([widest sizeWithAttributes:wattAttrs].width);
  }

  // Temperature as one large number, with up to two fan speeds stacked in a
  // smaller font next to it. Widths are reserved for the widest value seen
  // so the item does not resize as digits come and go.
  BOOL showTempFans = g_config.show_temp_fans != 0;
  int shownFans = fanRpm ? MIN(fanCount, 2) : 0;
  NSString *tempStr = nil;
  NSDictionary *tempAttrs = nil, *fanAttrs = nil;
  CGFloat tempW = 0, fanW = 0, fanGap = 2, tempSectionW = 0;
  // Room for a fan symbol between the temperature and the speeds.
  CGFloat fanIconSide = MIN(h - 8, powerFontSize), fanIconW = 0;
  // The numbers end flush at the right edge of the block, so it needs a
  // little room of its own before whatever comes next.
  CGFloat tempPadR = 3;
  if (showTempFans) {
    tempStr = temp > 0 ? [NSString stringWithFormat:@"%.0f°", temp] : @"--°";
    tempAttrs = @{
      NSFontAttributeName :
          [NSFont monospacedDigitSystemFontOfSize:powerFontSize
                                           weight:NSFontWeightMedium],
      NSForegroundColorAttributeName : statusTextColor()
    };
    static NSUInteger tempDigits = 2;
    if (tempStr.length - 1 > tempDigits)
      tempDigits = tempStr.length - 1;
    NSString *widestTemp =
        [[@"" stringByPaddingToLength:tempDigits
                           withString:@"0"
                      startingAtIndex:0] stringByAppendingString:@"°"];
    tempW = [widestTemp sizeWithAttributes:tempAttrs].width;
    tempSectionW = tempW;

    if (shownFans > 0) {
      // Clearly smaller than the temperature, and two lines have to fit in
      // the item height
      CGFloat fanFontSize = floor(h / 3.0 * 2.0) / 2.0;
      if (fanFontSize > powerFontSize)
        fanFontSize = powerFontSize;
      if (fanFontSize < 5.5)
        fanFontSize = 5.5;
      fanAttrs = @{
        NSFontAttributeName :
            [NSFont monospacedDigitSystemFontOfSize:fanFontSize
                                             weight:NSFontWeightMedium],
        NSForegroundColorAttributeName : statusTextColor()
      };
      static NSUInteger fanDigits = 4;
      for (int i = 0; i < shownFans; i++) {
        NSUInteger d = [NSString stringWithFormat:@"%d", fanRpm[i]].length;
        if (d > fanDigits)
          fanDigits = d;
      }
      fanW = [[@"" stringByPaddingToLength:fanDigits
                                withString:@"0"
                           startingAtIndex:0] sizeWithAttributes:fanAttrs]
                 .width;
      fanW = MAX(fanW, [fanSpeedText(0) sizeWithAttributes:fanAttrs].width);
      if (statusSymbol(@"fanblades.fill", fanIconSide - 1))
        fanIconW = fanIconSide + fanGap;
      tempSectionW += fanGap + fanIconW + fanW;
    }
    tempSectionW += tempPadR;
  }

  int sections = 0;
  CGFloat sectionsW = 0;
  if (g_config.show_cpu) {
    sectionsW += cpuSectionW;
    sections++;
  }
  if (g_config.show_gpu) {
    sectionsW += gpuSectionW;
    sections++;
  }
  if (g_config.show_ane) {
    sectionsW += aneSectionW;
    sections++;
  }
  if (g_config.show_memory) {
    sectionsW += memSectionW;
    sections++;
  }
  CGFloat totalW = sectionsW + (sections > 0 ? (sections - 1) * gap : 0) + 4;
  BOOL anySection = sections > 0;
  if (showTempFans) {
    if (anySection)
      totalW += gap;
    totalW += tempSectionW;
    anySection = YES;
  }
  if (g_config.show_power) {
    if (anySection)
      totalW += gap; // Add gap if there are other sections
    totalW += textW;
  }

  NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(totalW, h)];
  [img lockFocus];
  g_fanSymbolRect = NSZeroRect;

  CGFloat barY = (h - barH) / 2.0;
  CGFloat x = 2;

  int barOrder[4] = {0, 1, 2, 3};
  {
    BOOL seen[4] = {NO, NO, NO, NO};
    int n = 0;
    char buf[64];
    strlcpy(buf, g_config.bar_order[0] ? g_config.bar_order : "cpu,gpu,ane,memory",
            sizeof(buf));
    char *tok = strtok(buf, ",");
    while (tok && n < 4) {
      while (*tok == ' ')
        tok++;
      int id = -1;
      if (strcasecmp(tok, "cpu") == 0)
        id = 0;
      else if (strcasecmp(tok, "gpu") == 0)
        id = 1;
      else if (strcasecmp(tok, "ane") == 0)
        id = 2;
      else if (strcasecmp(tok, "memory") == 0 || strcasecmp(tok, "mem") == 0 ||
               strcasecmp(tok, "ram") == 0)
        id = 3;
      if (id >= 0 && !seen[id]) {
        seen[id] = YES;
        barOrder[n++] = id;
      }
      tok = strtok(NULL, ",");
    }
    for (int id = 0; id < 4 && n < 4; id++) {
      if (!seen[id])
        barOrder[n++] = id;
    }
  }

  for (int idx = 0; idx < 4; idx++) {
    int item = barOrder[idx];
    if (item == 0 && g_config.show_cpu) {
      drawHBar(@"C", cpu, cpuColor(), x, (h - cpuBarH) / 2.0, cpuBarW, cpuBarH,
               g_config.show_percent, cores, splitCores ? coreCount : 0,
               (bar_base_t){cpuBase, splitCores ? coresBase : NULL, NO, NO,
                            clusterBars, clusterShown,
                            coresBase ? clusterBase : NULL});
      x += cpuSectionW + gap;
    } else if (item == 1 && g_config.show_gpu) {
      g_statusAreaGradient = statusGpuAreaIsColored();
      drawHBar(@"G", gpu, gpuColor(), x, barY, barW, barH,
               g_config.show_percent, NULL, 0,
               (bar_base_t){gpuBase, NULL, g_config.gpu_area != 0});
      g_statusAreaGradient = NO;
      x += gpuSectionW + gap;
    } else if (item == 2 && g_config.show_ane) {
      drawHBar(@"A", ane, aneColor(), x, barY, barW, barH,
               g_config.show_percent, NULL, 0, kNoBarBase);
      x += aneSectionW + gap;
    } else if (item == 3 && g_config.show_memory) {
      g_statusFillOverride = memoryPressureColor();
      drawHBar(@"M", memPct, memColor(), x, barY, barW, barH,
               g_config.show_percent, NULL, 0,
               (bar_base_t){-1, NULL, NO, YES});
      g_statusFillOverride = nil;
      x += memSectionW + gap;
    }
  }

  // Draw temperature and fans
  if (showTempFans) {
    NSSize ts = [tempStr sizeWithAttributes:tempAttrs];
    [tempStr drawAtPoint:NSMakePoint(x + tempW - ts.width,
                                     (h - ts.height) / 2.0 - 1)
          withAttributes:tempAttrs];
    CGFloat fx = x + tempW + fanGap;
    if (fanIconW > 0) {
      g_fanSymbolRect =
          NSMakeRect(fx, (h - fanIconSide) / 2.0, fanIconSide, fanIconSide);
      fx += fanIconW;
    }
    for (int i = 0; i < shownFans; i++) {
      NSString *fs = fanSpeedText(fanRpm[i]);
      NSSize fsz = [fs sizeWithAttributes:fanAttrs];
      CGFloat fy;
      if (shownFans == 1) {
        fy = (h - fsz.height) / 2.0;
      } else {
        // First fan on the top line, second on the bottom
        CGFloat base = (h - 2 * fsz.height) / 2.0;
        fy = (i == 0) ? base + fsz.height : base;
      }
      [fs drawAtPoint:NSMakePoint(fx + fanW - fsz.width, fy)
          withAttributes:fanAttrs];
    }
    x += tempSectionW + gap;
  }

  // Draw Wattage
  if (g_config.show_power && wattStr) {
    // Vertically center the text
    NSSize textSize = [wattStr sizeWithAttributes:wattAttrs];
    CGFloat ty = (h - textSize.height) / 2.0 - 1; // -1 optical adjustment
    NSString *powerSym = powerIconName();
    if (powerIconW > 0 && powerSym)
      drawStatusSymbol(powerSym,
                       NSMakeRect(x + 2, (h - powerIconH) / 2.0, powerIconW - 1,
                                  powerIconH),
                       powerFontSize - 2, 0, NSCompositingOperationSourceOver);
    // Right-align within the reserved width
    [wattStr drawAtPoint:NSMakePoint(x + textW - textSize.width, ty)
          withAttributes:wattAttrs];
  }

  [img unlockFocus];
  [img setTemplate:statusImageIsTemplate()];
  return img;
}

// Sparkline helper
static NSString *formatThroughput(double bps) {
  if (bps >= 1024 * 1024 * 1024)
    return [NSString stringWithFormat:@"%.1f GB/s", bps / (1024 * 1024 * 1024)];
  if (bps >= 1024 * 1024)
    return [NSString stringWithFormat:@"%.1f MB/s", bps / (1024 * 1024)];
  if (bps >= 1024)
    return [NSString stringWithFormat:@"%.1f KB/s", bps / 1024];
  return [NSString stringWithFormat:@"%.0f B/s", bps];
}

static NSString *chartTitle(NSString *key) {
  return settingsHeaderTitle(key);
}

static CGFloat chartFraction(double value, double min, double max) {
  if (max <= min)
    return 0;
  double f = (value - min) / (max - min);
  return f < 0 ? 0 : (f > 1 ? 1 : f);
}

// The scale is min..max, labelled on the axis in `unit`. With max <= 0 it is
// automatic: the largest value in view, never below `floor`. A second
// scale, altMin..altMax in `altUnit`, is there when altMax > altMin: the
// secondary series is then plotted against it instead, and it gets its own
// column of labels on the axis. With altFloor > 0 the second scale is
// automatic too, from altMin to the largest value of the secondary series in
// view, never below altFloor. A `bare` graph is drawn without axis and
// legend: it sits in a row of graphs on one scale, and the last one in the
// row carries both.
typedef enum {
  ChartUnitPercent,
  ChartUnitCelsius,
  ChartUnitThroughput,
  ChartUnitWatts,
  ChartUnitFrequency,
  ChartUnitBandwidth,
  ChartUnitRPM,
  ChartUnitLoad,
  ChartUnitGigabytes
} chart_unit_t;
enum { ChartUnitCount = ChartUnitGigabytes + 1 };
typedef struct {
  double min;
  double max;
  double floor;
  chart_unit_t unit;
  double altMin;
  double altMax;
  double altFloor;
  chart_unit_t altUnit;
  BOOL bare;
} chart_scale_t;
static const chart_scale_t kChartPercent = {
    0, 100, 0, ChartUnitPercent, 0, 0, 0, ChartUnitPercent, NO};
static const chart_scale_t kChartThroughput = {
    0, 0, 1024, ChartUnitThroughput, 0, 0, 0, ChartUnitPercent, NO};
// Power against its own automatic scale.
static const chart_scale_t kChartWatts = {
    0, 0, 5, ChartUnitWatts, 0, 0, 0, ChartUnitPercent, NO};
// Temperature against a fixed scale, fan speed against an automatic one:
// what the fans top out at differs from one machine to the next.
static const chart_scale_t kChartCelsiusRPM = {
    20, 110, 0, ChartUnitCelsius, 0, 0, 2000, ChartUnitRPM, NO};
// Memory in use in percent, memory bandwidth in GB/s against an automatic
// scale: what it peaks at depends on the chip, from a few GB/s to hundreds.
static const chart_scale_t kChartPercentBandwidth = {
    0, 100, 0, ChartUnitPercent, 0, 0, 1, ChartUnitBandwidth, NO};
static const chart_scale_t kChartPercentWatts = {
    0, 100, 0, ChartUnitPercent, 0, 0, 1, ChartUnitWatts, NO};
// The load average and the swap in use, each against an automatic scale of
// its own: neither has a ceiling.
static const chart_scale_t kChartLoadSwap = {
    0, 0, 2, ChartUnitLoad, 0, 0, 1, ChartUnitGigabytes, NO};

static double g_clusterMaxMHz[ClusterCount] = {0, 0, 0};
static double g_gpuFreqMaxMHz = 0;
static BOOL g_aneWattsSeen = NO;
static BOOL g_aneBWSeen = NO;

// Usage in percent with the clock on a second scale of 0..freqMaxMHz.
static chart_scale_t chartPercentWithClock(double freqMaxMHz) {
  chart_scale_t scale = kChartPercent;
  scale.altMax = freqMaxMHz;
  scale.altUnit = ChartUnitFrequency;
  return scale;
}

static NSString *chartAxisLabel(double value, chart_unit_t unit) {
  switch (unit) {
  case ChartUnitPercent:
    return [NSString stringWithFormat:@"%.0f%%", value];
  case ChartUnitCelsius:
    return [NSString stringWithFormat:@"%.0f\u00B0", value];
  case ChartUnitWatts:
    return [NSString
        stringWithFormat:(value > 0 && value < 10) ? @"%.1f W" : @"%.0f W",
                         value];
  case ChartUnitThroughput:
    return formatThroughput(value);
  case ChartUnitFrequency:
    if (value >= 1000)
      return [NSString stringWithFormat:@"%.1f GHz", value / 1000.0];
    return [NSString stringWithFormat:@"%.0f MHz", value];
  case ChartUnitBandwidth:
    return [NSString
        stringWithFormat:(value > 0 && value < 10) ? @"%.1f GB/s" : @"%.0f GB/s",
                         value];
  case ChartUnitRPM:
    return [NSString stringWithFormat:@"%.0f RPM", value];
  case ChartUnitLoad:
    return [NSString
        stringWithFormat:(value > 0 && value < 10) ? @"%.1f" : @"%.0f", value];
  case ChartUnitGigabytes:
    return [NSString
        stringWithFormat:(value > 0 && value < 10) ? @"%.1f GB" : @"%.0f GB",
                         value];
  }
  return @"";
}

// Widest label a unit can produce.
static NSString *chartWidestLabel(chart_unit_t unit) {
  switch (unit) {
  case ChartUnitPercent:
    return @"100%";
  case ChartUnitCelsius:
    return @"110\u00B0";
  case ChartUnitWatts:
    return @"000 W";
  case ChartUnitThroughput:
    return @"999.9 MB/s";
  case ChartUnitFrequency:
    return @"999 MHz";
  case ChartUnitBandwidth:
    return @"999 GB/s";
  case ChartUnitRPM:
    return @"9999 RPM";
  case ChartUnitLoad:
    return @"999";
  case ChartUnitGigabytes:
    return @"999 GB";
  }
  return @"";
}

// Width of the axis gutter: the widest label any graph can produce. It is
// the same for every graph, so all plots are equally wide and a moment in
// time sits at the same x in each of them, and it does not move while the
// numbers change.
// Where the second scale's column of labels starts, past the first one's.
static CGFloat chartAltColumnX(NSDictionary *attrs, chart_unit_t unit) {
  return ceil([chartWidestLabel(unit) sizeWithAttributes:attrs].width) + 6;
}
static CGFloat chartAxisWidth(NSDictionary *attrs) {
  CGFloat width = 0;
  for (int unit = 0; unit < ChartUnitCount; unit++)
    width = MAX(width,
                [chartWidestLabel(unit) sizeWithAttributes:attrs].width);
  chart_unit_t pairs[5][2] = {{ChartUnitPercent, ChartUnitFrequency},
                              {ChartUnitPercent, ChartUnitBandwidth},
                              {ChartUnitPercent, ChartUnitWatts},
                              {ChartUnitCelsius, ChartUnitRPM},
                              {ChartUnitLoad, ChartUnitGigabytes}};
  for (int i = 0; i < 5; i++)
    width = MAX(width,
                chartAltColumnX(attrs, pairs[i][0]) +
                    [chartWidestLabel(pairs[i][1]) sizeWithAttributes:attrs]
                        .width);
  return ceil(width);
}

// Space a graph keeps on its right: the axis, or a small margin when it is
// drawn without one.
static const CGFloat kChartAxisGap = 6;
static const CGFloat kChartBarePadR = 4;
static CGFloat chartGutterWidth(void) {
  NSDictionary *attrs = @{
    NSFontAttributeName :
        [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightRegular]
  };
  return kChartAxisGap + chartAxisWidth(attrs) + 2;
}

static double historyWindowSeconds(void) {
  int minutes = g_config.history_minutes > 0 ? g_config.history_minutes : 5;
  return minutes * 60.0;
}

// The moment the right edge of every graph shows. It trails the clock by one
// sampling interval: that leaves the newest sample still ahead of the edge,
// so the line can travel to it smoothly instead of jumping when it arrives.
static double historyShownTime(void) {
  double now = historyNow();
  if (g_historyCount < 2)
    return now;
  double last = g_historyTime[historySlot(g_historyCount - 1)];
  double before = g_historyTime[historySlot(g_historyCount - 2)];
  double interval = last - before;
  interval = interval < 0.2 ? 0.2 : (interval > 3.0 ? 3.0 : interval);
  return now - interval;
}

// Value of a series at `time`, interpolated between the samples around it.
static double historyValueAt(int series, double time) {
  if (g_historyCount == 0)
    return 0;
  for (int i = g_historyCount - 1; i >= 0; i--) {
    int slot = historySlot(i);
    if (g_historyTime[slot] > time)
      continue;
    if (i == g_historyCount - 1)
      return g_history[series][slot];
    int next = historySlot(i + 1);
    double span = g_historyTime[next] - g_historyTime[slot];
    double f = span > 0 ? (time - g_historyTime[slot]) / span : 1;
    return g_history[series][slot] +
           (g_history[series][next] - g_history[series][slot]) * f;
  }
  return g_history[series][historySlot(0)];
}

// The points one series is drawn through.
typedef struct {
  int count;
  double t[HISTORY_CAPACITY + 2];
  double v[HISTORY_CAPACITY + 2];
} history_line_t;

static void historyLineAdd(history_line_t *line, double t, double v) {
  if (line->count >= HISTORY_CAPACITY + 2)
    return;
  line->t[line->count] = t;
  line->v[line->count] = v;
  line->count++;
}

// Width in pixels of the span of time one point of a dense graph stands for.
static const CGFloat kHistoryBucketPx = 3;

// The time axis of a graph. The plot ends at `end` and covers `window`
// seconds. The latest `detail` seconds are the part one actually watches,
// and on a long window they would be a few pixels at the edge, so they get
// `detailWidth` pixels to themselves and the time before them is fitted
// into what is left. With detail == 0 the axis is uniform.
typedef struct {
  double end;
  double window;
  double detail;
  CGFloat width;
  CGFloat detailWidth;
} history_axis_t;

static const double kHistoryDetailSeconds = 30;
static const CGFloat kHistoryDetailShare = 0.25;

static history_axis_t historyAxis(double end, CGFloat width) {
  history_axis_t axis = {end, historyWindowSeconds(), 0, width, 0};
  // Only when it magnifies: on a short window a uniform axis already gives
  // the latest seconds this share of the plot or more.
  if (axis.window * kHistoryDetailShare > kHistoryDetailSeconds) {
    axis.detail = kHistoryDetailSeconds;
    axis.detailWidth = round(width * kHistoryDetailShare);
  }
  return axis;
}

// How far left of the plot's right edge the moment `t` is, in pixels.
static CGFloat historyAxisOffset(history_axis_t axis, double t) {
  double age = axis.end - t;
  if (axis.detail <= 0)
    return age * axis.width / axis.window;
  if (age <= axis.detail)
    return age * axis.detailWidth / axis.detail;
  return axis.detailWidth + (age - axis.detail) *
                                (axis.width - axis.detailWidth) /
                                (axis.window - axis.detail);
}

// The span of time a sample falls in, for spans `bucket` seconds long. The
// spans are aligned to absolute time, so a sample stays in the same one as
// the graph scrolls.
static long historyBucketOf(int i, double bucket) {
  return (long)floor(g_historyTime[historySlot(i)] / bucket);
}

// Samples first..last of a series reduced to one per span of time, ending
// at `to`. Largest-Triangle-Three-Buckets: from each span the sample is kept
// that makes the largest triangle with the one kept before it and the mean
// of the span after it. That is the sample which stands out most from its
// surroundings, upwards or downwards, so the peaks and the dips both
// survive, and where nothing stands out the line stays level instead of
// riding the top of the noise. Every point is a real sample at its own
// time; nothing is averaged or moved.
static void historyLineReduce(int series, int first, int last, double bucket,
                              double to, history_line_t *line) {
  double endV = historyValueAt(series, to);
  int slot = historySlot(first);
  double at = g_historyTime[slot], av = g_history[series][slot];
  historyLineAdd(line, at, av);
  int start = first + 1;
  while (start <= last) {
    long index = historyBucketOf(start, bucket);
    int stop = start + 1;
    while (stop <= last && historyBucketOf(stop, bucket) == index)
      stop++;
    // The far corner of the triangle: the mean of the next span, or the end
    // of the stretch after the last one.
    double ct = to, cv = endV;
    if (stop <= last) {
      long nextIndex = historyBucketOf(stop, bucket);
      double sumT = 0, sumV = 0;
      int n = 0;
      for (int j = stop; j <= last && historyBucketOf(j, bucket) == nextIndex;
           j++) {
        int s = historySlot(j);
        sumT += g_historyTime[s];
        sumV += g_history[series][s];
        n++;
      }
      ct = sumT / n;
      cv = sumV / n;
    }
    double best = -1, bt = at, bv = av;
    for (int j = start; j < stop; j++) {
      int s = historySlot(j);
      double t = g_historyTime[s], v = g_history[series][s];
      double area = fabs((at - ct) * (v - av) - (at - t) * (cv - av));
      if (area > best) {
        best = area;
        bt = t;
        bv = v;
      }
    }
    historyLineAdd(line, bt, bv);
    at = bt;
    av = bv;
    start = stop;
  }
  historyLineAdd(line, to, endV);
}

// Points of one series over (from, to] for a stretch of plot `width` pixels
// wide, ending exactly at the interpolated value at `to`. While the samples
// are sparse each is a point. Once there are more samples than pixels, a
// long window turns every small swing into a spike a pixel wide and the
// graph into noise, so the samples are reduced to one per span of time a
// few pixels wide; see historyLineReduce. With `leadIn` the one sample
// before `from` is kept, so the line enters from the left edge instead of
// starting in mid-air.
static void historyLineStretch(int series, double from, double to,
                               CGFloat width, BOOL leadIn,
                               history_line_t *line) {
  if (to <= from || width <= 0)
    return;
  int inside = 0, first = -1, last = -1;
  for (int i = 0; i < g_historyCount; i++) {
    double t = g_historyTime[historySlot(i)];
    if (t > to)
      break;
    if (t > from)
      inside++;
    else if (!(leadIn && (i + 1 == g_historyCount ||
                          g_historyTime[historySlot(i + 1)] > from)))
      continue;
    if (first < 0)
      first = i;
    last = i;
  }
  if (first >= 0 && inside > width * 1.5) {
    historyLineReduce(series, first, last,
                      (to - from) / width * kHistoryBucketPx, to, line);
    return;
  }
  for (int i = first; first >= 0 && i <= last; i++) {
    int slot = historySlot(i);
    historyLineAdd(line, g_historyTime[slot], g_history[series][slot]);
  }
  historyLineAdd(line, to, historyValueAt(series, to));
}

// Points of one series along the axis: the fitted stretch, then the detailed
// one. Each is reduced on its own, so the detailed one stays sample by
// sample while the rest is thinned out.
static void historyLine(int series, history_axis_t axis, history_line_t *line) {
  line->count = 0;
  if (g_historyCount == 0)
    return;
  double split = axis.end - axis.detail;
  historyLineStretch(series, axis.end - axis.window, split,
                     axis.width - axis.detailWidth, YES, line);
  if (axis.detail > 0)
    historyLineStretch(series, split, axis.end, axis.detailWidth, NO, line);
}

// Largest value on a line since `from`, never below `floor`.
static double historyLineMax(const history_line_t *line, double from,
                             double floor) {
  double max = floor;
  for (int i = 0; i < line->count; i++) {
    if (line->t[i] >= from && line->v[i] > max)
      max = line->v[i];
  }
  return max;
}

// A line drawn inside `chart` along `axis`. `head` is where it ends,
// `firstX` where it starts.
static NSBezierPath *historyLinePath(const history_line_t *line,
                                     history_axis_t axis, NSRect chart,
                                     double minVal, double maxVal,
                                     NSPoint *head, CGFloat *firstX) {
  NSBezierPath *path = [NSBezierPath bezierPath];
  NSPoint point = NSMakePoint(NSMaxX(chart), NSMinY(chart));
  for (int i = 0; i < line->count; i++) {
    point = NSMakePoint(NSMaxX(chart) - historyAxisOffset(axis, line->t[i]),
                        NSMinY(chart) +
                            chartFraction(line->v[i], minVal, maxVal) *
                                chart.size.height);
    if (i == 0) {
      [path moveToPoint:point];
      if (firstX)
        *firstX = MAX(NSMinX(chart), point.x);
    } else {
      [path lineToPoint:point];
    }
  }
  if (head)
    *head = point;
  return path;
}

// What a graph draws besides its one or two lines.
// A band marks the stretches of time during which an on/off series was on,
// as a tint over the full height of the plot. A stack is a set of series
// drawn as areas one on top of another under the primary line, which is
// then their total or more.
@interface MactopChartExtras : NSObject
@property(nonatomic) int bandSeries;
@property(strong, nonatomic) NSColor *bandColor;
@property(strong, nonatomic) NSString *bandLegend;
@property(strong, nonatomic) NSArray<NSNumber *> *stackSeries;
@property(strong, nonatomic) NSArray<NSColor *> *stackColors;
@property(strong, nonatomic) NSArray<NSString *> *stackLegends;
// A series of memory pressure levels: the line and the area under it then
// take, stretch by stretch, the colour of the level that held there.
@property(nonatomic) int pressureSeries;
@end
@implementation MactopChartExtras
- (instancetype)init {
  self = [super init];
  if (self) {
    _bandSeries = kNoSeries;
    _pressureSeries = kNoSeries;
  }
  return self;
}
@end

// The moment drawn `offset` pixels left of the plot's right edge; the
// inverse of historyAxisOffset.
static double historyAxisTime(history_axis_t axis, CGFloat offset) {
  if (axis.detail <= 0)
    return axis.end - offset * axis.window / axis.width;
  if (offset <= axis.detailWidth)
    return axis.end - offset * axis.detail / axis.detailWidth;
  return axis.end - axis.detail -
         (offset - axis.detailWidth) * (axis.window - axis.detail) /
             (axis.width - axis.detailWidth);
}

// Colour of layer `index` of `count` extra layers. Without colour there is
// one ink to work with, so the layers differ in strength instead.
static NSColor *chartLayerColor(NSColor *configured, NSUInteger index,
                                NSUInteger count, CGFloat alpha) {
  if (useColorGraphs())
    return [configured colorWithAlphaComponent:alpha];
  CGFloat step = count > 1 ? (CGFloat)index / (CGFloat)(count - 1) : 0;
  return [[NSColor labelColor] colorWithAlphaComponent:0.5 - 0.36 * step];
}

// Tints the stretches of the plot during which `series` was on. A sample
// stands for the interval that ended at it.
static void drawHistoryBand(int series, history_axis_t axis, NSRect chart,
                            NSColor *color) {
  double from = axis.end - axis.window;
  double runStart = 0;
  BOOL inRun = NO;
  [color set];
  for (int i = 0; i <= g_historyCount; i++) {
    BOOL on = NO;
    double t = 0, prevT = 0;
    if (i < g_historyCount) {
      int slot = historySlot(i);
      t = g_historyTime[slot];
      prevT = i > 0 ? g_historyTime[historySlot(i - 1)] : t;
      on = g_history[series][slot] > 0;
    }
    if (on && !inRun) {
      inRun = YES;
      runStart = prevT;
    }
    if (!on && inRun) {
      inRun = NO;
      // The run ended at the last sample that was on: the one before this.
      double runEnd = g_historyTime[historySlot(i - 1)];
      double a = MAX(runStart, from), b = MIN(runEnd, axis.end);
      if (b <= a)
        continue;
      CGFloat x0 = NSMaxX(chart) - historyAxisOffset(axis, a);
      CGFloat x1 = NSMaxX(chart) - historyAxisOffset(axis, b);
      // Never narrower than a pixel, so a short burst on a long window
      // still shows.
      if (x1 - x0 < 1)
        x0 = x1 - 1;
      NSRectFillUsingOperation(
          NSMakeRect(x0, NSMinY(chart), x1 - x0, chart.size.height),
          NSCompositingOperationSourceOver);
    }
  }
}

// Calls `block` for every stretch of the plot over which the pressure in
// `series` stayed in one class, left to right, with the class and the
// stretch's two edges. A sample stands for the interval that ended at it.
// The stretches meet edge to edge, on device pixels so that no seam shows
// between two clipped drawings, and the last runs past the plot's right
// edge to take in the dot at the head of the line.
static void historyPressureRuns(int series, history_axis_t axis, NSRect chart,
                                void (^block)(int pressureClass, CGFloat x0,
                                              CGFloat x1)) {
  double from = axis.end - axis.window;
  CGFloat (^edge)(double) = ^CGFloat(double t) {
    double clamped = MIN(MAX(t, from), axis.end);
    return round((NSMaxX(chart) - historyAxisOffset(axis, clamped)) * 2.0) /
           2.0;
  };
  int runClass = -1;
  CGFloat runX = NSMinX(chart);
  for (int i = 0; i < g_historyCount; i++) {
    int slot = historySlot(i);
    int cls = memoryPressureClass(g_history[series][slot]);
    if (cls == runClass)
      continue;
    double prevT = i > 0 ? g_historyTime[historySlot(i - 1)] : from;
    CGFloat x = i > 0 ? edge(prevT) : NSMinX(chart);
    if (runClass >= 0 && x > runX)
      block(runClass, runX, x);
    if (runClass < 0 || x > runX)
      runX = x;
    runClass = cls;
  }
  if (runClass >= 0)
    block(runClass, runX, NSMaxX(chart) + 4);
}

// Draws `series` as areas stacked bottom-up. The plot is cut into columns
// two pixels wide and each takes the mean of the samples that fall in it:
// stacked areas need all their series at the same moments, which thinning
// each series on its own does not give. A column without a sample - there
// are more columns than samples on a short window - takes the values
// interpolated at its centre.
static void drawHistoryStack(NSArray<NSNumber *> *series,
                             NSArray<NSColor *> *colors, history_axis_t axis,
                             NSRect chart, double minVal, double maxVal) {
  enum { kMaxLayers = 4, kMaxColumns = 1024 };
  static double sum[kMaxLayers][kMaxColumns];
  static int filled[kMaxColumns];
  const CGFloat columnW = 2;
  int layers = (int)MIN((NSUInteger)kMaxLayers, series.count);
  int columns = (int)MIN((CGFloat)kMaxColumns, ceil(chart.size.width / columnW));
  if (layers == 0 || columns < 2 || g_historyCount == 0)
    return;
  memset(sum, 0, sizeof(sum));
  memset(filled, 0, sizeof(filled));
  int ids[kMaxLayers];
  for (int l = 0; l < layers; l++)
    ids[l] = series[l].intValue;

  double from = axis.end - axis.window;
  for (int i = 0; i < g_historyCount; i++) {
    int slot = historySlot(i);
    double t = g_historyTime[slot];
    if (t <= from || t > axis.end)
      continue;
    int column = columns - 1 - (int)floor(historyAxisOffset(axis, t) / columnW);
    if (column < 0 || column >= columns)
      continue;
    filled[column]++;
    for (int l = 0; l < layers; l++)
      sum[l][column] += g_history[ids[l]][slot];
  }
  // Nothing is drawn left of the oldest sample.
  double oldest = g_historyTime[historySlot(0)];
  int firstColumn = columns;
  for (int c = 0; c < columns; c++) {
    double centre = historyAxisTime(axis, (columns - 1 - c + 0.5) * columnW);
    if (filled[c] > 0) {
      for (int l = 0; l < layers; l++)
        sum[l][c] /= filled[c];
    } else if (centre >= oldest) {
      for (int l = 0; l < layers; l++)
        sum[l][c] = historyValueAt(ids[l], centre);
      filled[c] = 1;
    }
    if (filled[c] > 0 && c < firstColumn)
      firstColumn = c;
  }
  if (firstColumn >= columns - 1)
    return;
  // Running totals: layer l spans from the sum of the layers under it to
  // that sum plus itself. Each is drawn as a band of its own rather than as
  // an area down to the baseline, so the layers do not overlap and their
  // colours do not mix.
  for (int c = firstColumn; c < columns; c++) {
    for (int l = 1; l < layers; l++)
      sum[l][c] += sum[l - 1][c];
  }
  CGFloat (^columnX)(int) = ^CGFloat(int c) {
    // The last column ends at the right edge of the plot.
    return c == columns - 1 ? NSMaxX(chart)
                            : NSMaxX(chart) - (columns - 1 - c + 0.5) * columnW;
  };
  CGFloat (^valueY)(double) = ^CGFloat(double value) {
    return NSMinY(chart) +
           chartFraction(value, minVal, maxVal) * chart.size.height;
  };
  for (int l = 0; l < layers; l++) {
    NSBezierPath *band = [NSBezierPath bezierPath];
    for (int c = firstColumn; c < columns; c++) {
      NSPoint top = NSMakePoint(columnX(c), valueY(sum[l][c]));
      if (c == firstColumn)
        [band moveToPoint:top];
      else
        [band lineToPoint:top];
    }
    for (int c = columns - 1; c >= firstColumn; c--)
      [band lineToPoint:NSMakePoint(columnX(c),
                                    l > 0 ? valueY(sum[l - 1][c])
                                          : NSMinY(chart))];
    [band closePath];
    [chartLayerColor(colors[l], l, layers, 0.7) set];
    [band fill];
  }
}

// Top of an automatic scale on its way from `shown` to `target`.
static double chartEasedMax(double shown, double target) {
  if (shown <= 0 || fabs(target - shown) < target * 0.005)
    return target;
  return shown + (target - shown) * 0.2;
}

// One history graph. `secondary` is an optional second series drawn as a
// dashed line with no fill, in `secondaryColor` - or, with none given, in the
// ink of the text: a second measure of the same thing, such as its clock,
// then stays apart from the coloured one without a hue of its own.
// `seriesColor` nil makes the first line ink as well. Colour is used for the
// marks only; titles, legends and scales stay in the colour of the text,
// which is the one sure to be legible on the panel in both appearances.
// `legend` and `secondaryLegend` then name the two
// next to a sample of each line. A dot marks the current value of each series
// at the right edge of the plot, against the scale printed beside it: the
// graph carries no numeric readout of its own, the figures are in the rows
// above.
static void drawHistory(MactopChartView *view, NSSize size, int primary,
                        int secondary, NSColor *seriesColor,
                        NSColor *secondaryColor, NSString *label,
                        NSString *legend, NSString *secondaryLegend,
                        chart_scale_t scale, MactopChartExtras *extras) {
  CGFloat w = size.width, h = size.height;
  BOOL colored = useColorGraphs();
  NSColor *ink = [NSColor labelColor];
  NSColor *color = colored && seriesColor ? seriesColor : ink;
  // Without colour there is nothing to tell the levels apart with.
  BOOL byPressure = colored && extras && extras.pressureSeries != kNoSeries;
  // The legend and the dot at the head of the line are of the present.
  if (byPressure)
    color = graphPressureColor(memoryPressureClass(g_statusPressureLevel));
  NSColor *color2 = colored && secondaryColor
                        ? secondaryColor
                        : [colored ? ink : color colorWithAlphaComponent:0.6];
  NSDictionary *axisAttrs = @{
    NSFontAttributeName :
        [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightRegular],
    // At full strength, like the legend: dimmed figures this small were
    // lost over the panel's translucent background.
    NSForegroundColorAttributeName : menuBarLabelColor()
  };
  CGFloat axisGap = kChartAxisGap;
  CGFloat padL = 4, padR = scale.bare ? kChartBarePadR : chartGutterWidth();
  CGFloat padT = 22, padB = 6;
  NSRect chart = NSMakeRect(padL, padB, w - padL - padR, h - padT - padB);
  double end = historyShownTime();

  // The scales follow the lines as drawn, so each is computed from the
  // points of its line rather than from the raw samples.
  static history_line_t points, points2;
  history_axis_t axis = historyAxis(end, chart.size.width);
  double window = axis.window;
  historyLine(primary, axis, &points);
  if (secondary != kNoSeries)
    historyLine(secondary, axis, &points2);

  BOOL autoScale = scale.max <= 0;
  BOOL autoAlt = secondary != kNoSeries && scale.altFloor > 0;
  BOOL hasAlt = scale.altMax > scale.altMin || autoAlt;
  double minVal = scale.min;
  double maxVal = scale.max;
  double altMin = scale.altMin;
  double altMax = scale.altMax;
  if (autoScale) {
    double target = historyLineMax(&points, end - window, scale.floor);
    if (secondary != kNoSeries && !hasAlt)
      target = historyLineMax(&points2, end - window, target);
    view.shownMax = chartEasedMax(view.shownMax, target);
    maxVal = view.shownMax;
  }
  if (autoAlt) {
    view.shownAltMax = chartEasedMax(
        view.shownAltMax,
        historyLineMax(&points2, end - window, altMin + scale.altFloor));
    altMax = view.shownAltMax;
  }

  [[ink colorWithAlphaComponent:0.12] set];
  for (int g = 1; g <= 3; g++) {
    CGFloat gy = NSMinY(chart) + (chart.size.height * (CGFloat)g / 4.0);
    NSBezierPath *gridLine = [NSBezierPath bezierPath];
    [gridLine moveToPoint:NSMakePoint(NSMinX(chart), gy)];
    [gridLine lineToPoint:NSMakePoint(NSMaxX(chart), gy)];
    [gridLine setLineWidth:0.5];
    [gridLine stroke];
  }
  // Where the fitted part of the axis gives way to the detailed one.
  if (axis.detail > 0) {
    CGFloat sx = NSMaxX(chart) - axis.detailWidth;
    NSBezierPath *split = [NSBezierPath bezierPath];
    [split moveToPoint:NSMakePoint(sx, NSMinY(chart))];
    [split lineToPoint:NSMakePoint(sx, NSMaxY(chart))];
    [split setLineWidth:1];
    [[ink colorWithAlphaComponent:0.3] set];
    [split stroke];
  }

  NSPoint head = NSZeroPoint, head2 = NSZeroPoint;
  CGFloat firstX = NSMaxX(chart);
  NSBezierPath *line = historyLinePath(&points, axis, chart, minVal,
                                       maxVal, &head, &firstX);
  NSBezierPath *line2 =
      secondary != kNoSeries
          ? historyLinePath(&points2, axis, chart,
                            hasAlt ? altMin : minVal, hasAlt ? altMax : maxVal,
                            &head2, NULL)
          : nil;

  [NSGraphicsContext saveGraphicsState];
  NSRectClip(NSMakeRect(NSMinX(chart), 0, chart.size.width + 1, h));
  BOOL stacked = extras.stackSeries.count > 0;
  if (extras && extras.bandSeries != kNoSeries)
    drawHistoryBand(extras.bandSeries, axis, chart,
                    chartLayerColor(extras.bandColor, 1, 2, 0.28));
  if (stacked)
    drawHistoryStack(extras.stackSeries, extras.stackColors, axis, chart,
                     minVal, maxVal);
  if (line.elementCount > 1) {
    // The stack already fills the plot under the line.
    NSBezierPath *area = nil;
    if (!stacked) {
      area = [line copy];
      [area lineToPoint:NSMakePoint(NSMaxX(chart), NSMinY(chart))];
      [area lineToPoint:NSMakePoint(firstX, NSMinY(chart))];
      [area closePath];
    }
    [line setLineWidth:1.5];
    [line setLineJoinStyle:NSLineJoinStyleRound];
    void (^drawLine)(NSColor *) = ^(NSColor *c) {
      if (area) {
        NSGradient *gradient = [[NSGradient alloc]
            initWithStartingColor:[c colorWithAlphaComponent:0.5]
                      endingColor:[c colorWithAlphaComponent:0.1]];
        [gradient drawInBezierPath:area angle:90];
      }
      [c set];
      [line stroke];
    };
    if (byPressure) {
      // The same line and area, drawn once per stretch and cut to it.
      historyPressureRuns(extras.pressureSeries, axis, chart,
                          ^(int pressureClass, CGFloat x0, CGFloat x1) {
                            [NSGraphicsContext saveGraphicsState];
                            NSRectClip(NSMakeRect(x0, 0, x1 - x0, h));
                            drawLine(graphPressureColor(pressureClass));
                            [NSGraphicsContext restoreGraphicsState];
                          });
    } else {
      drawLine(color);
    }
  }
  if (line2.elementCount > 1) {
    [line2 setLineWidth:1.2];
    CGFloat dash[2] = {3, 2};
    [line2 setLineDash:dash count:2 phase:0];
    [color2 set];
    [line2 stroke];
  }
  [NSGraphicsContext restoreGraphicsState];

  if (g_historyCount > 0) {
    if (line2) {
      [color2 set];
      NSBezierPath *ring = [NSBezierPath
          bezierPathWithOvalInRect:NSMakeRect(head2.x - 2, head2.y - 2, 4, 4)];
      [ring setLineWidth:1.2];
      [ring stroke];
    }
    [color set];
    [[NSBezierPath
        bezierPathWithOvalInRect:NSMakeRect(head.x - 2.5, head.y - 2.5, 5, 5)]
        fill];
  }

  // Scale: top, middle and bottom of the plot.
  double ticks[3] = {maxVal, (minVal + maxVal) / 2.0, minVal};
  CGFloat tickY[3] = {NSMaxY(chart), NSMidY(chart), NSMinY(chart)};
  for (int i = 0; i < 3 && !scale.bare; i++) {
    NSString *tick = chartAxisLabel(ticks[i], scale.unit);
    NSSize ts = [tick sizeWithAttributes:axisAttrs];
    CGFloat ty = tickY[i] - ts.height / 2.0;
    if (i == 0)
      ty = tickY[i] - ts.height + 2;
    else if (i == 2)
      ty = tickY[i] - 2;
    [tick drawAtPoint:NSMakePoint(NSMaxX(chart) + axisGap, ty)
        withAttributes:axisAttrs];
    if (hasAlt) {
      double altTicks[3] = {altMax, (altMin + altMax) / 2.0, altMin};
      [chartAxisLabel(altTicks[i], scale.altUnit)
             drawAtPoint:NSMakePoint(NSMaxX(chart) + axisGap +
                                         chartAltColumnX(axisAttrs, scale.unit),
                                     ty)
          withAttributes:axisAttrs];
    }
  }

  NSFont *labelFont = [NSFont systemFontOfSize:14 weight:NSFontWeightBold];
  NSDictionary *labelAttrs = @{
    NSFontAttributeName : labelFont,
    NSForegroundColorAttributeName : colored ? menuBarLabelColor() : color
  };
  [label drawAtPoint:NSMakePoint(padL + 2, h - padT + 2)
      withAttributes:labelAttrs];

  // Legend, right-aligned on the title row: a sample of each line followed
  // by its name, then a swatch and a name for the band and for every layer
  // of the stack.
  if (scale.bare)
    return;
  NSFont *legendFont = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
  NSDictionary *firstAttrs = @{
    NSFontAttributeName : legendFont,
    NSForegroundColorAttributeName : menuBarLabelColor()
  };
  // Every name at full strength: dimmed, the later ones were hard to read
  // over the panel's translucent background. The marks beside them keep
  // their own colours, which is what tells the entries apart.
  NSDictionary *restAttrs = firstAttrs;
  // Entries left to right: name, kind (0 solid line, 1 dashed line,
  // 2 swatch) and colour.
  NSMutableArray<NSArray *> *entries = [NSMutableArray array];
  BOOL twoLines = secondary != kNoSeries && legend.length > 0 &&
                  secondaryLegend.length > 0;
  NSUInteger extraCount =
      extras ? extras.stackLegends.count +
                   (extras.bandLegend.length > 0 ? 1 : 0)
             : 0;
  if (legend.length > 0 && (twoLines || extraCount > 0))
    [entries addObject:@[ legend, @0, color ]];
  if (twoLines)
    [entries addObject:@[ secondaryLegend, @1, color2 ]];
  for (NSUInteger i = 0; extras && i < extras.stackLegends.count; i++)
    [entries addObject:@[
      extras.stackLegends[i], @2,
      chartLayerColor(extras.stackColors[i], i, extras.stackLegends.count, 0.7)
    ]];
  if (extras.bandLegend.length > 0)
    [entries addObject:@[
      extras.bandLegend, @2, chartLayerColor(extras.bandColor, 1, 2, 0.28)
    ]];
  if (entries.count == 0)
    return;

  CGFloat sampleW = 14, swatchW = 9, sampleGap = 4, entryGap = 12;
  CGFloat legendW = entryGap * (entries.count - 1);
  for (NSUInteger i = 0; i < entries.count; i++) {
    NSArray *entry = entries[i];
    legendW += [entry[0] sizeWithAttributes:i == 0 ? firstAttrs : restAttrs]
                   .width +
               sampleGap + ([entry[1] intValue] == 2 ? swatchW : sampleW);
  }
  // A narrow graph may have no room for it beside the title.
  if (legendW >
      w - 4 - (padL + 2 + [label sizeWithAttributes:labelAttrs].width + 10))
    return;
  CGFloat rowY = h - padT + 4;
  CGFloat lineY = rowY + 7;
  CGFloat x = w - 4;
  for (NSInteger i = (NSInteger)entries.count - 1; i >= 0; i--) {
    NSArray *entry = entries[i];
    NSDictionary *attrs = i == 0 ? firstAttrs : restAttrs;
    NSString *name = entry[0];
    int kind = [entry[1] intValue];
    x -= [name sizeWithAttributes:attrs].width;
    [name drawAtPoint:NSMakePoint(x, rowY) withAttributes:attrs];
    [(NSColor *)entry[2] set];
    if (kind == 2) {
      x -= sampleGap + swatchW;
      [[NSBezierPath
          bezierPathWithRoundedRect:NSMakeRect(x, lineY - swatchW / 2.0,
                                               swatchW, swatchW)
                            xRadius:2
                            yRadius:2] fill];
    } else {
      x -= sampleGap + sampleW;
      NSBezierPath *sample = [NSBezierPath bezierPath];
      [sample moveToPoint:NSMakePoint(x, lineY)];
      [sample lineToPoint:NSMakePoint(x + sampleW, lineY)];
      [sample setLineWidth:kind == 1 ? 1.2 : 1.5];
      if (kind == 1) {
        CGFloat sampleDash[2] = {3, 2};
        [sample setLineDash:sampleDash count:2 phase:0];
      }
      [sample stroke];
    }
    x -= entryGap;
  }
}

// The CPU cluster graphs: they share one row of their own, as wide as the
// panel, split between the clusters the chip has. With two clusters they
// line up with the two columns of graphs below.
static NSArray<MactopRow *> *g_panelCpuSparks = nil;
static NSUInteger panelCpuSparkCount(void);

// One CPU cluster: its usage - effective or plain, as the option says - and
// its clock. The title names the CPU: the graphs sit among those of the GPU
// and the rest, where a bare cluster name does not say whose it is. Each
// graph has its own legend and its own scale, the clock against the top
// frequency of its cluster: one scale at the end of the row, for all of
// them, had to be looked for and read across.
static void drawClusterHistory(MactopChartView *view, NSSize size, int cluster,
                               NSString *titleKey) {
  BOOL effective = g_config.show_effective != 0;
  double topMHz = g_clusterMaxMHz[cluster];
  BOOL clock = topMHz > 0;
  chart_scale_t scale = clock ? chartPercentWithClock(topMHz) : kChartPercent;
  // Three graphs in the row are a third narrower than the rest; the title
  // is cut to the cluster's letter to leave the legend its room.
  NSString *name = chartTitle(titleKey).localizedUppercaseString;
  if (panelCpuSparkCount() > 2) {
    static NSString *const letters[] = {@"E", @"P", @"S"};
    name = letters[cluster];
  }
  drawHistory(view, size,
              (effective ? SeriesClusterEffective : SeriesClusterPlain) +
                  cluster,
              clock ? SeriesClusterFreq + cluster : kNoSeries, graphCpuColor(),
              nil,
              [NSString
                  stringWithFormat:@"%@ %@", localize(@"Menu_CPU"), name],
              chartTitle(effective ? @"Menu_Effective" : @"Menu_Usage"),
              chartTitle(@"Menu_Frequency"), scale, nil);
}

// The arrows tie the rows to the two readouts of the network graph.
static NSString *netDownLabel(void) {
  return [NSString stringWithFormat:@"\u2193 %@", localize(@"Menu_Download")];
}
static NSString *netUpLabel(void) {
  return [NSString stringWithFormat:@"\u2191 %@", localize(@"Menu_Upload")];
}

// Every save of the config goes through this one queue, in the order it was
// asked for. The Go side changes the config and serializes it without a
// lock, so two saves at once - the settings and the panel's arrangement,
// as Reset to Defaults asks for - could lose one of them.
static dispatch_queue_t configSaveQueue(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create("mactop.menubar.config-save",
                                  DISPATCH_QUEUE_SERIAL);
  });
  return queue;
}

static void persistConfig(void) {
  dispatch_async(configSaveQueue(), ^{
        GoSaveMenuBarConfig(
            g_config.sparkline_width, g_config.sparkline_height,
            g_config.show_cpu, g_config.show_gpu, g_config.show_ane,
            g_config.show_memory, g_config.show_power, g_config.show_percent,
            g_config.show_effective, g_config.show_cpu_cores,
            g_config.show_temp_fans, g_config.gpu_area,
            g_config.font_size, g_config.power_font_size,
            g_config.history_minutes,
            g_config.item_spacing, g_config.system_colors,
            g_config.color_graphs, g_config.cpu_color,
            g_config.gpu_color, g_config.ane_color, g_config.mem_color,
            g_config.label_color, g_config.cpu_icon, g_config.gpu_icon,
            g_config.ane_icon, g_config.mem_icon, g_config.power_icon);
      });
}

// ---- Panel ----

// Columns -> sections -> rows, the first row of a section being its header.
static NSPanel *g_panel = nil;
// The columns and the order of the graphs are the user's to change, see
// "Rearranging the panel"; the defaults are what the config falls back to.
static NSMutableArray<NSMutableArray<NSArray<MactopRow *> *> *> *g_panelColumns =
    nil;
static NSDictionary<NSString *, NSArray<MactopRow *> *> *g_panelSections = nil;
static NSArray<NSArray<NSString *> *> *g_panelDefaultSections = nil;
static NSArray<MactopRow *> *g_panelSparks = nil;
static NSDictionary<NSString *, MactopRow *> *g_panelGraphs = nil;
static NSArray<NSString *> *g_panelDefaultGraphs = nil;
static NSMutableArray<NSString *> *g_panelGraphOrder = nil;
// The CPU cluster graphs move as one, under this name.
static NSString *const kPanelCpuGraph = @"cpu";
static NSUInteger panelCpuSparkCount(void) {
  NSUInteger count = 0;
  for (MactopRow *item in g_panelCpuSparks) {
    if (!item.hidden)
      count++;
  }
  return count;
}
static MactopRow *g_panelHistoryHeader = nil;
static MactopBrandingView *g_panelBrand = nil;
static NSTextField *g_panelUptime = nil;

// ---- Process list ----

// The latest sample is kept so the status item can be redrawn between
// samples, and for the list to know how busy the GPU is as a whole.
static menubar_metrics_t g_statusMetrics;
static BOOL g_haveStatusMetrics = NO;

// The block under the columns shows either the graphs or the process list.
enum { PanelTabHistory = 0, PanelTabProcesses = 1 };
static int g_panelTab = PanelTabHistory;
static MactopRow *g_panelProcessHeader = nil;

#define kProcessRowsMax 64
static menubar_proc_t g_processRows[kProcessRowsMax];
static int g_processCount = 0;
static int g_processOrder = ProcessByCPU;
static BOOL g_processBusy = NO;
static NSTimer *g_processTimer = nil;
// How often the list is read while it is on screen. Each reading asks the
// kernel about every process, so it is not done faster than the eye needs.
static const NSTimeInterval kProcessInterval = 2.0;
static const CGFloat kProcessHeaderH = 20;

static NSString *processMemoryText(unsigned long long bytes) {
  double mb = (double)bytes / (1024.0 * 1024.0);
  if (mb >= 1023.95)
    return [NSString stringWithFormat:@"%.2f GB", mb / 1024.0];
  return [NSString stringWithFormat:@"%.0f MB", mb];
}

// The process list: a header whose CPU, GPU and MEM titles choose the order,
// and as many rows as the block has room for.
@interface MactopProcessView : NSView
@end
static MactopProcessView *g_processView = nil;
static void refreshProcesses(BOOL show);

typedef struct {
  CGFloat pidW, userX, userW, cpuX, gpuX, memX, numW, cmdX, cmdW;
} process_columns_t;

static process_columns_t processColumns(CGFloat width) {
  process_columns_t c;
  c.pidW = 56;
  c.numW = 78;
  c.userW = 120;
  c.memX = width - c.numW;
  c.gpuX = c.memX - c.numW;
  c.cpuX = c.gpuX - c.numW;
  c.userX = c.cpuX - c.userW;
  c.cmdX = c.pidW + 14;
  c.cmdW = c.userX - 10 - c.cmdX;
  return c;
}

static int processRowCapacity(void) {
  if (!g_processView)
    return 0;
  int rows = (int)floor((g_processView.bounds.size.height - kProcessHeaderH) /
                        kPanelRowH);
  return MAX(0, MIN(rows, kProcessRowsMax));
}

@implementation MactopProcessView
- (BOOL)isFlipped {
  return YES;
}
- (void)drawText:(NSString *)text
            inRect:(NSRect)rect
             color:(NSColor *)color
              font:(NSFont *)font
         alignment:(NSTextAlignment)alignment {
  NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
  style.alignment = alignment;
  style.lineBreakMode = NSLineBreakByTruncatingMiddle;
  CGFloat lineH = ceil(font.ascender - font.descender);
  rect.origin.y += floor((rect.size.height - lineH) / 2.0);
  rect.size.height = lineH;
  [text drawWithRect:rect
             options:NSStringDrawingUsesLineFragmentOrigin |
                     NSStringDrawingTruncatesLastVisibleLine
          attributes:@{
            NSFontAttributeName : font,
            NSForegroundColorAttributeName : color,
            NSParagraphStyleAttributeName : style
          }
             context:nil];
}
- (void)drawRect:(NSRect)dirtyRect {
  process_columns_t c = processColumns(self.bounds.size.width);
  NSFont *titleFont = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
  NSFont *font = metricFont();
  NSColor *dim = labelDimColor();
  NSColor *bright = valueColor();

  NSString * (^sortTitle)(NSString *, int) = ^(NSString *key, int order) {
    return g_processOrder == order
               ? [localize(key) stringByAppendingString:@" ▾"]
               : localize(key);
  };
  NSRect line = NSMakeRect(0, 0, 0, kProcessHeaderH);
  line.origin.x = 0, line.size.width = c.pidW;
  [self drawText:localize(@"Process_PID") inRect:line color:dim font:titleFont
       alignment:NSTextAlignmentRight];
  line.origin.x = c.cmdX, line.size.width = c.cmdW;
  [self drawText:localize(@"Process_CMD") inRect:line color:dim font:titleFont
       alignment:NSTextAlignmentLeft];
  line.origin.x = c.userX, line.size.width = c.userW;
  [self drawText:localize(@"Process_USER") inRect:line color:dim font:titleFont
       alignment:NSTextAlignmentLeft];
  line.origin.x = c.cpuX, line.size.width = c.numW;
  [self drawText:sortTitle(@"Process_CPU", ProcessByCPU) inRect:line
           color:g_processOrder == ProcessByCPU ? bright : dim font:titleFont
       alignment:NSTextAlignmentRight];
  line.origin.x = c.gpuX;
  [self drawText:sortTitle(@"Process_GPU", ProcessByGPU) inRect:line
           color:g_processOrder == ProcessByGPU ? bright : dim font:titleFont
       alignment:NSTextAlignmentRight];
  line.origin.x = c.memX;
  [self drawText:sortTitle(@"Process_MEM", ProcessByMemory) inRect:line
           color:g_processOrder == ProcessByMemory ? bright : dim font:titleFont
       alignment:NSTextAlignmentRight];

  int rows = MIN(g_processCount, processRowCapacity());
  for (int i = 0; i < rows; i++) {
    const menubar_proc_t *p = &g_processRows[i];
    line = NSMakeRect(0, kProcessHeaderH + i * kPanelRowH, 0, kPanelRowH);
    line.origin.x = 0, line.size.width = c.pidW;
    [self drawText:[NSString stringWithFormat:@"%d", p->pid] inRect:line
             color:dim font:font alignment:NSTextAlignmentRight];
    line.origin.x = c.cmdX, line.size.width = c.cmdW;
    [self drawText:[NSString stringWithUTF8String:p->name] ?: @"" inRect:line
             color:bright font:font alignment:NSTextAlignmentLeft];
    line.origin.x = c.userX, line.size.width = c.userW;
    [self drawText:[NSString stringWithUTF8String:p->user] ?: @"" inRect:line
             color:dim font:font alignment:NSTextAlignmentLeft];
    line.origin.x = c.cpuX, line.size.width = c.numW;
    [self drawText:[NSString stringWithFormat:@"%.1f%%", p->cpu_percent]
            inRect:line color:bright font:font alignment:NSTextAlignmentRight];
    line.origin.x = c.gpuX;
    // Most processes never touch the GPU; a column of zeros would hide the
    // few that do.
    [self drawText:p->gpu_percent >= 0.05
                       ? [NSString stringWithFormat:@"%.1f%%", p->gpu_percent]
                       : @"–"
            inRect:line color:p->gpu_percent >= 0.05 ? bright : dim font:font
         alignment:NSTextAlignmentRight];
    line.origin.x = c.memX;
    [self drawText:processMemoryText(p->rss_bytes) inRect:line color:bright
              font:font alignment:NSTextAlignmentRight];
  }
}
// A click on the CPU, GPU or MEM title sorts by that column.
- (void)mouseDown:(NSEvent *)event {
  NSPoint at = [self convertPoint:event.locationInWindow fromView:nil];
  if (at.y > kProcessHeaderH)
    return;
  process_columns_t c = processColumns(self.bounds.size.width);
  int order = -1;
  if (at.x >= c.memX)
    order = ProcessByMemory;
  else if (at.x >= c.gpuX)
    order = ProcessByGPU;
  else if (at.x >= c.cpuX)
    order = ProcessByCPU;
  if (order < 0 || order == g_processOrder)
    return;
  g_processOrder = order;
  self.needsDisplay = YES;
  refreshProcesses(YES);
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
  return YES;
}
@end

static BOOL processListOnScreen(void) {
  return g_panel && g_panel.visible && g_panelTab == PanelTabProcesses;
}

// Reads the list off the main thread and shows it. With show unset the
// reading is only taken to start the clock: CPU shares are what a process
// used between two readings, and after a pause that is not "now".
static void refreshProcesses(BOOL show) {
  if (g_processBusy)
    return;
  int limit = processRowCapacity();
  if (limit <= 0)
    return;
  g_processBusy = YES;
  int order = g_processOrder;
  double gpuPercent = g_haveStatusMetrics ? g_statusMetrics.gpu_percent : 0;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    menubar_proc_t *rows = calloc(kProcessRowsMax, sizeof(menubar_proc_t));
    int count = rows ? GoMenuBarProcesses(rows, limit, order, gpuPercent) : 0;
    dispatch_async(dispatch_get_main_queue(), ^{
      g_processBusy = NO;
      // The order may have been changed while this reading was under way.
      if (show && rows && order == g_processOrder) {
        g_processCount = MAX(0, MIN(count, kProcessRowsMax));
        memcpy(g_processRows, rows, sizeof(menubar_proc_t) * g_processCount);
        g_processView.needsDisplay = YES;
      }
      free(rows);
    });
  });
}

// Runs the readings while the list is on screen and at no other time.
static void syncProcessTimer(void) {
  BOOL wanted = processListOnScreen();
  if (!wanted) {
    [g_processTimer invalidate];
    g_processTimer = nil;
    return;
  }
  if (g_processTimer)
    return;
  refreshProcesses(NO);
  g_processTimer =
      [NSTimer timerWithTimeInterval:kProcessInterval
                             repeats:YES
                               block:^(NSTimer *timer) {
                                 refreshProcesses(YES);
                               }];
  g_processTimer.tolerance = 0.2;
  [[NSRunLoop mainRunLoop] addTimer:g_processTimer
                            forMode:NSRunLoopCommonModes];
  // The first figures a second after the clock was started, not a whole
  // interval later.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   if (processListOnScreen())
                     refreshProcesses(YES);
                 });
}

static void layoutPanel(void);
static void selectPanelTab(int tab) {
  if (tab == g_panelTab)
    return;
  g_panelTab = tab;
  layoutPanel();
  syncProcessTimer();
}

// Time since boot in seconds, sleep included, as the TUI reports it; 0 when
// unknown.
static long systemUptimeSeconds(void) {
  struct timeval boot;
  size_t size = sizeof(boot);
  if (sysctlbyname("kern.boottime", &boot, &size, NULL, 0) != 0)
    return 0;
  struct timeval now;
  gettimeofday(&now, NULL);
  return now.tv_sec > boot.tv_sec ? (long)(now.tv_sec - boot.tv_sec) : 0;
}

// To the minute: the header is redrawn with every sample, and seconds
// ticking there would only pull the eye.
static NSString *panelUptimeValue(long seconds) {
  long days = seconds / 86400;
  long hours = (seconds / 3600) % 24;
  long minutes = (seconds / 60) % 60;
  if (days > 0)
    return [NSString stringWithFormat:@"%ldd %ldh %ldm", days, hours, minutes];
  if (hours > 0)
    return [NSString stringWithFormat:@"%ldh %ldm", hours, minutes];
  return [NSString stringWithFormat:@"%ldm", minutes];
}

static NSAttributedString *panelUptimeText(long seconds) {
  NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
  style.alignment = NSTextAlignmentRight;
  NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
      initWithString:[NSString stringWithFormat:@"%@  ",
                                                chartTitle(@"Info_Uptime")]
          attributes:@{
            NSFontAttributeName : headerFont(),
            NSForegroundColorAttributeName : labelDimColor(),
            NSParagraphStyleAttributeName : style
          }];
  [text appendAttributedString:
            [[NSAttributedString alloc]
                initWithString:panelUptimeValue(seconds)
                    attributes:@{
                      NSFontAttributeName : headerFont(),
                      NSForegroundColorAttributeName : headerColor(),
                      NSParagraphStyleAttributeName : style
                    }]];
  return text;
}
static NSBox *g_panelSepTop = nil;
static NSBox *g_panelSepBottom = nil;
static NSMutableArray<NSView *> *g_panelActions = nil;
static id g_panelClickMonitor = nil;
static NSTimeInterval g_panelClosedAt = 0;

@interface MactopActionView : NSView
@property(copy, nonatomic) NSString *title;
@property(copy, nonatomic) NSString *shortcut;
@property(copy, nonatomic) NSString *symbolName;
@property(assign, nonatomic) SEL action;
@property(assign, nonatomic) BOOL destructive;
@property(assign, nonatomic) BOOL hovered;
@property(assign, nonatomic) BOOL pressed;
@end
@implementation MactopActionView
- (instancetype)initWithTitle:(NSString *)title
                     shortcut:(NSString *)shortcut
                       symbol:(NSString *)symbolName
                  destructive:(BOOL)destructive
                       action:(SEL)action {
  self = [super initWithFrame:NSMakeRect(0, 0, 100, kPanelActionH)];
  if (self) {
    _title = [title copy];
    _shortcut = [shortcut copy];
    _symbolName = [symbolName copy];
    _destructive = destructive;
    _action = action;
  }
  return self;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
  return YES;
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea *area in [self.trackingAreas copy])
    [self removeTrackingArea:area];
  [self addTrackingArea:[[NSTrackingArea alloc]
                            initWithRect:self.bounds
                                 options:NSTrackingMouseEnteredAndExited |
                                         NSTrackingActiveAlways
                                   owner:self
                                userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event {
  self.hovered = YES;
  self.needsDisplay = YES;
}
- (void)mouseExited:(NSEvent *)event {
  self.hovered = NO;
  self.pressed = NO;
  self.needsDisplay = YES;
}
- (void)mouseDown:(NSEvent *)event {
  self.pressed = YES;
  self.needsDisplay = YES;
}
- (void)mouseUp:(NSEvent *)event {
  NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
  BOOL inside = NSPointInRect(point, self.bounds);
  self.pressed = NO;
  self.hovered = NO;
  self.needsDisplay = YES;
  if (!inside)
    return;
  closePanel();
  [NSApp sendAction:self.action to:g_delegate from:self];
}
- (void)drawRect:(NSRect)dirtyRect {
  BOOL dark = NO;
  if (@available(macOS 10.14, *)) {
    NSAppearanceName match = [self.effectiveAppearance
        bestMatchFromAppearancesWithNames:@[
          NSAppearanceNameAqua, NSAppearanceNameDarkAqua
        ]];
    dark = [match isEqualToString:NSAppearanceNameDarkAqua];
  }
  NSRect pill = NSInsetRect(self.bounds, 0.5, 0.5);
  CGFloat radius = 9.0;
  NSBezierPath *bgPath =
      [NSBezierPath bezierPathWithRoundedRect:pill xRadius:radius yRadius:radius];

  NSColor *fillColor =
      [NSColor colorWithWhite:dark ? 1.0 : 0.0 alpha:dark ? 0.065 : 0.045];
  NSColor *strokeColor =
      [NSColor colorWithWhite:dark ? 1.0 : 0.0 alpha:dark ? 0.13 : 0.10];
  NSColor *textColor = menuBarLabelColor();
  NSColor *iconColor =
      self.destructive
          ? [[NSColor systemRedColor] colorWithAlphaComponent:0.85]
          : [menuBarLabelColor() colorWithAlphaComponent:0.82];
  NSColor *hintColor = labelDimColor();

  if (self.pressed) {
    if (self.destructive) {
      fillColor = [[NSColor systemRedColor] colorWithAlphaComponent:0.85];
      strokeColor = [[NSColor systemRedColor] colorWithAlphaComponent:0.95];
      textColor = [NSColor whiteColor];
      iconColor = [NSColor whiteColor];
      hintColor = [[NSColor whiteColor] colorWithAlphaComponent:0.8];
    } else {
      fillColor =
          [[NSColor controlAccentColor] colorWithAlphaComponent:0.85];
      strokeColor =
          [[NSColor controlAccentColor] colorWithAlphaComponent:0.95];
      textColor = [NSColor whiteColor];
      iconColor = [NSColor whiteColor];
      hintColor = [[NSColor whiteColor] colorWithAlphaComponent:0.8];
    }
  } else if (self.hovered) {
    if (self.destructive) {
      fillColor = [[NSColor systemRedColor] colorWithAlphaComponent:0.18];
      strokeColor = [[NSColor systemRedColor] colorWithAlphaComponent:0.42];
      textColor = [NSColor systemRedColor];
      iconColor = [NSColor systemRedColor];
      hintColor = [[NSColor systemRedColor] colorWithAlphaComponent:0.75];
    } else {
      fillColor =
          [NSColor colorWithWhite:dark ? 1.0 : 0.0 alpha:dark ? 0.14 : 0.09];
      strokeColor =
          [NSColor colorWithWhite:dark ? 1.0 : 0.0 alpha:dark ? 0.24 : 0.16];
      iconColor = textColor;
    }
  }

  [fillColor set];
  [bgPath fill];
  [strokeColor set];
  [bgPath setLineWidth:1.0];
  [bgPath stroke];

  NSFont *font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
  NSFont *hintFont =
      [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
  NSDictionary *titleAttrs =
      @{NSFontAttributeName : font, NSForegroundColorAttributeName : textColor};
  NSDictionary *hintAttrs = @{
    NSFontAttributeName : hintFont,
    NSForegroundColorAttributeName : hintColor
  };

  CGFloat leftPad = 10;
  CGFloat rightPad = 10;
  CGFloat hintW = 0;
  if (self.shortcut.length > 0) {
    NSSize hs = [self.shortcut sizeWithAttributes:hintAttrs];
    CGFloat capW = hs.width + 10;
    CGFloat capH = 18;
    NSRect capRect = NSMakeRect(self.bounds.size.width - rightPad - capW,
                                (self.bounds.size.height - capH) / 2.0, capW,
                                capH);
    NSBezierPath *cap =
        [NSBezierPath bezierPathWithRoundedRect:capRect xRadius:5 yRadius:5];
    [[NSColor colorWithWhite:dark ? 1.0 : 0.0
                       alpha:(self.pressed ? 0.18 : (dark ? 0.07 : 0.05))] set];
    [cap fill];
    [self.shortcut
           drawAtPoint:NSMakePoint(NSMidX(capRect) - hs.width / 2.0,
                                   NSMidY(capRect) - hs.height / 2.0)
        withAttributes:hintAttrs];
    hintW = capW + 6;
  }

  CGFloat iconW = 0;
  if (self.symbolName.length > 0) {
    NSImage *sym = settingsSymbol(self.symbolName, 12.5, iconColor);
    if (sym) {
      CGFloat side = 14;
      NSRect iconRect = NSMakeRect(leftPad,
                                   (self.bounds.size.height - side) / 2.0,
                                   side, side);
      [sym drawInRect:iconRect];
      iconW = side + 6;
    }
  }

  NSSize ts = [self.title sizeWithAttributes:titleAttrs];
  NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
  style.lineBreakMode = NSLineBreakByTruncatingTail;
  NSMutableDictionary *clipped = [titleAttrs mutableCopy];
  clipped[NSParagraphStyleAttributeName] = style;
  CGFloat textX = leftPad + iconW;
  CGFloat textW = MAX(0, self.bounds.size.width - textX - rightPad - hintW);
  [self.title drawInRect:NSMakeRect(textX,
                                    (self.bounds.size.height - ts.height) / 2.0,
                                    textW, ts.height)
          withAttributes:clipped];
}
@end

@interface MactopPanel : NSPanel
@end
@implementation MactopPanel
- (BOOL)canBecomeKeyWindow {
  return YES;
}
- (void)cancelOperation:(id)sender {
  closePanel();
}
- (void)flagsChanged:(NSEvent *)event {
  syncArrangeMode();
  [super flagsChanged:event];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
  NSEventModifierFlags flags =
      event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
  if (flags == NSEventModifierFlagCommand) {
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    SEL action = NULL;
    if ([key isEqualToString:@","])
      action = @selector(openSettings:);
    else if ([key isEqualToString:@"t"])
      action = @selector(openTUI:);
    else if ([key isEqualToString:@"q"])
      action = @selector(quitApp:);
    if (action) {
      closePanel();
      [NSApp sendAction:action to:g_delegate from:self];
      return YES;
    }
  }
  return [super performKeyEquivalent:event];
}
@end

// A section shows when its header is not hidden and at least one of its rows
// is; returns the number of rows it takes, header included.
static NSInteger panelSectionRows(NSArray<MactopRow *> *section) {
  if (section.count == 0 || section.firstObject.hidden)
    return 0;
  NSInteger rows = 0;
  for (NSUInteger i = 1; i < section.count; i++) {
    if (!section[i].hidden)
      rows++;
  }
  return rows > 0 ? rows + 1 : 0;
}

// ---- Rearranging the panel ----
// While Command is held the sections of the columns and the graphs can be
// dragged to another place. Each is a block: what it is, and where the last
// layout put it.
@interface MactopBlock : NSObject
@property(copy, nonatomic) NSString *name;
@property(assign, nonatomic) BOOL graph;
@property(assign, nonatomic) NSRect rect;
// Sections: the column. Graphs: the place in the row.
@property(assign, nonatomic) NSInteger column;
@property(assign, nonatomic) NSInteger row;
// A graph that takes the whole row.
@property(assign, nonatomic) BOOL wide;
@end
@implementation MactopBlock
@end

static NSMutableArray<MactopBlock *> *g_panelBlocks = nil;
static CGFloat g_panelColumnsTop = 0;

static void panelAddBlock(NSString *name, BOOL graph, NSRect rect,
                          NSInteger column, NSInteger row, BOOL wide) {
  if (!name)
    return;
  MactopBlock *block = [[MactopBlock alloc] init];
  block.name = name;
  block.graph = graph;
  block.rect = rect;
  block.column = column;
  block.row = row;
  block.wide = wide;
  [g_panelBlocks addObject:block];
}

static NSString *panelSectionName(NSArray<MactopRow *> *section) {
  for (NSString *name in g_panelSections) {
    if (g_panelSections[name] == section)
      return name;
  }
  return nil;
}

// The graphs as rows: two to a row, the CPU clusters in a row of their own.
// A row is never left half empty for them: named after a graph that opens a
// row, they wait for the one that closes it. A graph left alone at the end
// takes its whole row.
static NSArray<NSArray<NSString *> *> *panelGraphRows(void) {
  NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
  NSString *open = nil;
  BOOL cpuWaits = NO;
  for (NSString *name in g_panelGraphOrder) {
    if ([name isEqualToString:kPanelCpuGraph]) {
      if (panelCpuSparkCount() == 0)
        continue;
      if (open)
        cpuWaits = YES;
      else
        [rows addObject:@[ name ]];
    } else if (open) {
      [rows addObject:@[ open, name ]];
      open = nil;
      if (cpuWaits)
        [rows addObject:@[ kPanelCpuGraph ]];
      cpuWaits = NO;
    } else {
      open = name;
    }
  }
  if (open)
    [rows addObject:@[ open ]];
  if (cpuWaits)
    [rows addObject:@[ kPanelCpuGraph ]];
  return rows;
}

// Puts the sections and the graphs in the order the config names. Whatever
// it does not name - a section added since it was written - keeps its
// default column, after the ones named.
static void applyPanelLayout(void) {
  NSMutableArray *columns = [NSMutableArray array];
  NSMutableSet<NSString *> *seen = [NSMutableSet set];
  NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
  NSString *saved = [NSString stringWithUTF8String:g_config.panel_sections];
  NSArray<NSString *> *savedColumns =
      saved.length > 0 ? [saved componentsSeparatedByString:@";"] : @[];
  for (NSUInteger c = 0; c < g_panelDefaultSections.count; c++) {
    NSMutableArray *column = [NSMutableArray array];
    if (c < savedColumns.count) {
      for (NSString *raw in [savedColumns[c] componentsSeparatedByString:@","]) {
        NSString *name = [raw stringByTrimmingCharactersInSet:space];
        if (!g_panelSections[name] || [seen containsObject:name])
          continue;
        [seen addObject:name];
        [column addObject:g_panelSections[name]];
      }
    }
    [columns addObject:column];
  }
  for (NSUInteger c = 0; c < g_panelDefaultSections.count; c++) {
    for (NSString *name in g_panelDefaultSections[c]) {
      if (![seen containsObject:name])
        [columns[c] addObject:g_panelSections[name]];
    }
  }
  g_panelColumns = columns;

  NSMutableArray<NSString *> *order = [NSMutableArray array];
  saved = [NSString stringWithUTF8String:g_config.panel_graphs];
  for (NSString *raw in
       saved.length > 0 ? [saved componentsSeparatedByString:@","] : @[]) {
    NSString *name = [raw stringByTrimmingCharactersInSet:space];
    if ([g_panelDefaultGraphs containsObject:name] &&
        ![order containsObject:name])
      [order addObject:name];
  }
  for (NSString *name in g_panelDefaultGraphs) {
    if (![order containsObject:name])
      [order addObject:name];
  }
  g_panelGraphOrder = order;
}

static void savePanelLayout(void) {
  NSMutableArray<NSString *> *columns = [NSMutableArray array];
  for (NSArray<NSArray<MactopRow *> *> *column in g_panelColumns) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSArray<MactopRow *> *section in column) {
      NSString *name = panelSectionName(section);
      if (name)
        [names addObject:name];
    }
    [columns addObject:[names componentsJoinedByString:@","]];
  }
  NSString *sections = [columns componentsJoinedByString:@";"];
  NSString *graphs = [g_panelGraphOrder componentsJoinedByString:@","];
  strlcpy(g_config.panel_sections, sections.UTF8String,
          sizeof(g_config.panel_sections));
  strlcpy(g_config.panel_graphs, graphs.UTF8String,
          sizeof(g_config.panel_graphs));
  dispatch_async(configSaveQueue(), ^{
    GoSaveMenuBarPanelLayout(sections.UTF8String, graphs.UTF8String);
  });
}

static void resetPanelLayout(void) {
  g_config.panel_sections[0] = '\0';
  g_config.panel_graphs[0] = '\0';
  if (!g_panelSections)
    return;
  applyPanelLayout();
  layoutPanel();
  savePanelLayout();
}

// Lies over the whole panel and is shown while Command is held. It outlines
// every block, and takes the mouse over them: a block dragged follows the
// pointer as a picture of itself, a bar marks where it would land, and on
// release it moves there.
@interface MactopArrangeView : NSView
@property(assign, nonatomic) BOOL active;
@end
@implementation MactopArrangeView {
  NSString *_dragName;
  BOOL _dragGraph;
  NSPoint _grab;
  NSPoint _point;
  NSImage *_ghost;
  NSSize _ghostSize;
  BOOL _hasTarget;
  NSRect _targetBar;
  // Sections: the column and the section to go before, nil for the end.
  // Graphs: the graph to go before or after.
  NSInteger _targetColumn;
  NSString *_targetAnchor;
  BOOL _targetAfter;
}
- (void)setActive:(BOOL)active {
  _active = active;
  if (!active)
    [self cancelDrag];
  self.hidden = !active;
  self.needsDisplay = YES;
}
- (void)cancelDrag {
  _dragName = nil;
  _ghost = nil;
  _hasTarget = NO;
  _targetAnchor = nil;
  self.needsDisplay = YES;
}
- (MactopBlock *)blockAt:(NSPoint)point {
  for (MactopBlock *block in g_panelBlocks) {
    if (NSPointInRect(point, block.rect))
      return block;
  }
  return nil;
}
- (MactopBlock *)draggedBlock {
  for (MactopBlock *block in g_panelBlocks) {
    if (_dragName && block.graph == _dragGraph &&
        [block.name isEqualToString:_dragName])
      return block;
  }
  return nil;
}
// Everything but the blocks stays clickable: the tabs, the actions.
- (NSView *)hitTest:(NSPoint)point {
  if (!self.active || self.hidden)
    return nil;
  NSPoint p = [self convertPoint:point fromView:self.superview];
  return (_dragName || [self blockAt:p]) ? self : nil;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
  return YES;
}
- (void)mouseDown:(NSEvent *)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  MactopBlock *block = [self blockAt:p];
  if (!block)
    return;
  _dragName = block.name;
  _dragGraph = block.graph;
  _grab = NSMakePoint(p.x - block.rect.origin.x, p.y - block.rect.origin.y);
  _point = p;
  _ghostSize = block.rect.size;
  // A picture of the block as it is now, without the outlines over it.
  NSView *content = self.superview;
  self.hidden = YES;
  NSBitmapImageRep *rep =
      [content bitmapImageRepForCachingDisplayInRect:block.rect];
  if (rep) {
    [content cacheDisplayInRect:block.rect toBitmapImageRep:rep];
    _ghost = [[NSImage alloc] initWithSize:block.rect.size];
    [_ghost addRepresentation:rep];
  }
  self.hidden = NO;
  [self updateTarget];
  self.needsDisplay = YES;
}
- (void)mouseDragged:(NSEvent *)event {
  if (!_dragName)
    return;
  _point = [self convertPoint:event.locationInWindow fromView:nil];
  [self updateTarget];
  self.needsDisplay = YES;
}
- (void)mouseUp:(NSEvent *)event {
  if (!_dragName)
    return;
  _point = [self convertPoint:event.locationInWindow fromView:nil];
  [self updateTarget];
  BOOL moved = _hasTarget && [self applyTarget];
  [self cancelDrag];
  if (moved) {
    layoutPanel();
    savePanelLayout();
  }
}
- (void)updateTarget {
  _hasTarget = NO;
  _targetAnchor = nil;
  if (!_dragName)
    return;
  const CGFloat bar = 3;
  if (!_dragGraph) {
    CGFloat colW = panelColumnWidth();
    NSInteger columns = (NSInteger)g_panelColumns.count;
    NSInteger c = (NSInteger)floor((_point.x - kPanelPad + kPanelColGap / 2.0) /
                                   (colW + kPanelColGap));
    c = MAX((NSInteger)0, MIN(columns - 1, c));
    MactopBlock *before = nil, *last = nil;
    for (MactopBlock *block in g_panelBlocks) {
      if (block.graph || block.column != c ||
          [block.name isEqualToString:_dragName])
        continue;
      if (_point.y > NSMidY(block.rect)) {
        before = block;
        break;
      }
      last = block;
    }
    CGFloat y = g_panelColumnsTop;
    if (before)
      y = NSMaxY(before.rect) + (last ? kPanelSectionGap / 2.0 : 0);
    else if (last)
      y = NSMinY(last.rect) - kPanelSectionGap / 2.0;
    _targetColumn = c;
    _targetAnchor = before.name;
    _targetBar = NSMakeRect(kPanelPad + c * (colW + kPanelColGap) +
                                kPanelRowInset,
                            y - bar / 2.0, colW - 2 * kPanelRowInset, bar);
    _hasTarget = YES;
    return;
  }
  MactopBlock *target = nil;
  CGFloat nearest = CGFLOAT_MAX;
  for (MactopBlock *block in g_panelBlocks) {
    if (!block.graph)
      continue;
    CGFloat dx = MAX(MAX(NSMinX(block.rect) - _point.x, (CGFloat)0),
                     _point.x - NSMaxX(block.rect));
    CGFloat dy = MAX(MAX(NSMinY(block.rect) - _point.y, (CGFloat)0),
                     _point.y - NSMaxY(block.rect));
    CGFloat distance = dx * dx + dy * dy;
    if (distance < nearest) {
      nearest = distance;
      target = block;
    }
  }
  // Over its own place a graph has nowhere to go.
  if (!target || [target.name isEqualToString:_dragName])
    return;
  if ([_dragName isEqualToString:kPanelCpuGraph] || target.wide) {
    // A whole row moves, or one is the target: above it or below it.
    BOOL after = _point.y < NSMidY(target.rect);
    MactopBlock *anchor = nil;
    for (MactopBlock *block in g_panelBlocks) {
      if (!block.graph || block.row != target.row ||
          [block.name isEqualToString:_dragName])
        continue;
      if (!anchor || after)
        anchor = block;
    }
    if (!anchor)
      return;
    _targetAnchor = anchor.name;
    _targetAfter = after;
    _targetBar = NSMakeRect(
        kPanelPad + kPanelRowInset,
        (after ? NSMinY(target.rect) : NSMaxY(target.rect)) - bar / 2.0,
        panelContentWidth() - 2 * kPanelRowInset, bar);
  } else {
    BOOL after = _point.x > NSMidX(target.rect);
    _targetAnchor = target.name;
    _targetAfter = after;
    _targetBar = NSMakeRect(
        (after ? NSMaxX(target.rect) + kPanelColGap / 2.0
               : NSMinX(target.rect) - kPanelColGap / 2.0) -
            bar / 2.0,
        NSMinY(target.rect) + kPanelSparkPadY, bar,
        target.rect.size.height - 2 * kPanelSparkPadY);
  }
  _hasTarget = YES;
}
- (BOOL)applyTarget {
  if (!_dragGraph) {
    NSArray<MactopRow *> *section = g_panelSections[_dragName];
    if (!section || _targetColumn < 0 ||
        _targetColumn >= (NSInteger)g_panelColumns.count)
      return NO;
    for (NSMutableArray *column in g_panelColumns)
      [column removeObjectIdenticalTo:section];
    NSMutableArray *column = g_panelColumns[(NSUInteger)_targetColumn];
    NSUInteger index = column.count;
    if (_targetAnchor) {
      NSUInteger found =
          [column indexOfObjectIdenticalTo:g_panelSections[_targetAnchor]];
      if (found != NSNotFound)
        index = found;
    }
    [column insertObject:section atIndex:index];
    return YES;
  }
  if (!_targetAnchor || [_targetAnchor isEqualToString:_dragName])
    return NO;
  [g_panelGraphOrder removeObject:_dragName];
  NSUInteger index = [g_panelGraphOrder indexOfObject:_targetAnchor];
  if (index == NSNotFound)
    index = g_panelGraphOrder.count;
  else if (_targetAfter)
    index++;
  [g_panelGraphOrder insertObject:_dragName atIndex:index];
  // Keep the order as the rows show it, so that what is saved reads the
  // way the panel looks.
  if (panelCpuSparkCount() > 0) {
    NSMutableArray<NSString *> *shown = [NSMutableArray array];
    for (NSArray<NSString *> *row in panelGraphRows())
      [shown addObjectsFromArray:row];
    g_panelGraphOrder = shown;
  }
  return YES;
}
- (void)drawRect:(NSRect)dirtyRect {
  if (!self.active)
    return;
  NSColor *accent = [NSColor controlAccentColor];
  MactopBlock *dragged = [self draggedBlock];
  for (MactopBlock *block in g_panelBlocks) {
    BOOL home = block == dragged;
    NSBezierPath *outline =
        [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(block.rect, 1.5, 1.5)
                                        xRadius:6
                                        yRadius:6];
    [[accent colorWithAlphaComponent:home ? 0.04 : 0.08] setFill];
    [outline fill];
    [outline setLineWidth:1];
    if (home) {
      CGFloat dash[2] = {4, 3};
      [outline setLineDash:dash count:2 phase:0];
    }
    [[accent colorWithAlphaComponent:home ? 0.4 : 0.6] setStroke];
    [outline stroke];
  }
  if (!_dragName)
    return;
  if (_hasTarget) {
    [accent setFill];
    [[NSBezierPath bezierPathWithRoundedRect:_targetBar xRadius:1.5 yRadius:1.5]
        fill];
  }
  NSRect ghost = NSMakeRect(_point.x - _grab.x, _point.y - _grab.y,
                            _ghostSize.width, _ghostSize.height);
  NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:ghost
                                                       xRadius:6
                                                       yRadius:6];
  [[[NSColor windowBackgroundColor] colorWithAlphaComponent:0.9] setFill];
  [card fill];
  [_ghost drawInRect:ghost
            fromRect:NSZeroRect
           operation:NSCompositingOperationSourceOver
            fraction:0.9];
  [card setLineWidth:1.5];
  [accent setStroke];
  [card stroke];
}
@end

static MactopArrangeView *g_arrangeView = nil;

static void syncArrangeMode(void) {
  if (!g_arrangeView)
    return;
  BOOL want = g_panel.visible &&
              ([NSEvent modifierFlags] & NSEventModifierFlagCommand) != 0;
  if (want != g_arrangeView.active)
    g_arrangeView.active = want;
}

static void positionPanel(void) {
  NSWindow *buttonWindow = g_delegate.statusItem.button.window;
  if (!g_panel || !buttonWindow)
    return;
  NSRect anchor = buttonWindow.frame;
  NSSize size = g_panel.frame.size;
  NSScreen *screen = buttonWindow.screen ?: [NSScreen mainScreen];
  NSRect visible = screen.visibleFrame;
  CGFloat x = NSMidX(anchor) - size.width / 2.0;
  x = MAX(NSMinX(visible) + 6, MIN(x, NSMaxX(visible) - size.width - 6));
  CGFloat y = NSMinY(anchor) - size.height - 4;
  [g_panel setFrameOrigin:NSMakePoint(round(x), round(y))];
}

static void layoutPanel(void) {
  if (!g_panel)
    return;
  CGFloat contentW = panelContentWidth();
  CGFloat colW = panelColumnWidth();
  CGFloat sparkW = panelSparkWidth();

  CGFloat columnsH = 0;
  for (NSArray<NSArray<MactopRow *> *> *column in g_panelColumns) {
    CGFloat h = 0;
    for (NSArray<MactopRow *> *section in column) {
      NSInteger rows = panelSectionRows(section);
      if (rows == 0)
        continue;
      if (h > 0)
        h += kPanelSectionGap;
      h += rows * kPanelRowH;
    }
    columnsH = MAX(columnsH, h);
  }

  NSUInteger cpuSparks = panelCpuSparkCount();
  NSArray<NSArray<NSString *> *> *graphRows = panelGraphRows();
  NSInteger sparkRows = (NSInteger)graphRows.count;
  CGFloat fixedH = kPanelPad + kPanelHeaderH + 9 + columnsH + kPanelSectionGap +
                   kPanelRowH + 9 + kPanelActionH + kPanelPad;
  NSScreen *screen =
      g_delegate.statusItem.button.window.screen ?: [NSScreen mainScreen];
  CGFloat room = screen.visibleFrame.size.height - 12 - fixedH;
  CGFloat fitting = floor(room / MAX((NSInteger)1, sparkRows)) -
                    2 * kPanelSparkPadY;
  g_panelSparkHeight =
      MAX(40, MIN((CGFloat)g_config.sparkline_height, fitting));
  CGFloat sparkH = panelSparkHeight() + 2 * kPanelSparkPadY;
  CGFloat totalH = kPanelPad + kPanelHeaderH + 9 + columnsH + kPanelSectionGap +
                   kPanelRowH + sparkRows * sparkH + 9 + kPanelActionH +
                   kPanelPad;
  CGFloat totalW = contentW + 2 * kPanelPad;

  NSSize current = g_panel.frame.size;
  if (current.width != totalW || current.height != totalH) {
    [g_panel setContentSize:NSMakeSize(totalW, totalH)];
    if (g_panel.visible)
      positionPanel();
  }

  CGFloat y = totalH - kPanelPad - kPanelHeaderH;
  CGFloat brandW = 84;
  [g_panelBrand setFrameOrigin:NSMakePoint(kPanelPad, y)];
  // Uptime sits at the right end of the header, in a slot as wide as the
  // longest value it can show, so the model name beside it never shifts.
  CGFloat uptimeW =
      ceil([panelUptimeText(999L * 86400 + 23 * 3600 + 59 * 60) size].width) +
      4;
  CGFloat headerY = y + (kPanelHeaderH - kPanelRowH) / 2.0;
  g_panelUptime.frame =
      NSMakeRect(kPanelPad + contentW - kPanelRowInset - uptimeW, headerY,
                 uptimeW, kPanelRowH);
  MactopLabelView *model = (MactopLabelView *)g_delegate.modelItem.view;
  [model setRowWidth:contentW - brandW - uptimeW];
  [model setFrameOrigin:NSMakePoint(kPanelPad + brandW, headerY)];
  y -= 5;
  g_panelSepTop.frame =
      NSMakeRect(kPanelPad + kPanelRowInset, y, contentW - 2 * kPanelRowInset, 1);
  y -= 4;

  CGFloat top = y;
  g_panelColumnsTop = top;
  g_panelBlocks = [NSMutableArray array];
  NSUInteger columnIndex = 0;
  for (NSArray<NSArray<MactopRow *> *> *column in g_panelColumns) {
    CGFloat x = kPanelPad + columnIndex * (colW + kPanelColGap);
    CGFloat cy = top;
    for (NSArray<MactopRow *> *section in column) {
      BOOL shown = panelSectionRows(section) > 0;
      if (shown && cy != top)
        cy -= kPanelSectionGap;
      CGFloat sectionTop = cy;
      for (MactopRow *item in section) {
        NSView *row = item.view;
        row.hidden = !shown || item.hidden;
        if (row.hidden)
          continue;
        cy -= kPanelRowH;
        [(id)row setRowWidth:colW];
        [row setFrameOrigin:NSMakePoint(x, cy)];
      }
      if (shown)
        panelAddBlock(panelSectionName(section), NO,
                      NSMakeRect(x, cy, colW, sectionTop - cy),
                      (NSInteger)columnIndex, 0, NO);
    }
    columnIndex++;
  }

  y = top - columnsH - kPanelSectionGap - kPanelRowH;
  // The two titles are the switch between the graphs and the process list:
  // the one shown is at full strength, the other dimmed.
  BOOL processTab = g_panelTab == PanelTabProcesses;
  MactopLabelView *history = (MactopLabelView *)g_panelHistoryHeader.view;
  history.label.stringValue = historyHeaderTitle();
  CGFloat historyW =
      ceil([history.label.cell cellSize].width) + 2 + 2 * kPanelRowInset;
  [history setRowWidth:historyW];
  [history setFrameOrigin:NSMakePoint(kPanelPad, y)];
  history.alphaValue = processTab ? 0.45 : 1.0;
  MactopLabelView *processTitle = (MactopLabelView *)g_panelProcessHeader.view;
  CGFloat processTitleW =
      ceil([processTitle.label.cell cellSize].width) + 2 + 2 * kPanelRowInset;
  [processTitle setRowWidth:processTitleW];
  [processTitle setFrameOrigin:NSMakePoint(kPanelPad + historyW + 6, y)];
  processTitle.alphaValue = processTab ? 1.0 : 0.45;
  g_processView.hidden = !processTab;
  g_processView.frame =
      NSMakeRect(kPanelPad + kPanelRowInset, y - sparkRows * sparkH,
                 contentW - 2 * kPanelRowInset, sparkRows * sparkH - 2);
  // The cluster graphs share the row equally, each with its own axis.
  CGFloat cpuSparkW =
      floor((contentW - 2 * kPanelRowInset -
             kPanelColGap * ((CGFloat)MAX((NSUInteger)1, cpuSparks) - 1)) /
            (CGFloat)MAX((NSUInteger)1, cpuSparks));
  CGFloat fullSparkW = contentW - 2 * kPanelRowInset;
  CGFloat sparkLeft = kPanelPad + kPanelRowInset;
  for (MactopRow *item in g_panelCpuSparks)
    item.view.hidden = item.hidden || processTab;
  for (NSUInteger r = 0; r < graphRows.count; r++) {
    NSArray<NSString *> *row = graphRows[r];
    CGFloat rowY = y - (CGFloat)(r + 1) * sparkH;
    if ([row.firstObject isEqualToString:kPanelCpuGraph]) {
      NSUInteger cpuIndex = 0;
      for (MactopRow *item in g_panelCpuSparks) {
        if (item.hidden)
          continue;
        MactopChartView *spark = (MactopChartView *)item.view;
        [spark setCellWidth:cpuSparkW];
        [spark setFrameOrigin:NSMakePoint(sparkLeft + cpuIndex * (cpuSparkW +
                                                                  kPanelColGap),
                                          rowY)];
        cpuIndex++;
      }
      if (!processTab)
        panelAddBlock(kPanelCpuGraph, YES,
                      NSMakeRect(sparkLeft, rowY, fullSparkW, sparkH), 0,
                      (NSInteger)r, YES);
      continue;
    }
    // A graph alone in its row, the last of an odd number, takes all of it.
    BOOL alone = row.count == 1;
    for (NSUInteger i = 0; i < row.count; i++) {
      MactopChartView *spark = (MactopChartView *)g_panelGraphs[row[i]].view;
      spark.hidden = processTab;
      CGFloat cellW = alone ? fullSparkW : sparkW;
      CGFloat cellX = sparkLeft + i * (sparkW + kPanelColGap);
      [spark setCellWidth:cellW];
      [spark setFrameOrigin:NSMakePoint(cellX, rowY)];
      if (!processTab)
        panelAddBlock(row[i], YES, NSMakeRect(cellX, rowY, cellW, sparkH),
                      (NSInteger)i, (NSInteger)r, alone);
    }
  }
  y -= sparkRows * sparkH;
  g_arrangeView.frame = NSMakeRect(0, 0, totalW, totalH);
  g_arrangeView.needsDisplay = YES;

  y -= 4;
  g_panelSepBottom.frame =
      NSMakeRect(kPanelPad + kPanelRowInset, y, contentW - 2 * kPanelRowInset, 1);
  y -= 6 + kPanelActionH;
  CGFloat actionGap = 8;
  CGFloat actionW =
      floor((contentW - 2 * kPanelRowInset -
             actionGap * ((CGFloat)g_panelActions.count - 1)) /
            (CGFloat)MAX((NSUInteger)1, g_panelActions.count));
  for (NSUInteger i = 0; i < g_panelActions.count; i++) {
    g_panelActions[i].frame =
        NSMakeRect(kPanelPad + kPanelRowInset + i * (actionW + actionGap), y,
                   actionW, kPanelActionH);
  }
}

// How often the graphs are redrawn while the panel is open. They scroll by
// a few pixels per second at most, so this is enough for the motion to look
// continuous; a higher rate costs CPU without being visible. Nothing is
// redrawn while the panel is closed.
static const NSTimeInterval kPanelFrameInterval = 1.0 / 12.0;
static NSTimer *g_panelFrameTimer = nil;

static void invalidateCharts(void) {
  for (MactopRow *row in g_panelCpuSparks)
    row.view.needsDisplay = YES;
  for (MactopRow *row in g_panelSparks)
    row.view.needsDisplay = YES;
}

static NSString *historyHeaderTitle(void) {
  static NSDateComponentsFormatter *formatter = nil;
  if (!formatter) {
    formatter = [[NSDateComponentsFormatter alloc] init];
    formatter.unitsStyle = NSDateComponentsFormatterUnitsStyleShort;
    formatter.allowedUnits = NSCalendarUnitMinute;
  }
  NSString *span = [formatter stringFromTimeInterval:historyWindowSeconds()];
  return [NSString stringWithFormat:@"%@  \u00B7  %@", localize(@"Menu_HISTORY"),
                                    span ?: @""];
}

static void closePanel(void) {
  if (!g_panel || !g_panel.visible)
    return;
  [g_panel orderOut:nil];
  syncArrangeMode();
  [g_panelFrameTimer invalidate];
  g_panelFrameTimer = nil;
  syncProcessTimer();
  if (g_panelClickMonitor) {
    [NSEvent removeMonitor:g_panelClickMonitor];
    g_panelClickMonitor = nil;
  }
  [g_delegate.statusItem.button highlight:NO];
  g_panelClosedAt = [NSDate timeIntervalSinceReferenceDate];
}

static void showPanel(void) {
  if (!g_panel)
    return;
  layoutPanel();
  positionPanel();
  [g_panel makeKeyAndOrderFront:nil];
  [g_delegate.statusItem.button highlight:YES];
  syncProcessTimer();
  if (!g_panelFrameTimer) {
    g_panelFrameTimer =
        [NSTimer timerWithTimeInterval:kPanelFrameInterval
                               repeats:YES
                                 block:^(NSTimer *timer) {
                                   invalidateCharts();
                                   // Command may go down or up while the
                                   // pointer is elsewhere.
                                   syncArrangeMode();
                                 }];
    g_panelFrameTimer.tolerance = kPanelFrameInterval / 4;
    [[NSRunLoop mainRunLoop] addTimer:g_panelFrameTimer
                              forMode:NSRunLoopCommonModes];
  }
  if (!g_panelClickMonitor) {
    g_panelClickMonitor = [NSEvent
        addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown |
                                              NSEventMaskRightMouseDown |
                                              NSEventMaskOtherMouseDown
                                      handler:^(NSEvent *event) {
                                        closePanel();
                                      }];
  }
}

// Re-applies colors to every row. Required because NSTextField.textColor is
// cached at view creation, so existing rows don't pick up label color
// changes from the Settings window without an explicit refresh.
static void refreshAllMenuColors(void) {
  if (!g_panel)
    return;
  for (NSView *v in g_panel.contentView.subviews) {
    if ([v respondsToSelector:@selector(refreshColors)]) {
      [(id)v refreshColors];
    }
    if ([v isKindOfClass:[MactopActionView class]]) {
      v.needsDisplay = YES;
    }
  }
}

void setMenuBarConfig(menubar_config_t *cfg) {
  if (cfg) {
    g_config = *cfg;
    dispatch_async(dispatch_get_main_queue(), ^{
      refreshAllMenuColors();
      if (g_settingsWindow) {
        [g_settingsWindow syncUI];
      }
    });
  }
}

static void buildMenu(void) {
  @autoreleasepool {
    NSStatusBar *statusBar = [NSStatusBar systemStatusBar];
    g_delegate.statusItem =
        [statusBar statusItemWithLength:NSVariableStatusItemLength];
    NSStatusBarButton *button = g_delegate.statusItem.button;
    button.title = @" mactop ";
    button.toolTip = localize(@"Menu_Tooltip");
    CGFloat pfSize =
        (CGFloat)(g_config.power_font_size > 0 ? g_config.power_font_size : 11);
    button.font = [NSFont monospacedDigitSystemFontOfSize:pfSize
                                                   weight:NSFontWeightMedium];
    button.imagePosition = NSImageLeading;

    NSString *dash = @"—";
    NSString * (^withColon)(NSString *) = ^(NSString *key) {
      return [NSString stringWithFormat:@"%@:", localize(key)];
    };

    g_delegate.modelItem = makeHeaderItem(localize(@"Menu_AppleSilicon"));

    MactopRow *cpuHeader = makeHeaderItem(localize(@"Menu_CPU"));
    g_delegate.cpuUsageItem = makeMetricItem(localize(@"Menu_Usage"), dash);
    g_delegate.cpuEClusterItem =
        makeMetricItem(localize(@"Menu_ECluster"), dash);
    g_delegate.cpuPClusterItem =
        makeMetricItem(localize(@"Menu_PCluster"), dash);
    g_delegate.cpuSClusterItem =
        makeMetricItem(localize(@"Menu_SCluster"), dash);
    g_delegate.cpuSClusterItem.hidden =
        YES; // Hidden until S-cluster data arrives

    // Power and temperature each have one list for the whole machine, so
    // the sections of the parts do not repeat them. That leaves the Neural
    // Engine, which had nothing else, without a section: its power is in
    // the power list.
    g_delegate.thermalHeaderItem =
        makeHeaderItem(chartTitle(@"Menu_Thermal").localizedUppercaseString);
    g_delegate.tempCpuItem = makeMetricItem(withColon(@"Menu_CPU"), dash);
    g_delegate.tempEItem = makeMetricItem(localize(@"Menu_ECluster"), dash);
    g_delegate.tempPItem = makeMetricItem(localize(@"Menu_PCluster"), dash);
    g_delegate.tempSItem = makeMetricItem(localize(@"Menu_SCluster"), dash);
    g_delegate.tempGpuItem = makeMetricItem(withColon(@"Menu_GPU"), dash);
    g_delegate.tempSsdItem = makeMetricItem(@"SSD:", dash);
    g_delegate.tempDisplayItem =
        makeMetricItem(withColon(@"TempCategory_Display"), dash);
    // Until a sample brings their temperatures.
    g_delegate.tempEItem.hidden = YES;
    g_delegate.tempPItem.hidden = YES;
    g_delegate.tempSItem.hidden = YES;
    g_delegate.tempSsdItem.hidden = YES;
    g_delegate.tempDisplayItem.hidden = YES;

    MactopRow *gpuHeader = makeHeaderItem(localize(@"Menu_GPU"));
    g_delegate.gpuUsageItem = makeMetricItem(localize(@"Menu_Usage"), dash);
    g_delegate.gpuEffectiveItem =
        makeMetricItem(localize(@"Menu_Effective"), dash);
    g_delegate.gpuTflopsItem = makeMetricItem(localize(@"Menu_TFLOPs"), dash);

    MactopRow *memHeader = makeHeaderItem(localize(@"Menu_MEMORY"));
    g_delegate.memUsageItem = makeMetricItem(localize(@"Menu_RAM"), dash);
    g_delegate.memCompressedItem =
        makeMetricItem(localize(@"Menu_Compressed"), dash);
    g_delegate.memPressureItem =
        makeMetricItem(withColon(@"Info_MemoryPressure"), dash);
    g_delegate.dramBwItem = makeMetricItem(localize(@"Menu_DRAMBW"), dash);

    MactopRow *swapHeader = makeHeaderItem(
        settingsHeaderTitle(@"Menu_Swap").localizedUppercaseString);
    g_delegate.swapUsedItem = makeMetricItem(localize(@"Menu_Used"), dash);
    g_delegate.swapInItem = makeMetricItem(localize(@"Menu_SwapIn"), dash);
    g_delegate.swapOutItem = makeMetricItem(localize(@"Menu_SwapOut"), dash);
    MactopRow *loadHeader = makeHeaderItem(localize(@"Menu_LOAD_AVERAGE"));
    g_delegate.cpuLoadItem = makeMetricItem(localize(@"Menu_Load"), dash);

    MactopRow *netHeader = makeHeaderItem(localize(@"Menu_NETWORK"));
    g_delegate.netItem = makeMetricItem(netDownLabel(), dash);
    g_delegate.netOutItem = makeMetricItem(netUpLabel(), dash);
    g_delegate.netLinkItem = makeMetricItem(withColon(@"Info_WiFi"), dash);
    g_delegate.netLinkItem.hidden = YES;
    g_delegate.rdmaItem = makeMetricItem(localize(@"Menu_RDMA"), dash);

    MactopRow *diskHeader = makeHeaderItem(localize(@"Menu_DISK"));
    g_delegate.diskItem = makeMetricItem(localize(@"Menu_Read"), dash);
    g_delegate.diskWriteItem = makeMetricItem(localize(@"Menu_Write"), dash);
    g_delegate.diskFreeItem = makeMetricItem(localize(@"Menu_Free"), dash);
    g_delegate.diskFreeItem.hidden = YES;

    MactopRow *powerHeader = makeHeaderItem(localize(@"Menu_POWER"));
    g_delegate.powerHeaderItem = powerHeader;
    g_delegate.powerChipRestItem =
        makeMetricItem(localize(@"Menu_SoCOther"), dash);
    g_delegate.powerChipRestItem.hidden = YES;
    g_delegate.powerDisplayItem =
        makeMetricItem(withColon(@"TempCategory_Display"), dash);
    g_delegate.powerDisplayItem.hidden = YES;
    g_delegate.powerDisplayOtherItem =
        makeMetricItem(panelDisplayOtherLabel(), dash);
    g_delegate.powerDisplayOtherItem.hidden = YES;
    g_delegate.powerKeyboardItem =
        makeMetricItem(withColon(@"Menu_Keyboard"), dash);
    g_delegate.powerKeyboardItem.hidden = YES;
    g_delegate.powerSsdItem = makeMetricItem(@"SSD:", dash);
    g_delegate.powerSsdItem.hidden = YES;
    g_delegate.powerWifiItem = makeMetricItem(@"Wi-Fi:", dash);
    g_delegate.powerWifiItem.hidden = YES;
    g_delegate.powerFansItem = makeMetricItem(panelFansLabel(), dash);
    g_delegate.powerFansItem.hidden = YES;
    g_delegate.powerTotalItem = makeMetricItem(localize(@"Menu_Total"), dash);
    [(MactopMetricView *)g_delegate.powerTotalItem.view showRuleAbove];
    g_delegate.powerPackageItem =
        makeMetricItem(localize(@"Menu_System"), dash);
    g_delegate.powerCpuItem = makeMetricItem(withColon(@"Menu_CPU"), dash);
    g_delegate.powerGpuItem = makeMetricItem(withColon(@"Menu_GPU"), dash);
    g_delegate.powerAneItem = makeMetricItem(withColon(@"Overlay_ANE"), dash);
    g_delegate.powerDramItem = makeMetricItem(withColon(@"Overlay_DRAM"), dash);
    g_delegate.powerBatteryItem =
        makeMetricItem(withColon(@"Info_Battery"), dash);
    g_delegate.powerBatteryItem.hidden = YES;
    g_delegate.powerAdapterItem =
        makeMetricItem(withColon(@"Info_PowerSupply"), dash);
    g_delegate.powerAdapterItem.hidden = YES;

    g_delegate.fanHeaderItem = makeHeaderItem(localize(@"Menu_FANS"));
    NSString * (^fanLabel)(int) = ^(int index) {
      return [NSString
          stringWithFormat:@"%@:",
                           [NSString stringWithFormat:localize(@"Menu_FanItem"),
                                                      index]];
    };
    g_delegate.fan0Item = makeMetricItem(fanLabel(0), dash);
    g_delegate.fan1Item = makeMetricItem(fanLabel(1), dash);
    g_delegate.fan2Item = makeMetricItem(fanLabel(2), dash);
    g_delegate.fan3Item = makeMetricItem(fanLabel(3), dash);
    g_delegate.fanSepItem = [[MactopRow alloc] init];

    g_panelHistoryHeader = makeHeaderItem(localize(@"Menu_HISTORY"));
    g_panelProcessHeader = makeHeaderItem(localize(@"Menu_PROCESSES"));
    [g_panelHistoryHeader.view
        addGestureRecognizer:[[NSClickGestureRecognizer alloc]
                                 initWithTarget:g_delegate
                                         action:@selector(showHistoryTab:)]];
    [g_panelProcessHeader.view
        addGestureRecognizer:[[NSClickGestureRecognizer alloc]
                                 initWithTarget:g_delegate
                                         action:@selector(showProcessTab:)]];
    g_processView = [[MactopProcessView alloc] initWithFrame:NSZeroRect];
    g_processView.hidden = YES;
    g_delegate.cpuESparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawClusterHistory(view, size, 0, @"Menu_ECluster");
        });
    g_delegate.cpuPSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawClusterHistory(view, size, 1, @"Menu_PCluster");
        });
    g_delegate.cpuSSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawClusterHistory(view, size, 2, @"Menu_SCluster");
        });
    // Until the first sample says which clusters the chip has.
    g_delegate.cpuESparkItem.hidden = YES;
    g_delegate.cpuSSparkItem.hidden = YES;
    g_delegate.gpuSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          BOOL effective = g_config.show_effective != 0;
          BOOL clock = g_gpuFreqMaxMHz > 0;
          drawHistory(view, size, effective ? SeriesGPU : SeriesGPUPlain,
                      clock ? SeriesGPUFreq : kNoSeries, graphGpuColor(), nil,
                      localize(@"Menu_GPU"),
                      chartTitle(effective ? @"Menu_Effective" : @"Menu_Usage"),
                      chartTitle(@"Menu_Frequency"),
                      clock ? chartPercentWithClock(g_gpuFreqMaxMHz)
                            : kChartPercent,
                      nil);
        });
    g_delegate.aneSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          BOOL useBW = !g_aneWattsSeen && g_aneBWSeen;
          drawHistory(view, size, SeriesANE,
                      useBW ? SeriesANEBW : SeriesANEWatts, graphAneColor(),
                      nil, localize(@"Overlay_ANE"), chartTitle(@"Menu_Usage"),
                      useBW ? @"BW" : chartTitle(@"Menu_Power"),
                      useBW ? kChartPercentBandwidth : kChartPercentWatts, nil);
        });
    g_delegate.memSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          // Memory pressure is the third thing this graph tells, by the
          // colour of the usage line: green, yellow or red, as the bar in
          // the menu bar is.
          MactopChartExtras *extras = [[MactopChartExtras alloc] init];
          extras.pressureSeries = SeriesMemPressure;
          drawHistory(view, size, SeriesMem, SeriesMemBW, graphMemColor(), nil,
                      chartTitle(@"Menu_RAM"), chartTitle(@"Menu_Usage"),
                      chartTitle(@"Menu_DRAMBW"), kChartPercentBandwidth,
                      extras);
        });
    g_delegate.diskSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawHistory(view, size, SeriesDiskRead, SeriesDiskWrite,
                      graphInColor(), graphOutColor(),
                      chartTitle(@"Menu_DISK"),
                      chartTitle(@"Menu_Read"), chartTitle(@"Menu_Write"),
                      kChartThroughput, nil);
        });
    g_delegate.netSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawHistory(view, size, SeriesNetIn, SeriesNetOut,
                      graphInColor(), graphOutColor(),
                      chartTitle(@"Menu_NETWORK"),
                      [NSString stringWithFormat:@"↓ %@",
                                                 chartTitle(@"Menu_Download")],
                      [NSString stringWithFormat:@"↑ %@",
                                                 chartTitle(@"Menu_Upload")],
                      kChartThroughput, nil);
        });
    g_delegate.powerSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          // Total power is the line; what the CPU, the GPU, the memory -
          // with its controller, as in the row above - and the two
          // backlights, of the display and of the keyboard, take of it is
          // stacked under it, and the rest of the machine is the gap between
          // the stack and the line. The Neural Engine is left out: it takes
          // nothing most of the time and its layer was a name with no area.
          MactopChartExtras *extras = [[MactopChartExtras alloc] init];
          extras.stackSeries = @[
            @(SeriesPowerCPU), @(SeriesPowerGPU), @(SeriesPowerDRAM),
            @(SeriesPowerLED)
          ];
          extras.stackColors =
@[
            graphCpuColor(), graphGpuColor(), graphMemColor(), graphLedColor()
          ];
          extras.stackLegends = @[
            chartTitle(@"Menu_CPU"), chartTitle(@"Menu_GPU"),
            chartTitle(@"Overlay_Memory"), @"LED"
          ];
          // The total is ink: the colours are those of its parts.
          drawHistory(view, size, SeriesPowerTotal, kNoSeries, nil, nil,
                      chartTitle(@"Menu_POWER"),
                      chartTitle(@"Menu_Total"), nil, kChartWatts, extras);
        });
    g_delegate.loadSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          // How much work is queued and how much memory has gone to disk:
          // the two that tell a machine asked for more than it has.
          drawHistory(view, size, SeriesLoad, SeriesSwapUsed, graphCpuColor(),
                      graphMemColor(),
                      chartTitle(@"Menu_Load").localizedUppercaseString,
                      chartTitle(@"Menu_Load"), chartTitle(@"Menu_Swap"),
                      kChartLoadSwap, nil);
        });
    g_delegate.thermalSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawHistory(view, size, SeriesCPUTemp, SeriesFanRPM,
                      graphHeatColor(), graphFanColor(),
                      chartTitle(@"Menu_Thermal").localizedUppercaseString,
                      chartTitle(@"Menu_Temp"),
                      chartTitle(@"Menu_FANS").localizedCapitalizedString,
                      kChartCelsiusRPM, nil);
        });

    NSArray<NSArray<NSArray<MactopRow *> *> *> *defaultColumns = @[
      // What works and how hard: the processor, the graphics, the memory
      // and what of it went to disk.
      @[
        @[
          cpuHeader, g_delegate.cpuUsageItem,
          g_delegate.cpuEClusterItem, g_delegate.cpuPClusterItem,
          g_delegate.cpuSClusterItem
        ],
        @[
          gpuHeader, g_delegate.gpuUsageItem, g_delegate.gpuEffectiveItem,
          g_delegate.gpuTflopsItem
        ],
        @[
          memHeader, g_delegate.memUsageItem, g_delegate.memCompressedItem,
          g_delegate.memPressureItem, g_delegate.dramBwItem
        ],
        @[
          swapHeader, g_delegate.swapUsedItem, g_delegate.swapInItem,
          g_delegate.swapOutItem
        ]
      ],
      // The temperatures, and what goes in and out.
      @[
        @[
          g_delegate.thermalHeaderItem, g_delegate.tempCpuItem,
          g_delegate.tempEItem, g_delegate.tempPItem, g_delegate.tempSItem,
          g_delegate.tempGpuItem, g_delegate.tempSsdItem,
          g_delegate.tempDisplayItem
        ],
        @[
          diskHeader, g_delegate.diskItem, g_delegate.diskWriteItem,
          g_delegate.diskFreeItem
        ],
        @[
          netHeader, g_delegate.netItem, g_delegate.netOutItem,
          g_delegate.netLinkItem, g_delegate.rdmaItem
        ],
        // Over the last 1, 5 and 15 minutes, in one row.
        @[ loadHeader, g_delegate.cpuLoadItem ]
      ],
      // What the machine draws, and the fans that carry it away.
      @[
        @[
          // The parts first, System last among them as what is left over,
          // then, under a rule, their sum and what feeds it.
          powerHeader, g_delegate.powerCpuItem, g_delegate.powerGpuItem,
          g_delegate.powerAneItem, g_delegate.powerDramItem,
          g_delegate.powerChipRestItem, g_delegate.powerDisplayItem,
          g_delegate.powerDisplayOtherItem, g_delegate.powerKeyboardItem,
          g_delegate.powerSsdItem, g_delegate.powerWifiItem,
          g_delegate.powerFansItem,
          g_delegate.powerPackageItem, g_delegate.powerTotalItem,
          g_delegate.powerBatteryItem, g_delegate.powerAdapterItem
        ],
        @[
          g_delegate.fanHeaderItem, g_delegate.fan0Item, g_delegate.fan1Item,
          g_delegate.fan2Item, g_delegate.fan3Item
        ]
      ]
    ];
    g_panelSparks = @[
      g_delegate.gpuSparkItem, g_delegate.aneSparkItem,
      g_delegate.memSparkItem, g_delegate.thermalSparkItem,
      g_delegate.diskSparkItem, g_delegate.netSparkItem,
      g_delegate.powerSparkItem, g_delegate.loadSparkItem
    ];
    g_panelCpuSparks = @[
      g_delegate.cpuESparkItem, g_delegate.cpuPSparkItem,
      g_delegate.cpuSSparkItem
    ];
    // The names the config knows the sections and the graphs by, in the
    // order of the lists above.
    g_panelDefaultSections = @[
      @[ @"cpu", @"gpu", @"memory", @"swap" ],
      @[ @"thermal", @"disk", @"network", @"load" ], @[ @"power", @"fans" ]
    ];
    NSMutableDictionary *sectionsByName = [NSMutableDictionary dictionary];
    for (NSUInteger c = 0; c < g_panelDefaultSections.count; c++) {
      for (NSUInteger i = 0; i < g_panelDefaultSections[c].count; i++)
        sectionsByName[g_panelDefaultSections[c][i]] = defaultColumns[c][i];
    }
    g_panelSections = sectionsByName;
    NSArray<NSString *> *graphNames = @[
      @"gpu", @"ane", @"memory", @"thermal", @"disk", @"network", @"power",
      @"load"
    ];
    g_panelGraphs = [NSDictionary dictionaryWithObjects:g_panelSparks
                                                forKeys:graphNames];
    g_panelDefaultGraphs =
        [@[ kPanelCpuGraph ] arrayByAddingObjectsFromArray:graphNames];
    applyPanelLayout();

    MactopPanel *panel = [[MactopPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, 800, 600)
                  styleMask:NSWindowStyleMaskBorderless |
                            NSWindowStyleMaskNonactivatingPanel
                    backing:NSBackingStoreBuffered
                      defer:YES];
    panel.opaque = NO;
    panel.backgroundColor = [NSColor clearColor];
    panel.hasShadow = YES;
    panel.level = NSPopUpMenuWindowLevel;
    panel.floatingPanel = YES;
    panel.hidesOnDeactivate = NO;
    panel.releasedWhenClosed = NO;
    panel.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace |
                               NSWindowCollectionBehaviorTransient |
                               NSWindowCollectionBehaviorFullScreenAuxiliary;

    NSVisualEffectView *background =
        [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
    background.material = NSVisualEffectMaterialMenu;
    background.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    background.state = NSVisualEffectStateActive;
    background.wantsLayer = YES;
    background.layer.cornerRadius = 16;
    background.layer.masksToBounds = YES;
    background.layer.borderWidth = 1.0;
    background.layer.borderColor =
        [[NSColor colorWithWhite:1.0 alpha:0.12] CGColor];
    panel.contentView = background;

    g_panelBrand =
        [[MactopBrandingView alloc] initWithFrame:NSMakeRect(0, 0, 84, 24)];
    [background addSubview:g_panelBrand];
    [background addSubview:g_delegate.modelItem.view];
    g_panelUptime = [NSTextField labelWithString:@""];
    g_panelUptime.lineBreakMode = NSLineBreakByClipping;
    [background addSubview:g_panelUptime];
    g_panelSepTop = [[NSBox alloc] initWithFrame:NSZeroRect];
    g_panelSepTop.boxType = NSBoxSeparator;
    [background addSubview:g_panelSepTop];
    for (NSArray<NSArray<MactopRow *> *> *column in g_panelColumns) {
      for (NSArray<MactopRow *> *section in column) {
        for (MactopRow *item in section) {
          [background addSubview:item.view];
        }
      }
    }
    [background addSubview:g_panelHistoryHeader.view];
    [background addSubview:g_panelProcessHeader.view];
    [background addSubview:g_processView];
    for (MactopRow *item in g_panelCpuSparks) {
      [background addSubview:item.view];
    }
    for (MactopRow *item in g_panelSparks) {
      [background addSubview:item.view];
    }
    g_panelSepBottom = [[NSBox alloc] initWithFrame:NSZeroRect];
    g_panelSepBottom.boxType = NSBoxSeparator;
    [background addSubview:g_panelSepBottom];

    g_panelActions = [NSMutableArray array];
    NSArray *actions = @[
      @[ localize(@"Menu_Settings"), @"⌘,", @"gearshape", @NO, @"openSettings:" ],
      @[ localize(@"Menu_OpenGitHub"), @"", @"arrow.up.right.square", @NO, @"openGitHub:" ],
      @[ localize(@"Menu_OpenTUI"), @"⌘T", @"terminal", @NO, @"openTUI:" ],
      @[ localize(@"Menu_Quit"), @"⌘Q", @"power", @YES, @"quitApp:" ]
    ];
    for (NSArray *spec in actions) {
      MactopActionView *action =
          [[MactopActionView alloc] initWithTitle:spec[0]
                                         shortcut:spec[1]
                                           symbol:spec[2]
                                      destructive:[spec[3] boolValue]
                                           action:NSSelectorFromString(spec[4])];
      [g_panelActions addObject:action];
      [background addSubview:action];
    }

    g_arrangeView = [[MactopArrangeView alloc] initWithFrame:NSZeroRect];
    g_arrangeView.hidden = YES;
    [background addSubview:g_arrangeView];

    g_panel = panel;
    [[NSNotificationCenter defaultCenter]
        addObserverForName:NSWindowDidResignKeyNotification
                    object:panel
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                  closePanel();
                }];
    layoutPanel();

    g_delegate.statusItem.button.action = @selector(statusBarClicked:);
    g_delegate.statusItem.button.target = g_delegate;
    [g_delegate.statusItem.button
        sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
  }
}

int startMenuBarInBackground(void) {
  @autoreleasepool {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    g_delegate = [[MactopMenuBarDelegate alloc] init];
    [NSApp setDelegate:g_delegate];
    buildMenu();
    [NSApp finishLaunching];
    return 0;
  }
}
int initMenuBar(void) {
  @autoreleasepool {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    g_delegate = [[MactopMenuBarDelegate alloc] init];
    [NSApp setDelegate:g_delegate];
    buildMenu();
    return 0;
  }
}
void updateMenuBarMetrics(menubar_metrics_t *m) {
  @autoreleasepool {
    if (g_delegate == nil || m == NULL)
      return;
    menubar_metrics_t copy = *m;
    NSValue *val = [NSValue valueWithBytes:&copy
                                  objCType:@encode(menubar_metrics_t)];
    dispatch_async(dispatch_get_main_queue(), ^{
      // The inner pool is optional now but kept for safety/consistency if more is added later.
      @autoreleasepool {
        [g_delegate performMetricUpdate:val];
      }
    });
  }
}
void pumpMenuBarEvents(void) {
  @autoreleasepool {
    NSEvent *event;
    while ((event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                       untilDate:nil
                                          inMode:NSDefaultRunLoopMode
                                         dequeue:YES])) {
      [NSApp sendEvent:event];
    }
  }
}
void runMenuBarLoop(void) { [NSApp run]; }
void cleanupMenuBar(void) {
  if (g_delegate != nil) {
    if (g_delegate.statusItem != nil) {
      [[NSStatusBar systemStatusBar] removeStatusItem:g_delegate.statusItem];
      g_delegate.statusItem = nil;
    }
    g_delegate = nil;
  }
}

// ---- Status item rendering ----

// Whether the engine is working. Its power says so directly. The other
// signal there is, a raised performance floor on its link, is held for
// seconds after a job of a few milliseconds: a Quick Look preview that cost
// 20 mJ kept it up for five. So the floor only counts until this run has
// seen the engine draw power at all, which is when it is known that power
// is reported on this machine.


// A cluster's row: its clock and its effective usage. Effective usage is
// given per cluster only. Averaged over the whole chip it counts a core of
// one kind the same as a core of another, and when it is low only these
// rows say which cluster is idling or running slow. Plain usage was shown
// here too, but "4608 MHz \u00B7 100.0/100.0%" does not fit the column, and
// of the two it is the effective figure that the clock beside it explains.
static NSString *clusterRowValue(int freqMHz, double effective) {
  return [NSString
      stringWithFormat:@"%d MHz \u00B7 %.1f%%", freqMHz, effective];
}

// Power for a row of the panel. Below a watt it is given in milliwatts:
// the Neural Engine and an idle GPU spend most of their time there, and
// "0.02 W" for a second is easy to take for nothing.
static NSString *panelWatts(double watts) {
  if (watts < 0.9995)
    return [NSString stringWithFormat:@"%.0f mW", MAX(0.0, watts) * 1000.0];
  return [NSString stringWithFormat:@"%.2f W", watts];
}

// A volume's size as Finder gives it: decimal units, terabytes from a
// thousand gigabytes up.
static NSString *panelDiskSize(double gb) {
  if (gb >= 999.5)
    return [NSString stringWithFormat:@"%.2f TB", gb / 1000.0];
  return [NSString stringWithFormat:@"%.0f GB", gb];
}

// "macOS 27.2" for the panel's header, read once: it cannot change while the
// worker runs.
static NSString *panelSystemVersion(void) {
  static NSString *text;
  if (!text) {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    text = v.patchVersion > 0
               ? [NSString stringWithFormat:@"macOS %ld.%ld.%ld",
                                            (long)v.majorVersion,
                                            (long)v.minorVersion,
                                            (long)v.patchVersion]
               : [NSString stringWithFormat:@"macOS %ld.%ld",
                                            (long)v.majorVersion,
                                            (long)v.minorVersion];
  }
  return text;
}

// "Fans:" for the power row, from the section title the catalog has.
static NSString *panelFansLabel(void) {
  return [[localize(@"Menu_FANS").localizedCapitalizedString
      stringByAppendingString:@":"] copy];
}

// "Display Other:", from the two words the temperature groups already have
// in every language.
static NSString *panelDisplayOtherLabel(void) {
  return [NSString stringWithFormat:@"%@ %@:", localize(@"TempCategory_Display"),
                                    localize(@"TempCategory_Other")];
}

// The figures of the panel's POWER rows.
typedef struct {
  double total, cpu, gpu, ane, dram;
  // What the chip spends beyond the four parts above; below zero when the
  // chip's own counter is not known and the row is left out.
  double chipRest;
  // Outside the chip: the backlight of the built-in display, that of the
  // keyboard, and the SSD; each 0 when there is none to read.
  double display, keyboard, ssd;
  // What the lit display draws beyond its backlight, an estimate.
  double displayOther;
  // The Wi-Fi radio, an estimate from the time it is out of power save.
  double wifi;
  // The fans, estimated from their speed; 0 while they are still.
  double fans;
  // What the machine spends outside the chip and the three above: radios,
  // sound, ports, conversion losses. Without the chip's counter, everything
  // unnamed.
  double machineRest;
  BOOL averaged;
} panel_power_t;

// On battery the rows are means over this many seconds. The battery's own
// reading, shown a few rows down, is averaged by its controller over about
// that long, and a Total that jumps every second beside it reads as a
// disagreement of several watts that is not there.
static const double kPanelPowerWindow = 10.0;
#define kPanelPowerSamples 64
#define kPanelPowerFields 12

static panel_power_t panelPowerRows(const menubar_metrics_t *m) {
  // total, cpu, gpu, ane, dram, chip, display, keyboard, ssd, fans,
  // display other, wifi
  static double ring[kPanelPowerSamples][kPanelPowerFields];
  static double ringAt[kPanelPowerSamples];
  static int ringNext = 0, ringCount = 0;
  double now = [NSDate timeIntervalSinceReferenceDate];
  double sample[kPanelPowerFields] = {
      m->total_watts, m->cpu_watts,  m->gpu_watts,    m->ane_watts,
      m->dram_watts,  m->chip_watts, m->display_watts, m->keyboard_watts,
      m->ssd_watts,   m->fan_watts,  m->display_other_watts,
      m->wifi_watts};
  memcpy(ring[ringNext], sample, sizeof(sample));
  ringAt[ringNext] = now;
  ringNext = (ringNext + 1) % kPanelPowerSamples;
  if (ringCount < kPanelPowerSamples)
    ringCount++;

  double v[kPanelPowerFields];
  memcpy(v, sample, sizeof(v));
  BOOL averaged = m->on_battery != 0;
  if (averaged) {
    double sum[kPanelPowerFields] = {0};
    int n = 0;
    for (int i = 0; i < ringCount; i++) {
      if (now - ringAt[i] > kPanelPowerWindow)
        continue;
      for (int k = 0; k < kPanelPowerFields; k++)
        sum[k] += ring[i][k];
      n++;
    }
    for (int k = 0; k < kPanelPowerFields && n > 0; k++)
      v[k] = sum[k] / n;
  }

  panel_power_t p = {v[0], v[1], v[2], v[3], v[4], -1,
                     0,    0,    0,    0,    0,    0,
                     0,    averaged};
  double named = p.cpu + p.gpu + p.ane + p.dram;
  double chip = v[5];
  double outside = p.total - named;
  if (chip > 0) {
    p.chipRest = MAX(0.0, chip - named);
    outside = p.total - MAX(chip, named);
  }
  // The named parts outside the chip are taken out of what is left there,
  // and never more than is there: they are read a moment apart from it.
  outside = MAX(0.0, outside);
  p.display = MIN(MAX(0.0, v[6]), outside);
  outside -= p.display;
  p.keyboard = MIN(MAX(0.0, v[7]), outside);
  outside -= p.keyboard;
  p.ssd = MIN(MAX(0.0, v[8]), outside);
  outside -= p.ssd;
  p.fans = MIN(MAX(0.0, v[9]), outside);
  outside -= p.fans;
  p.displayOther = MIN(MAX(0.0, v[10]), outside);
  outside -= p.displayOther;
  p.wifi = MIN(MAX(0.0, v[11]), outside);
  p.machineRest = outside - p.wifi;
  return p;
}

static int fastestFanRpm(const menubar_metrics_t *m, int limit) {
  int fastest = 0;
  for (int i = 0; i < m->fan_count && i < limit && i < 4; i++)
    fastest = MAX(fastest, m->fan_rpm[i]);
  return fastest;
}

static void renderStatusImage(void) {
  if (!g_haveStatusMetrics || !g_delegate.statusItem)
    return;
  const menubar_metrics_t *m = &g_statusMetrics;
  g_statusPressureLevel = m->mem_pressure_level;
  g_statusBarIsDark = NO;
  if (@available(macOS 10.14, *)) {
    NSAppearanceName match =
        [g_delegate.statusItem.button.effectiveAppearance
            bestMatchFromAppearancesWithNames:@[
              NSAppearanceNameAqua, NSAppearanceNameDarkAqua
            ]];
    g_statusBarIsDark = [match isEqualToString:NSAppearanceNameDarkAqua];
  }
  // What the bars and percentages show for CPU and GPU: plain usage, or
  // usage scaled by current/top frequency when the option is on.
  BOOL effective = g_config.show_effective != 0;
  double memPct = 0;
  if (m->mem_total_bytes > 0)
    memPct = (double)m->mem_used_bytes / (double)m->mem_total_bytes * 100.0;
  g_delegate.statusItem.button.image = drawStatusBarImage(
      effective ? m->cpu_effective_percent : m->cpu_percent,
      effective ? m->gpu_effective_percent : m->gpu_percent, m->ane_percent,
      memPct, m->total_watts,
      effective ? m->core_effective_percent : m->core_percent, m->core_count,
      m->cpu_temp, m->fan_rpm, m->fan_count, effective ? m->cpu_percent : -1,
      effective ? m->gpu_percent : -1, effective ? m->core_percent : NULL);
}

// The fan symbol turns while a fan shown in the status item is running,
// faster the faster it runs. Replacing the status item's image costs about
// 13 ms each time, most of it outside this code, so animating by redrawing
// took an eighth of a core at eight frames a second. Instead the symbol is
// the content of a layer laid over the room the image leaves for it, and
// Core Animation turns that layer: the window server does the work and this
// process does none between samples.
static NSView *g_fanOverlay = nil;
static CALayer *g_fanLayer = nil;
static NSString *g_fanLayerKey = nil;
static NSString *const kFanSpinKey = @"spin";

static void updateFanOverlay(void);
static void installAppearanceWatch(void);

// The view the fan layer sits in. The menu bar retints a template image the
// moment its appearance changes, between desktops with a light and a dark
// wallpaper for one, but knows nothing of the layer: left to the next
// sample, the fan stayed in the old colour for up to a second beside icons
// that had already turned. So the view redraws it as the change arrives.
@interface MactopFanOverlayView : NSView
@end
@implementation MactopFanOverlayView
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  updateFanOverlay();
}
@end

// The same for the image itself. While the memory bar is shown the image is
// not a template - the bar has a colour - so the menu bar does not retint
// it: its black or white is drawn in. A view of no size in the button hears
// of the change as the fan's does, and the image is drawn again at once.
@interface MactopAppearanceWatchView : NSView
@end
@implementation MactopAppearanceWatchView
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  renderStatusImage();
  updateFanOverlay();
}
@end
static void installAppearanceWatch(void) {
  static MactopAppearanceWatchView *watch = nil;
  NSStatusBarButton *button = g_delegate.statusItem.button;
  if (watch || !button)
    return;
  watch = [[MactopAppearanceWatchView alloc] initWithFrame:NSZeroRect];
  [button addSubview:watch];
}

// The fan symbol as layer contents. A template status item is tinted by the
// menu bar, which a layer over it is not, so the symbol is drawn in the
// colour the menu bar's appearance gives its text.
static NSImage *fanSymbolImage(CGFloat side, NSStatusBarButton *button) {
  NSImage *symbol = statusSymbol(@"fanblades.fill", side - 1);
  if (!symbol)
    return nil;
  BOOL dark = NO;
  if (@available(macOS 10.14, *)) {
    NSAppearanceName match = [button.effectiveAppearance
        bestMatchFromAppearancesWithNames:@[
          NSAppearanceNameAqua, NSAppearanceNameDarkAqua
        ]];
    dark = [match isEqualToString:NSAppearanceNameDarkAqua];
  }
  NSSize fit = statusSymbolFit(symbol, NSMakeSize(side, side));
  NSRect dest = NSMakeRect((side - fit.width) / 2.0, (side - fit.height) / 2.0,
                           fit.width, fit.height);
  BOOL tint = useSystemColors();
  return [NSImage imageWithSize:NSMakeSize(side, side)
                        flipped:NO
                 drawingHandler:^BOOL(NSRect rect) {
                   [symbol drawInRect:dest];
                   if (tint) {
                     [(dark ? [NSColor whiteColor] : [NSColor blackColor]) set];
                     NSRectFillUsingOperation(rect,
                                              NSCompositingOperationSourceIn);
                   }
                   return YES;
                 }];
}

// Lays the fan layer over its room in the status item and sets it turning
// at the speed the fans call for. Called with every sample.
static void updateFanOverlay(void) {
  NSStatusBarButton *button = g_delegate.statusItem.button;
  if (!button || !button.image || NSIsEmptyRect(g_fanSymbolRect) ||
      !g_haveStatusMetrics) {
    g_fanOverlay.hidden = YES;
    return;
  }
  if (!g_fanOverlay) {
    g_fanOverlay = [[MactopFanOverlayView alloc] initWithFrame:NSZeroRect];
    // A layer-hosting view: the layer is set before wantsLayer, so AppKit
    // leaves the geometry of what is in it alone.
    g_fanOverlay.layer = [CALayer layer];
    g_fanOverlay.wantsLayer = YES;
    g_fanLayer = [CALayer layer];
    g_fanLayer.anchorPoint = CGPointMake(0.5, 0.5);
    g_fanLayer.contentsGravity = kCAGravityResizeAspect;
    [g_fanOverlay.layer addSublayer:g_fanLayer];
    [button addSubview:g_fanOverlay];
  }
  g_fanOverlay.hidden = NO;

  NSRect imageRect = [button.cell imageRectForBounds:button.bounds];
  NSRect slot = g_fanSymbolRect;
  CGFloat y = button.isFlipped ? NSMaxY(imageRect) - NSMaxY(slot)
                               : NSMinY(imageRect) + NSMinY(slot);
  NSRect frame = NSMakeRect(NSMinX(imageRect) + NSMinX(slot), y,
                            slot.size.width, slot.size.height);
  if (!NSEqualRects(g_fanOverlay.frame, frame))
    g_fanOverlay.frame = frame;

  CGFloat scale = button.window.backingScaleFactor > 0
                      ? button.window.backingScaleFactor
                      : 2.0;
  NSString *key = [NSString
      stringWithFormat:@"%.1f|%.1f|%d|%@|%@", slot.size.width, scale,
                       useSystemColors(), button.effectiveAppearance.name,
                       statusTextColor()];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  g_fanLayer.bounds = CGRectMake(0, 0, slot.size.width, slot.size.height);
  g_fanLayer.position =
      CGPointMake(slot.size.width / 2.0, slot.size.height / 2.0);
  if (![key isEqualToString:g_fanLayerKey]) {
    NSImage *symbol = fanSymbolImage(slot.size.width, button);
    g_fanLayer.contentsScale = scale;
    g_fanLayer.contents = [symbol layerContentsForContentsScale:scale];
    g_fanLayerKey = key;
  }
  [CATransaction commit];

  int rpm = fastestFanRpm(&g_statusMetrics, 2);
  if (rpm <= 0) {
    // Stopped fans leave the symbol upright.
    [g_fanLayer removeAnimationForKey:kFanSpinKey];
    g_fanLayer.speed = 1;
    g_fanLayer.timeOffset = 0;
    g_fanLayer.beginTime = 0;
    return;
  }
  if (![g_fanLayer animationForKey:kFanSpinKey]) {
    // One turn a second at speed 1; the layer's speed scales it.
    CABasicAnimation *spin =
        [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    spin.fromValue = @0;
    spin.toValue = @(-2 * M_PI);
    spin.duration = 1.0;
    spin.repeatCount = HUGE_VALF;
    spin.removedOnCompletion = NO;
    [g_fanLayer addAnimation:spin forKey:kFanSpinKey];
  }
  // A fifth of a turn to a full turn a second across the range of a fan.
  // The speed is changed where the layer's clock stands, so the symbol
  // carries on from the angle it is at instead of jumping.
  float speed = (float)MAX(0.2, MIN(1.0, rpm / 6000.0));
  if (fabsf(g_fanLayer.speed - speed) > 0.02f) {
    CFTimeInterval now = CACurrentMediaTime();
    g_fanLayer.timeOffset = [g_fanLayer convertTime:now fromLayer:nil];
    g_fanLayer.beginTime = now;
    g_fanLayer.speed = speed;
  }
}

@implementation MactopMenuBarDelegate
- (void)quitApp:(id)sender {
  [NSApp terminate:nil];
}
- (void)openTUI:(id)sender {
  NSString *processPath =
      [[NSProcessInfo processInfo] arguments].firstObject ?: @"mactop";
  NSString *script =
      [NSString stringWithFormat:@"tell application \"Terminal\"\n  activate\n "
                                 @" do script \"%@\"\nend tell",
                                 processPath];
  NSAppleScript *appleScript = [[NSAppleScript alloc] initWithSource:script];
  [appleScript executeAndReturnError:nil];
}
- (void)openGitHub:(id)sender {
  [[NSWorkspace sharedWorkspace]
      openURL:[NSURL URLWithString:@"https://github.com/metaspartan/mactop"]];
}
- (void)showHistoryTab:(id)sender {
  selectPanelTab(PanelTabHistory);
}
- (void)showProcessTab:(id)sender {
  selectPanelTab(PanelTabProcesses);
}
- (void)openSettings:(id)sender {
  if (g_settingsWindow == nil) {
    g_settingsWindow = [[SettingsWindowController alloc] init];
  }
  [g_settingsWindow showWindow:sender];
}
- (void)statusBarClicked:(id)sender {
  if (g_panel.visible) {
    closePanel();
    return;
  }
  // The click that dismissed the panel must not reopen it
  if ([NSDate timeIntervalSinceReferenceDate] - g_panelClosedAt < 0.25)
    return;
  showPanel();
}
- (void)performMetricUpdate:(NSValue *)val {
  menubar_metrics_t metrics;
  [val getValue:&metrics];
  [self doUpdate:&metrics];
}
- (void)doUpdate:(menubar_metrics_t *)mptr {
  @autoreleasepool {
    menubar_metrics_t metrics = *mptr;
    // The history keeps both plain and effective usage for CPU and GPU, so
    // switching the option redraws the whole graph in the other figure
    // instead of leaving it half one, half the other.
    double memPct = 0;
    if (metrics.mem_total_bytes > 0) {
      memPct = (double)metrics.mem_used_bytes /
               (double)metrics.mem_total_bytes * 100.0;
    }
    double sample[SeriesCount];
    double clusterActive[ClusterCount] = {metrics.ecluster_active,
                                          metrics.pcluster_active,
                                          metrics.scluster_active};
    int clusterFreq[ClusterCount] = {metrics.ecluster_freq_mhz,
                                     metrics.pcluster_freq_mhz,
                                     metrics.scluster_freq_mhz};
    int clusterMax[ClusterCount] = {metrics.ecluster_max_mhz,
                                    metrics.pcluster_max_mhz,
                                    metrics.scluster_max_mhz};
    // What the chip reports per cluster is the share of time the cluster was
    // awake, which is the share of time any one of its cores was: a single
    // thread wandering over twelve cores reads 80% while the cores average
    // 8%. Next to overall usage, which is the average over all cores, that
    // looked like a contradiction. A cluster's usage is therefore the average
    // of its own cores, so the clusters add up to the overall figure. Cores
    // are listed efficiency, performance, super; without a core count that
    // matches, the reported figure is kept.
    int clusterCores[ClusterCount] = {metrics.e_core_count,
                                      metrics.p_core_count,
                                      metrics.s_core_count};
    double clusterEffective[ClusterCount] = {0, 0, 0};
    BOOL perCore = metrics.core_count > 0 && metrics.core_count <= 64 &&
                   clusterCores[0] + clusterCores[1] + clusterCores[2] ==
                       metrics.core_count;
    for (int c = 0, first = 0; perCore && c < ClusterCount;
         first += clusterCores[c], c++) {
      double plain = 0, effective = 0;
      for (int i = first; i < first + clusterCores[c]; i++) {
        plain += metrics.core_percent[i];
        effective += metrics.core_effective_percent[i];
      }
      clusterActive[c] = clusterCores[c] > 0 ? plain / clusterCores[c] : 0;
      clusterEffective[c] =
          clusterCores[c] > 0 ? effective / clusterCores[c] : 0;
    }
    for (int c = 0; c < ClusterCount; c++) {
      // An unknown clock leaves usage as it is, as it does for the totals.
      double ratio = 1;
      if (clusterFreq[c] > 0 && clusterMax[c] > 0)
        ratio = MIN(1.0, (double)clusterFreq[c] / clusterMax[c]);
      sample[SeriesClusterPlain + c] = clusterActive[c];
      if (!perCore)
        clusterEffective[c] = clusterActive[c] * ratio;
      sample[SeriesClusterEffective + c] = clusterEffective[c];
      sample[SeriesClusterFreq + c] = clusterFreq[c];
      g_clusterMaxMHz[c] = clusterMax[c];
    }
    sample[SeriesGPU] = metrics.gpu_effective_percent;
    sample[SeriesGPUPlain] = metrics.gpu_percent;
    sample[SeriesGPUFreq] = metrics.gpu_freq_mhz;
    g_gpuFreqMaxMHz = metrics.gpu_freq_max_mhz;
    if (metrics.ane_watts > 0)
      g_aneWattsSeen = YES;
    if (metrics.ane_bw_combined_gbs > 0)
      g_aneBWSeen = YES;
    sample[SeriesANE] = MIN(100.0, MAX(0.0, metrics.ane_percent));
    sample[SeriesANEWatts] = MAX(0.0, metrics.ane_watts);
    sample[SeriesANEBW] = MAX(0.0, metrics.ane_bw_combined_gbs);
    sample[SeriesMem] = memPct;
    sample[SeriesMemPressure] = metrics.mem_pressure_level;
    sample[SeriesMemBW] = metrics.dram_bw_combined_gbs;
    sample[SeriesLoad] = metrics.load_avg[0];
    sample[SeriesSwapUsed] = (double)metrics.swap_used_bytes / kGigabyte;
    sample[SeriesNetIn] = metrics.net_in_bytes_per_sec;
    sample[SeriesNetOut] = metrics.net_out_bytes_per_sec;
    sample[SeriesDiskRead] = metrics.disk_read_kb_per_sec * 1024.0;
    sample[SeriesDiskWrite] = metrics.disk_write_kb_per_sec * 1024.0;
    sample[SeriesPowerTotal] = metrics.total_watts;
    sample[SeriesPowerCPU] = metrics.cpu_watts;
    sample[SeriesPowerGPU] = metrics.gpu_watts;
    sample[SeriesPowerDRAM] = metrics.dram_watts;
    sample[SeriesPowerLED] = metrics.display_watts + metrics.keyboard_watts;
    sample[SeriesCPUTemp] = metrics.cpu_temp;
    sample[SeriesFanRPM] = fastestFanRpm(&metrics, 4);
    historyPush(sample);

    g_coreClusters[0] = metrics.e_core_count;
    g_coreClusters[1] = metrics.p_core_count;
    g_coreClusters[2] = metrics.s_core_count;
    g_statusMetrics = metrics;
    g_haveStatusMetrics = YES;
    installAppearanceWatch();
    renderStatusImage();
    updateFanOverlay();

    // Clear title as it is now drawn in image
    self.statusItem.button.title = @"";

    // Update menu views...
    MactopLabelView *mv = (MactopLabelView *)self.modelItem.view;
    // Build dynamic core summary — only show core types with non-zero counts
    NSMutableString *coreStr = [NSMutableString string];
    if (metrics.e_core_count > 0) {
      [coreStr appendFormat:@"%dE + ", metrics.e_core_count];
    }
    [coreStr appendFormat:@"%dP", metrics.p_core_count];
    if (metrics.s_core_count > 0) {
      [coreStr appendFormat:@" + %dS", metrics.s_core_count];
    }
    [coreStr appendFormat:@" + %dGPU", metrics.gpu_core_count];
    mv.label.stringValue = [NSString
        stringWithFormat:@"%s  (%@) \u00B7 %@", metrics.model_name, coreStr,
                         panelSystemVersion()];
    g_panelUptime.attributedStringValue =
        panelUptimeText(systemUptimeSeconds());

    MactopMetricView *v = (MactopMetricView *)self.cpuUsageItem.view;
    [v setTwoToneLabel:localize(@"Menu_Usage")
                 value:[NSString
                           stringWithFormat:@"%.1f%%", metrics.cpu_percent]];
    // E-Cluster: hide when e_core_count is 0 (M5+ has no E-cores)
    if (metrics.e_core_count > 0) {
      self.cpuEClusterItem.hidden = NO;
      v = (MactopMetricView *)self.cpuEClusterItem.view;
      [v setTwoToneLabel:localize(@"Menu_ECluster")
                   value:clusterRowValue(metrics.ecluster_freq_mhz,
                                       clusterEffective[0])];
    } else {
      self.cpuEClusterItem.hidden = YES;
    }
    v = (MactopMetricView *)self.cpuPClusterItem.view;
    [v setTwoToneLabel:localize(@"Menu_PCluster")
                 value:clusterRowValue(metrics.pcluster_freq_mhz,
                                       clusterEffective[1])];

    // S-Cluster: only show when data is present (M5+)
    if (metrics.scluster_freq_mhz > 0 || metrics.scluster_active > 0) {
      self.cpuSClusterItem.hidden = NO;
      v = (MactopMetricView *)self.cpuSClusterItem.view;
      [v setTwoToneLabel:localize(@"Menu_SCluster")
                   value:clusterRowValue(metrics.scluster_freq_mhz,
                                       clusterEffective[2])];
    }

    // Temperatures: the thermal state in the section's header, the CPU and
    // GPU figures the status item also uses, and under them the parts whose
    // sensors could be told apart, as mean/highest.
    MactopLabelView *thermalHeader =
        (MactopLabelView *)self.thermalHeaderItem.view;
    thermalHeader.label.stringValue = [NSString
        stringWithFormat:@"%@ \u00B7 %s",
                         chartTitle(@"Menu_Thermal").localizedUppercaseString,
                         metrics.thermal_state];
    v = (MactopMetricView *)self.tempCpuItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Menu_CPU")]
                 value:[NSString stringWithFormat:@"%.1f°C", metrics.cpu_temp]];
    v = (MactopMetricView *)self.tempGpuItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Menu_GPU")]
                 value:[NSString stringWithFormat:@"%.1f°C", metrics.gpu_temp]];
    NSDictionary<NSString *, NSArray *> *tempRows = @{
      @"e" : @[ self.tempEItem, localize(@"Menu_ECluster") ],
      @"p" : @[ self.tempPItem, localize(@"Menu_PCluster") ],
      @"s" : @[ self.tempSItem, localize(@"Menu_SCluster") ],
      @"ssd" : @[ self.tempSsdItem, @"SSD:" ],
      @"display" : @[
        self.tempDisplayItem,
        [NSString stringWithFormat:@"%@:", localize(@"TempCategory_Display")]
      ]
    };
    for (NSString *groupID in tempRows)
      ((MactopRow *)tempRows[groupID][0]).hidden = YES;
    for (int i = 0; i < metrics.temp_group_count && i < 6; i++) {
      NSArray *row =
          tempRows[[NSString stringWithUTF8String:metrics.temp_group_id[i]]];
      if (!row)
        continue;
      MactopRow *item = row[0];
      item.hidden = NO;
      [(MactopMetricView *)item.view
          setTwoToneLabel:row[1]
                    value:[NSString
                              stringWithFormat:@"%.1f/%.1f°C",
                                               metrics.temp_group_avg[i],
                                               metrics.temp_group_max[i]]];
    }

    v = (MactopMetricView *)self.gpuUsageItem.view;
    [v setTwoToneLabel:localize(@"Menu_Usage")
                 value:[NSString stringWithFormat:@"%.1f%% (%d MHz)",
                                                  metrics.gpu_percent,
                                                  metrics.gpu_freq_mhz]];
    v = (MactopMetricView *)self.gpuEffectiveItem.view;
    [v setTwoToneLabel:localize(@"Menu_Effective")
                 value:[NSString stringWithFormat:@"%.1f%%",
                                                  metrics.gpu_effective_percent]];
    // tflops_fp32 is the figure at the top GPU clock, so it has to be scaled by
    // effective usage (busy share x current/top frequency). Plain usage would
    // report 30% busy at an idle clock the same as 30% busy at full clock.
    double activeTF =
        (metrics.gpu_effective_percent / 100.0) * metrics.tflops_fp32;
    v = (MactopMetricView *)self.gpuTflopsItem.view;
    [v setTwoToneLabel:localize(@"Menu_TFLOPs")
                 value:[NSString stringWithFormat:@"%.2f / %.2f FP32", activeTF,
                                                  metrics.tflops_fp32]];

    double memUsedGB =
        (double)metrics.mem_used_bytes / (1024.0 * 1024.0 * 1024.0);
    double memTotalGB =
        (double)metrics.mem_total_bytes / (1024.0 * 1024.0 * 1024.0);
    v = (MactopMetricView *)self.memUsageItem.view;
    [v setTwoToneLabel:localize(@"Menu_RAM")
                 value:[NSString stringWithFormat:@"%.1f / %.0f GB (%.1f%%)",
                                                  memUsedGB, memTotalGB,
                                                  memPct]];
    // What the compressor holds: its size before compression, then after.
    v = (MactopMetricView *)self.memCompressedItem.view;
    [v setTwoToneLabel:localize(@"Menu_Compressed")
                 value:[NSString
                           stringWithFormat:@"%.1f \u2192 %.1f GB",
                                            (double)metrics
                                                    .mem_uncompressed_bytes /
                                                kGigabyte,
                                            (double)metrics
                                                    .mem_compressed_bytes /
                                                kGigabyte]];
    v = (MactopMetricView *)self.swapUsedItem.view;
    [v setTwoToneLabel:localize(@"Menu_Used")
                 value:[NSString
                           stringWithFormat:@"%.1f / %.1f GB",
                                            (double)metrics.swap_used_bytes /
                                                kGigabyte,
                                            (double)metrics.swap_total_bytes /
                                                kGigabyte]];
    // The kernel counts what went to and from swap since boot; the rows show
    // the rate between this sample and the one before it.
    static uint64_t swapInBefore = 0, swapOutBefore = 0;
    static double swapTimeBefore = 0;
    double swapNow = historyNow();
    double swapSpan = swapNow - swapTimeBefore;
    double swapInRate = 0, swapOutRate = 0;
    if (swapTimeBefore > 0 && swapSpan > 0) {
      if (metrics.swap_in_bytes >= swapInBefore)
        swapInRate = (double)(metrics.swap_in_bytes - swapInBefore) / swapSpan;
      if (metrics.swap_out_bytes >= swapOutBefore)
        swapOutRate =
            (double)(metrics.swap_out_bytes - swapOutBefore) / swapSpan;
    }
    swapInBefore = metrics.swap_in_bytes;
    swapOutBefore = metrics.swap_out_bytes;
    swapTimeBefore = swapNow;
    v = (MactopMetricView *)self.swapInItem.view;
    [v setTwoToneLabel:localize(@"Menu_SwapIn")
                 value:formatThroughput(swapInRate)];
    v = (MactopMetricView *)self.swapOutItem.view;
    [v setTwoToneLabel:localize(@"Menu_SwapOut")
                 value:formatThroughput(swapOutRate)];
    v = (MactopMetricView *)self.cpuLoadItem.view;
    [v setTwoToneLabel:localize(@"Menu_Load")
                 value:[NSString stringWithFormat:@"%.2f  %.2f  %.2f",
                                                  metrics.load_avg[0],
                                                  metrics.load_avg[1],
                                                  metrics.load_avg[2]]];
    // The state is the kernel's word; the percentage is how much of memory is
    // not free for the taking, which is what Activity Monitor's graph follows.
    NSString *pressureState =
        [NSString stringWithUTF8String:metrics.mem_pressure_state] ?: @"";
    v = (MactopMetricView *)self.memPressureItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Info_MemoryPressure")]
                 value:pressureState.length > 0
                           ? [NSString
                                 stringWithFormat:@"%@ \u00B7 %.0f%%",
                                                  pressureState,
                                                  metrics.mem_pressure_percent]
                           : [NSString
                                 stringWithFormat:@"%.0f%%",
                                                  metrics.mem_pressure_percent]];
    v = (MactopMetricView *)self.dramBwItem.view;
    [v setTwoToneLabel:localize(@"Menu_DRAMBW")
                 value:[NSString
                           stringWithFormat:@"%.1f GB/s",
                                            metrics.dram_bw_combined_gbs]];

    // One direction per row: two rates of changing width in one right-aligned
    // value made each push the other around on every update.
    v = (MactopMetricView *)self.netItem.view;
    [v setTwoToneLabel:netDownLabel()
                 value:formatThroughput(metrics.net_in_bytes_per_sec)];
    v = (MactopMetricView *)self.netOutItem.view;
    [v setTwoToneLabel:netUpLabel()
                 value:formatThroughput(metrics.net_out_bytes_per_sec)];
    // Which link carries the traffic, and how fast it is negotiated.
    self.netLinkItem.hidden = metrics.net_link_kind == 0;
    if (metrics.net_link_kind != 0) {
      v = (MactopMetricView *)self.netLinkItem.view;
      [v setTwoToneLabel:[NSString
                             stringWithFormat:@"%@:",
                                              localize(metrics.net_link_kind == 1
                                                           ? @"Info_Ethernet"
                                                           : @"Info_WiFi")]
                   value:[NSString stringWithUTF8String:metrics.net_link_text]
                             ?: @""];
    }
    v = (MactopMetricView *)self.rdmaItem.view;
    [v setTwoToneLabel:localize(@"Menu_RDMA")
                 value:[NSString stringWithUTF8String:metrics.rdma_status]];

    v = (MactopMetricView *)self.diskItem.view;
    [v setTwoToneLabel:localize(@"Menu_Read")
                 value:formatThroughput(metrics.disk_read_kb_per_sec * 1024.0)];
    v = (MactopMetricView *)self.diskWriteItem.view;
    [v setTwoToneLabel:localize(@"Menu_Write")
                 value:formatThroughput(metrics.disk_write_kb_per_sec *
                                        1024.0)];

    self.diskFreeItem.hidden = metrics.disk_total_gb <= 0;
    if (metrics.disk_total_gb > 0) {
      v = (MactopMetricView *)self.diskFreeItem.view;
      [v setTwoToneLabel:localize(@"Menu_Free")
                   value:[NSString
                             stringWithFormat:@"%@ / %@",
                                              panelDiskSize(metrics.disk_free_gb),
                                              panelDiskSize(
                                                  metrics.disk_total_gb)]];
    }

    // The rows of the section add up to Total: the four parts that have a
    // counter, what else the chip spends, and what the rest of the machine
    // does. On battery they are means over the last seconds; see
    // panelPowerRows.
    panel_power_t pw = panelPowerRows(&metrics);
    MactopLabelView *powerHeaderView =
        (MactopLabelView *)self.powerHeaderItem.view;
    powerHeaderView.label.stringValue =
        pw.averaged
            ? [NSString stringWithFormat:@"%@ \u00B7 \u2300 %.0f s",
                                         localize(@"Menu_POWER"),
                                         kPanelPowerWindow]
            : localize(@"Menu_POWER");
    v = (MactopMetricView *)self.powerTotalItem.view;
    [v setTwoToneLabel:localize(@"Menu_Total") value:panelWatts(pw.total)];
    v = (MactopMetricView *)self.powerCpuItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Menu_CPU")]
                 value:panelWatts(pw.cpu)];
    v = (MactopMetricView *)self.powerGpuItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Menu_GPU")]
                 value:panelWatts(pw.gpu)];
    v = (MactopMetricView *)self.powerAneItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Overlay_ANE")]
                 value:panelWatts(pw.ane)];
    v = (MactopMetricView *)self.powerDramItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Overlay_Memory")]
                 value:panelWatts(pw.dram)];
    self.powerChipRestItem.hidden = pw.chipRest < 0;
    if (pw.chipRest >= 0) {
      v = (MactopMetricView *)self.powerChipRestItem.view;
      [v setTwoToneLabel:localize(@"Menu_SoCOther")
                   value:panelWatts(pw.chipRest)];
    }
    // The rows below stay whatever they read, at 0 when there is nothing to
    // show: a section that changes height as a backlight or the radio goes
    // off makes every row under it jump. Three of them are not readings but
    // estimates (see display_power.go, fan_power.go, wifi_power.go), and are
    // marked as about that much.
    NSString *(^about)(double) = ^NSString *(double w) {
      return w >= 0.0005 ? [@"\u2248 " stringByAppendingString:panelWatts(w)]
                         : panelWatts(0);
    };
    self.powerDisplayItem.hidden = NO;
    v = (MactopMetricView *)self.powerDisplayItem.view;
    // "LED": it is the backlight alone, not the panel's electronics.
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@ LED:", localize(@"TempCategory_Display")]
                 value:panelWatts(pw.display)];
    self.powerDisplayOtherItem.hidden = NO;
    v = (MactopMetricView *)self.powerDisplayOtherItem.view;
    [v setTwoToneLabel:panelDisplayOtherLabel() value:about(pw.displayOther)];
    self.powerKeyboardItem.hidden = NO;
    v = (MactopMetricView *)self.powerKeyboardItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@ LED:", localize(@"Menu_Keyboard")]
                 value:panelWatts(pw.keyboard)];
    self.powerSsdItem.hidden = NO;
    v = (MactopMetricView *)self.powerSsdItem.view;
    [v setTwoToneLabel:@"SSD:" value:panelWatts(pw.ssd)];
    self.powerWifiItem.hidden = NO;
    v = (MactopMetricView *)self.powerWifiItem.view;
    [v setTwoToneLabel:@"Wi-Fi:" value:about(pw.wifi)];
    // No sensor has the fans, so a machine without any has no row for them.
    self.powerFansItem.hidden = metrics.fan_count == 0;
    if (metrics.fan_count > 0) {
      v = (MactopMetricView *)self.powerFansItem.view;
      [v setTwoToneLabel:panelFansLabel() value:about(pw.fans)];
    }
    v = (MactopMetricView *)self.powerPackageItem.view;
    [v setTwoToneLabel:localize(@"Menu_System")
                 value:panelWatts(pw.machineRest)];

    // Only the power into or out of the battery: its charge is in the
    // system's own battery item, a few icons away.
    self.powerBatteryItem.hidden = !metrics.battery_present;
    if (metrics.battery_present) {
      double bw = metrics.battery_watts;
      NSString *sign = bw > 0.005 ? @"+" : (bw < -0.005 ? @"\u2212" : @"");
      v = (MactopMetricView *)self.powerBatteryItem.view;
      [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Info_Battery")]
                   value:[sign stringByAppendingString:panelWatts(fabs(bw))]];
    }

    // What the adapter gives, out of what it can. The one row of the
    // section that comes and goes: there while an adapter is connected.
    self.powerAdapterItem.hidden = !metrics.adapter_shown;
    if (metrics.adapter_shown) {
      v = (MactopMetricView *)self.powerAdapterItem.view;
      [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Info_PowerSupply")]
                   value:metrics.adapter_rated_watts > 0
                             ? [NSString
                                   stringWithFormat:@"%.1f / %d W",
                                                    metrics.adapter_in_watts,
                                                    metrics.adapter_rated_watts]
                             : panelWatts(metrics.adapter_in_watts)];
    }

    // Fan data — show/hide individual items based on count
    MactopRow *fanItems[4] = {self.fan0Item, self.fan1Item, self.fan2Item, self.fan3Item};
    for (int i = 0; i < 4; i++) {
      if (i < metrics.fan_count) {
        fanItems[i].hidden = NO;
        v = (MactopMetricView *)fanItems[i].view;
        NSString *name = [NSString stringWithUTF8String:metrics.fan_name[i]];
        if (name.length == 0)
          name = [NSString stringWithFormat:localize(@"Menu_FanItem"), i];
        [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", name]
                     value:[NSString stringWithFormat:@"%d RPM", metrics.fan_rpm[i]]];
      } else {
        fanItems[i].hidden = YES;
      }
    }
    // Hide entire FANS section if no fans
    self.fanHeaderItem.hidden = (metrics.fan_count == 0);
    self.fanSepItem.hidden = (metrics.fan_count == 0);
    // A cluster has a graph when it has a row above.
    self.cpuESparkItem.hidden = self.cpuEClusterItem.hidden;
    self.cpuSSparkItem.hidden = self.cpuSClusterItem.hidden;
    layoutPanel();
  } // @autoreleasepool
}
@end
