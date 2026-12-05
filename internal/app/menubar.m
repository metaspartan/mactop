// Copyright (c) 2024-2026 Carsen Klock under MIT License
// menubar.m - Native macOS menu bar status item using AppKit

#import <Cocoa/Cocoa.h>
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
  int fan_count;
  int fan_rpm[4];
  char fan_name[4][32];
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
  char cpu_color[8];
  char gpu_color[8];
  char ane_color[8];
  char mem_color[8];
  char label_color[8];
} menubar_config_t;

// Go callback for persisting settings
extern void GoSaveMenuBarConfig(
                                int sparklineWidth, int sparklineHeight,
                                int showCPU, int showGPU, int showANE,
                                int showMem, int showPower, int showPercent,
                                int showEffective, int showCPUCores,
                                int showTempFans, int gpuArea,
                                int fontSize, int powerFontSize,
                                int historyMinutes,
                                int itemSpacing, int systemColors,
                                const char *cpuHex, const char *gpuHex,
                                const char *aneHex, const char *memHex,
                                const char *labelHex);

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
    .cpu_color = "",
    .gpu_color = "",
    .ane_color = "",
    .mem_color = "",
    .label_color = "",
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
  SeriesMem,
  SeriesMemBW,
  SeriesNetIn,
  SeriesNetOut,
  SeriesDiskRead,
  SeriesDiskWrite,
  SeriesPowerTotal,
  SeriesCPUTemp,
  SeriesCount
} history_series_t;
static const int kNoSeries = -1;

#define HISTORY_CAPACITY 8192
static double g_historyTime[HISTORY_CAPACITY];
static double g_history[SeriesCount][HISTORY_CAPACITY];
static int g_historyNext = 0;
static int g_historyCount = 0;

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
static NSString *historyHeaderTitle(void);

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

// A stopped fan reads "0RPM" rather than a lone "0": next to a temperature a
// bare zero is not obviously a fan speed, and the unit fills about the same
// width as a four-digit reading.
static NSString *fanSpeedText(int rpm) {
  return rpm > 0 ? [NSString stringWithFormat:@"%d", rpm] : @"0RPM";
}

// ---- Panel geometry ----
// The dropdown is a panel laid out in three columns of rows, a 2x2 grid of
// history graphs and a row of actions, so it fits on screen without scrolling.
static const CGFloat kPanelPad = 10;
static const CGFloat kPanelColGap = 14;
static const CGFloat kPanelRowH = 20;
static const CGFloat kPanelSectionGap = 10;
static const CGFloat kPanelHeaderH = 24;
static const CGFloat kPanelActionH = 26;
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
static NSColor *statusTextColor(void) {
  return useSystemColors() ? [NSColor blackColor] : menuBarLabelColor();
}
static NSColor *statusBarFillColor(NSColor *configured) {
  return useSystemColors() ? [NSColor blackColor] : configured;
}
// The lighter fill drawn under the solid one when a bar shows two values.
static NSColor *statusBarBaseFillColor(NSColor *configured) {
  return useSystemColors() ? [NSColor colorWithWhite:0.0 alpha:0.4]
                           : [configured colorWithAlphaComponent:0.4];
}
static NSColor *statusBarTrackColor(void) {
  return useSystemColors() ? [NSColor colorWithWhite:0.0 alpha:0.25]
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
- (void)refreshColors;
- (void)setRowWidth:(CGFloat)width;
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
@property(strong, nonatomic) MactopRow *cpuEffectiveItem;
@property(strong, nonatomic) MactopRow *cpuEClusterItem;
@property(strong, nonatomic) MactopRow *cpuPClusterItem;
@property(strong, nonatomic) MactopRow *cpuSClusterItem;
@property(strong, nonatomic) MactopRow *cpuWattsItem;
@property(strong, nonatomic) MactopRow *cpuTempItem;
@property(strong, nonatomic) MactopRow *aneUsageItem;
@property(strong, nonatomic) MactopRow *aneWattsItem;
@property(strong, nonatomic) MactopRow *gpuUsageItem;
@property(strong, nonatomic) MactopRow *gpuEffectiveItem;
@property(strong, nonatomic) MactopRow *gpuWattsItem;
@property(strong, nonatomic) MactopRow *gpuTempItem;
@property(strong, nonatomic) MactopRow *gpuTflopsItem;
@property(strong, nonatomic) MactopRow *memUsageItem;
@property(strong, nonatomic) MactopRow *memSwapItem;
@property(strong, nonatomic) MactopRow *dramBwItem;
@property(strong, nonatomic) MactopRow *netItem;
@property(strong, nonatomic) MactopRow *netOutItem;
@property(strong, nonatomic) MactopRow *rdmaItem;
@property(strong, nonatomic) MactopRow *diskItem;
@property(strong, nonatomic) MactopRow *diskWriteItem;
@property(strong, nonatomic) MactopRow *powerTotalItem;
@property(strong, nonatomic) MactopRow *powerPackageItem;
@property(strong, nonatomic) MactopRow *powerCpuItem;
@property(strong, nonatomic) MactopRow *powerGpuItem;
@property(strong, nonatomic) MactopRow *powerAneItem;
@property(strong, nonatomic) MactopRow *powerDramItem;
@property(strong, nonatomic) MactopRow *thermalItem;
@property(strong, nonatomic) MactopRow *cpuESparkItem;
@property(strong, nonatomic) MactopRow *cpuPSparkItem;
@property(strong, nonatomic) MactopRow *cpuSSparkItem;
@property(strong, nonatomic) MactopRow *gpuSparkItem;
@property(strong, nonatomic) MactopRow *aneSparkItem;
@property(strong, nonatomic) MactopRow *memSparkItem;
@property(strong, nonatomic) MactopRow *diskSparkItem;
@property(strong, nonatomic) MactopRow *netSparkItem;
@property(strong, nonatomic) MactopRow *powerSparkItem;
@property(strong, nonatomic) MactopRow *fanHeaderItem;
@property(strong, nonatomic) MactopRow *fan0Item;
@property(strong, nonatomic) MactopRow *fan1Item;
@property(strong, nonatomic) MactopRow *fan2Item;
@property(strong, nonatomic) MactopRow *fan3Item;
@property(strong, nonatomic) MactopRow *fanSepItem;
- (void)performMetricUpdate:(NSValue *)val;
- (void)openSettings:(id)sender;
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

@interface SettingsWindowController : NSWindowController <NSWindowDelegate>
@property(strong) NSButton *cpuCheck;
@property(strong) NSButton *gpuCheck;
@property(strong) NSButton *aneCheck;
@property(strong) NSButton *memCheck;
@property(strong) NSButton *powerCheck;
@property(strong) NSButton *percentCheck;
@property(strong) NSButton *effectiveCheck;
@property(strong) NSButton *gpuAreaCheck;
@property(strong) NSButton *coresCheck;
@property(strong) NSButton *tempFansCheck;
@property(strong) NSButton *systemColorsCheck;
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
@end

@implementation SettingsWindowController

// Two columns (what to show | size and spacing) over a full-width color
// row. Controls are placed top-down in a flipped view and the window is then
// sized to what was laid out, so adding a control does not mean re-deriving
// the window height.
- (instancetype)init {
  NSRect frame = NSMakeRect(0, 0, 584, 400);
  NSWindow *window = [[NSWindow alloc]
      initWithContentRect:frame
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                          NSWindowStyleMaskMiniaturizable |
                          NSWindowStyleMaskFullSizeContentView
                  backing:NSBackingStoreBuffered
                    defer:NO];
  window.title = localize(@"Menu_SettingsTitle");
  // The window itself is clear and only the effect view paints, so the
  // content has to reach under the title bar or the title floats on whatever
  // is behind the window.
  window.titlebarAppearsTransparent = YES;

  // "Liquid Glass" effect
  NSVisualEffectView *effectView =
      [[NSVisualEffectView alloc] initWithFrame:frame];
  effectView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  effectView.material = NSVisualEffectMaterialHUDWindow;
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

- (void)addHeader:(NSString *)key
               to:(NSView *)view
              atX:(CGFloat)x
                y:(CGFloat)y
            width:(CGFloat)width {
  NSTextField *header = [NSTextField labelWithString:settingsHeaderTitle(key)];
  header.font = [NSFont boldSystemFontOfSize:13];
  header.textColor = [NSColor secondaryLabelColor];
  header.frame = NSMakeRect(x, y, width, 18);
  [view addSubview:header];
}

- (NSButton *)addCheckbox:(NSString *)key
                       to:(NSView *)view
                      atX:(CGFloat)x
                        y:(CGFloat)y
                    width:(CGFloat)width {
  NSButton *check = [NSButton checkboxWithTitle:localize(key)
                                         target:self
                                         action:@selector(toggleChanged:)];
  check.frame = NSMakeRect(x, y, width, 20);
  check.lineBreakMode = NSLineBreakByTruncatingTail;
  [view addSubview:check];
  return check;
}

// A slider row is its label on one line and the slider with its value on the
// next: translated labels vary too much in length to share a line with it.
- (NSSlider *)addSlider:(NSString *)key
                     to:(NSView *)view
                    atX:(CGFloat)x
                      y:(CGFloat)y
                  width:(CGFloat)width
                    min:(double)min
                    max:(double)max
             valueLabel:(NSTextField *__strong *)valueLabel {
  NSTextField *label = [NSTextField labelWithString:localize(key)];
  label.frame = NSMakeRect(x, y, width, 18);
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  [view addSubview:label];

  CGFloat valueW = 34;
  NSSlider *slider = [[NSSlider alloc]
      initWithFrame:NSMakeRect(x, y + 20, width - valueW - 8, 20)];
  slider.minValue = min;
  slider.maxValue = max;
  slider.target = self;
  slider.action = @selector(sliderChanged:);
  [view addSubview:slider];

  NSTextField *value = [NSTextField labelWithString:@""];
  value.font = [NSFont monospacedDigitSystemFontOfSize:13
                                                weight:NSFontWeightRegular];
  value.alignment = NSTextAlignmentRight;
  value.frame = NSMakeRect(x + width - valueW, y + 21, valueW, 18);
  [view addSubview:value];
  *valueLabel = value;
  return slider;
}

- (NSColorWell *)addColorWell:(NSString *)key
                           to:(NSView *)view
                          atX:(CGFloat *)x
                            y:(CGFloat)y {
  NSString *title =
      [NSString stringWithFormat:@"%@:", settingsHeaderTitle(key)];
  NSTextField *label = [NSTextField labelWithString:title];
  [label sizeToFit];
  label.frame = NSMakeRect(*x, y + 4, label.frame.size.width, 18);
  [view addSubview:label];
  if (!_colorLabels)
    _colorLabels = [NSMutableArray array];
  [_colorLabels addObject:label];
  *x += label.frame.size.width + 6;

  NSColorWell *well =
      [[NSColorWell alloc] initWithFrame:NSMakeRect(*x, y, 44, 24)];
  well.target = self;
  well.action = @selector(colorChanged:);
  [view addSubview:well];
  *x += 44 + 18;
  return well;
}

- (NSSize)buildUI:(NSView *)view {
  const CGFloat margin = 20, columnGap = 28, rowStep = 24;
  const CGFloat leftW = 268, rightW = 248, indent = 20;
  const CGFloat leftX = margin, rightX = margin + leftW + columnGap;
  const CGFloat totalW = rightX + rightW + margin;

  // --- Left column: what the status item shows ---
  CGFloat y = margin;
  [self addHeader:@"Menu_SectionItems" to:view atX:leftX y:y width:leftW];
  y += 26;
  _cpuCheck = [self addCheckbox:@"Menu_ShowCPUBar"
                             to:view
                            atX:leftX
                              y:y
                          width:leftW];
  y += rowStep;
  _coresCheck = [self addCheckbox:@"Menu_ShowCPUCores"
                               to:view
                              atX:leftX + indent
                                y:y
                            width:leftW - indent];
  y += rowStep;
  _gpuCheck = [self addCheckbox:@"Menu_ShowGPUBar"
                             to:view
                            atX:leftX
                              y:y
                          width:leftW];
  y += rowStep;
  _aneCheck = [self addCheckbox:@"Menu_ShowANEBar"
                             to:view
                            atX:leftX
                              y:y
                          width:leftW];
  y += rowStep;
  _memCheck = [self addCheckbox:@"Menu_ShowMemoryBar"
                             to:view
                            atX:leftX
                              y:y
                          width:leftW];
  y += rowStep;
  _tempFansCheck = [self addCheckbox:@"Menu_ShowTempFans"
                                  to:view
                                 atX:leftX
                                   y:y
                               width:leftW];
  y += rowStep;
  _powerCheck = [self addCheckbox:@"Menu_ShowWattageInMenuBar"
                               to:view
                              atX:leftX
                                y:y
                            width:leftW];
  y += rowStep + 10;
  _percentCheck = [self addCheckbox:@"Menu_ShowPercentages"
                                 to:view
                                atX:leftX
                                  y:y
                              width:leftW];
  y += rowStep;
  _effectiveCheck = [self addCheckbox:@"Menu_ShowEffectiveUsage"
                                   to:view
                                  atX:leftX
                                    y:y
                                width:leftW];
  _effectiveCheck.toolTip = localize(@"Menu_EffectiveUsageHint");
  y += rowStep;
  _gpuAreaCheck = [self addCheckbox:@"Menu_GPUArea"
                                 to:view
                                atX:leftX + indent
                                  y:y
                              width:leftW - indent];
  _gpuAreaCheck.toolTip = localize(@"Menu_GPUAreaHint");
  y += rowStep;
  CGFloat leftBottom = y;

  // --- Right column: size and spacing ---
  const CGFloat sliderStep = 46;
  y = margin;
  [self addHeader:@"Menu_SectionSize" to:view atX:rightX y:y width:rightW];
  y += 26;
  NSTextField *value = nil;
  _spacingSlider = [self addSlider:@"Menu_ItemSpacing"
                                to:view
                               atX:rightX
                                 y:y
                             width:rightW
                               min:0
                               max:24
                        valueLabel:&value];
  _spacingLabel = value;
  y += sliderStep;
  _fontSizeSlider = [self addSlider:@"Menu_BarFontSize"
                                 to:view
                                atX:rightX
                                  y:y
                              width:rightW
                                min:8
                                max:16
                         valueLabel:&value];
  _fontSizeLabel = value;
  y += sliderStep;
  _powerFontSlider = [self addSlider:@"Menu_WattageFontSize"
                                  to:view
                                 atX:rightX
                                   y:y
                               width:rightW
                                 min:8
                                 max:16
                          valueLabel:&value];
  _powerFontLabel = value;
  y += sliderStep;
  _historySlider = [self addSlider:@"Menu_HistoryMinutes"
                                to:view
                               atX:rightX
                                 y:y
                             width:rightW
                               min:1
                               max:30
                        valueLabel:&value];
  _historyLabel = value;
  y += sliderStep;
  CGFloat rightBottom = y;

  // --- Colors: full width ---
  y = MAX(leftBottom, rightBottom) + 6;
  NSBox *separator =
      [[NSBox alloc] initWithFrame:NSMakeRect(margin, y, totalW - 2 * margin, 1)];
  separator.boxType = NSBoxSeparator;
  [view addSubview:separator];
  y += 14;
  [self addHeader:@"Menu_Colors"
               to:view
              atX:leftX
                y:y
            width:totalW - 2 * margin];
  y += 26;
  _systemColorsCheck = [self addCheckbox:@"Menu_UseSystemColors"
                                      to:view
                                     atX:leftX
                                       y:y
                                   width:totalW - 2 * margin];
  y += rowStep + 6;
  CGFloat wellX = leftX;
  _cpuColorWell = [self addColorWell:@"Menu_CPU" to:view atX:&wellX y:y];
  _gpuColorWell = [self addColorWell:@"Menu_GPU" to:view atX:&wellX y:y];
  _aneColorWell = [self addColorWell:@"Overlay_ANE" to:view atX:&wellX y:y];
  _memColorWell = [self addColorWell:@"Menu_RAM" to:view atX:&wellX y:y];
  _labelColorWell =
      [self addColorWell:@"Menu_LabelText" to:view atX:&wellX y:y];
  y += 24 + margin;

  return NSMakeSize(MAX(totalW, wellX - 18 + margin), y);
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
  _systemColorsCheck.state =
      useSystemColors() ? NSControlStateValueOn : NSControlStateValueOff;
  _coresCheck.enabled = g_config.show_cpu != 0;
  [self syncColorWellsEnabled];

  _spacingSlider.integerValue = g_config.item_spacing;
  _spacingLabel.stringValue =
      [NSString stringWithFormat:@"%d", g_config.item_spacing];

  _fontSizeSlider.integerValue = g_config.font_size;
  _fontSizeLabel.stringValue =
      [NSString stringWithFormat:@"%d", g_config.font_size];

  _powerFontSlider.integerValue = g_config.power_font_size;
  _powerFontLabel.stringValue =
      [NSString stringWithFormat:@"%d", g_config.power_font_size];

  _historySlider.integerValue = g_config.history_minutes;
  _historyLabel.stringValue =
      [NSString stringWithFormat:@"%d", g_config.history_minutes];

  _cpuColorWell.color = cpuColor();
  _gpuColorWell.color = gpuColor();
  _aneColorWell.color = aneColor();
  _memColorWell.color = memColor();
  _labelColorWell.color = menuBarLabelColor();
}

- (void)syncColorWellsEnabled {
  BOOL custom = !useSystemColors();
  // A disabled NSColorWell still shows its color at full strength, so dim it
  // as well to make it read as unavailable.
  for (NSColorWell *well in @[
         _cpuColorWell, _gpuColorWell, _aneColorWell, _memColorWell,
         _labelColorWell
       ]) {
    well.enabled = custom;
    well.alphaValue = custom ? 1.0 : 0.3;
    if (!custom && well.active)
      [well deactivate];
  }
  for (NSTextField *label in _colorLabels) {
    label.textColor = custom ? [NSColor labelColor]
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
  g_config.system_colors = _systemColorsCheck.state == NSControlStateValueOn;
  _coresCheck.enabled = g_config.show_cpu != 0;
  [self syncColorWellsEnabled];
  refreshAllMenuColors();
  persistConfig();
}

- (void)sliderChanged:(id)sender {
  g_config.item_spacing = _spacingSlider.intValue;
  _spacingLabel.stringValue =
      [NSString stringWithFormat:@"%d", g_config.item_spacing];

  g_config.font_size = _fontSizeSlider.intValue;
  _fontSizeLabel.stringValue =
      [NSString stringWithFormat:@"%d", g_config.font_size];

  g_config.power_font_size = _powerFontSlider.intValue;
  _powerFontLabel.stringValue =
      [NSString stringWithFormat:@"%d", g_config.power_font_size];

  g_config.history_minutes = _historySlider.intValue;
  _historyLabel.stringValue =
      [NSString stringWithFormat:@"%d", g_config.history_minutes];

  // Force button font update immediately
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

// The bars are labelled with system symbols instead of the letters C/G/A/M.
// Returns nil when the symbol is unavailable, and the letter is drawn then.
static NSImage *barIcon(NSString *label, CGFloat pointSize) {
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
  if (!name)
    return nil;
  if (@available(macOS 12.0, *)) {
    NSImage *image = [NSImage imageWithSystemSymbolName:name
                               accessibilityDescription:nil];
    NSImageSymbolConfiguration *config = [NSImageSymbolConfiguration
        configurationWithPointSize:pointSize
                            weight:NSFontWeightSemibold];
    config = [config
        configurationByApplyingConfiguration:
            [NSImageSymbolConfiguration
                configurationWithHierarchicalColor:statusTextColor()]];
    return [image imageWithSymbolConfiguration:config];
  }
  return nil;
}

// A second, lighter value drawn under a bar's solid fill: plain usage under
// effective usage, so "busy but at a low clock" and "really at the limit" can
// be told apart. pct < 0 means the bar has no second value.
//
// With area set the two values are drawn as one rectangle instead: its width
// is plain usage and its height the clock ratio (effective / plain), so its
// area is effective usage. Wide and low is busy at a low clock, narrow and
// tall is short bursts at full clock.
typedef struct {
  double pct;
  const double *cores;
  BOOL area;
} bar_base_t;
static const bar_base_t kNoBarBase = {-1, NULL, NO};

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
  CGFloat labelW = ls.width + 4;

  NSImage *icon = barIcon(label, fontSize);
  if (icon) {
    // Fit the symbol into a square the size of the slot the layout reserves
    // for the label (fontSize + 4), so symbols of different proportions all
    // leave the bar at the same place.
    CGFloat box = fontSize + 2;
    NSSize is = icon.size;
    CGFloat k = MIN(1.0, MIN(box / is.width, box / is.height));
    NSSize ds = NSMakeSize(is.width * k, is.height * k);
    [icon drawInRect:NSMakeRect(x + (box - ds.width) / 2.0,
                                barY + (barH - ds.height) / 2.0, ds.width,
                                ds.height)];
    labelW = fontSize + 4;
  } else {
    CGFloat ly = barY + (barH - ls.height) / 2.0 - 1;
    [label drawAtPoint:NSMakePoint(x, ly) withAttributes:la];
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
        [statusBarFillColor(color) set];
        NSRectFillUsingOperation(NSMakeRect(bx, barY, areaW, areaH),
                                 NSCompositingOperationSourceOver);
        [NSGraphicsContext restoreGraphicsState];
      }
      fill = 0;
      base.pct = -1;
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
  int barCount = 0;
  if (g_config.show_cpu)
    barCount++;
  if (g_config.show_gpu)
    barCount++;
  if (g_config.show_ane)
    barCount++;
  if (g_config.show_memory)
    barCount++;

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
  CGFloat barH = h - 10; // Scale bar thickness with height
  if (barH < 4)
    barH = 4;
  CGFloat barW = kStatusBarWidth;
  CGFloat labelW = fontSize + 4;
  CGFloat percentW =
      g_config.show_percent ? percentColumnWidth(fontSize) : 0.0;
  CGFloat sectionW = labelW + barW + percentW;

  // Split CPU bar: as wide as its cores need, and taller than the plain bars
  // so the per-core columns have some vertical resolution.
  BOOL splitCores = g_config.show_cpu && g_config.show_cpu_cores &&
                    cores != NULL && coreCount > 0;
  CGFloat cpuBarW = splitCores ? coreBarWidth(coreCount) : barW;
  CGFloat cpuBarH = splitCores ? MAX(barH, h - 6) : barH;
  CGFloat cpuSectionW = labelW + cpuBarW + percentW;

  CGFloat textW = 0;
  NSString *wattStr = nil;
  NSDictionary *wattAttrs = nil;

  if (g_config.show_power) {
    wattStr = [NSString stringWithFormat:@"%.1fW", watts];
    NSFont *pf = [NSFont monospacedDigitSystemFontOfSize:powerFontSize
                                                  weight:NSFontWeightMedium];
    wattAttrs = @{
      NSFontAttributeName : pf,
      NSForegroundColorAttributeName : statusTextColor()
    };
    // The spacing between sections is the configured one; the text only
    // keeps a hair of room on its left so it never touches a bar.
    textW = 2 + ceil([wattStr sizeWithAttributes:wattAttrs].width);
  }

  // Temperature as one large number, with up to two fan speeds stacked in a
  // smaller font next to it. Widths are reserved for the widest value seen
  // so the item does not resize as digits come and go.
  BOOL showTempFans = g_config.show_temp_fans != 0;
  int shownFans = fanRpm ? MIN(fanCount, 2) : 0;
  NSString *tempStr = nil;
  NSDictionary *tempAttrs = nil, *fanAttrs = nil;
  CGFloat tempW = 0, fanW = 0, fanGap = 2, tempSectionW = 0;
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
      tempSectionW += fanGap + fanW;
    }
    tempSectionW += tempPadR;
  }

  CGFloat totalW =
      barCount * sectionW + (barCount > 0 ? (barCount - 1) * gap : 0) + 4 +
      (cpuSectionW - sectionW) * (g_config.show_cpu ? 1 : 0);
  BOOL anySection = barCount > 0;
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

  CGFloat barY = (h - barH) / 2.0;
  CGFloat x = 2;

  if (g_config.show_cpu) {
    drawHBar(@"C", cpu, cpuColor(), x, (h - cpuBarH) / 2.0, cpuBarW, cpuBarH,
             g_config.show_percent, cores, splitCores ? coreCount : 0,
             (bar_base_t){cpuBase, splitCores ? coresBase : NULL, NO});
    x += cpuSectionW + gap;
  }
  if (g_config.show_gpu) {
    drawHBar(@"G", gpu, gpuColor(), x, barY, barW, barH, g_config.show_percent,
             NULL, 0, (bar_base_t){gpuBase, NULL, g_config.gpu_area != 0});
    x += sectionW + gap;
  }
  if (g_config.show_ane) {
    drawHBar(@"A", ane, aneColor(), x, barY, barW, barH, g_config.show_percent,
             NULL, 0, kNoBarBase);
    x += sectionW + gap;
  }
  if (g_config.show_memory) {
    drawHBar(@"M", memPct, memColor(), x, barY, barW, barH,
             g_config.show_percent, NULL, 0, kNoBarBase);
    x += sectionW + gap;
  }

  // Draw temperature and fans
  if (showTempFans) {
    NSSize ts = [tempStr sizeWithAttributes:tempAttrs];
    [tempStr drawAtPoint:NSMakePoint(x + tempW - ts.width,
                                     (h - ts.height) / 2.0 - 1)
          withAttributes:tempAttrs];
    CGFloat fx = x + tempW + fanGap;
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
    [wattStr drawAtPoint:NSMakePoint(x + textW - textSize.width, ty)
          withAttributes:wattAttrs];
  }

  [img unlockFocus];
  [img setTemplate:useSystemColors()];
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
  ChartUnitBandwidth
} chart_unit_t;
enum { ChartUnitCount = ChartUnitBandwidth + 1 };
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
// Power against its own automatic scale, temperature against a fixed one.
static const chart_scale_t kChartWattsCelsius = {
    0, 0, 5, ChartUnitWatts, 20, 110, 0, ChartUnitCelsius, NO};
// Memory in use in percent, memory bandwidth in GB/s against an automatic
// scale: what it peaks at depends on the chip, from a few GB/s to hundreds.
static const chart_scale_t kChartPercentBandwidth = {
    0, 100, 0, ChartUnitPercent, 0, 0, 1, ChartUnitBandwidth, NO};

// Top frequencies of the CPU clusters and of the GPU in MHz, from the
// latest sample; 0 until known.
static double g_clusterMaxMHz[ClusterCount] = {0, 0, 0};
static double g_gpuFreqMaxMHz = 0;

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
  // The pairs of scales that share an axis.
  chart_unit_t pairs[3][2] = {{ChartUnitPercent, ChartUnitFrequency},
                              {ChartUnitPercent, ChartUnitBandwidth},
                              {ChartUnitWatts, ChartUnitCelsius}};
  for (int i = 0; i < 3; i++)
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

// Top of an automatic scale on its way from `shown` to `target`.
static double chartEasedMax(double shown, double target) {
  if (shown <= 0 || fabs(target - shown) < target * 0.005)
    return target;
  return shown + (target - shown) * 0.2;
}

// One history graph. `secondary` is an optional second series drawn as a
// dashed line with no fill; `legend` and `secondaryLegend` then name the two
// next to a sample of each line. A dot marks the current value of each series
// at the right edge of the plot, against the scale printed beside it: the
// graph carries no numeric readout of its own, the figures are in the rows
// above.
static void drawHistory(MactopChartView *view, NSSize size, int primary,
                        int secondary, NSColor *seriesColor, NSString *label,
                        NSString *legend, NSString *secondaryLegend,
                        chart_scale_t scale) {
  CGFloat w = size.width, h = size.height;
  BOOL systemColors = useSystemColors();
  NSColor *color = systemColors ? [NSColor labelColor] : seriesColor;
  NSDictionary *axisAttrs = @{
    NSFontAttributeName :
        [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightRegular],
    NSForegroundColorAttributeName : labelDimColor()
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

  if (systemColors)
    [[[NSColor labelColor] colorWithAlphaComponent:0.12] set];
  else
    [[NSColor colorWithWhite:1.0 alpha:0.08] set];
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
    if (systemColors)
      [[[NSColor labelColor] colorWithAlphaComponent:0.3] set];
    else
      [[NSColor colorWithWhite:1.0 alpha:0.22] set];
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
  if (line.elementCount > 1) {
    NSBezierPath *area = [line copy];
    [area lineToPoint:NSMakePoint(NSMaxX(chart), NSMinY(chart))];
    [area lineToPoint:NSMakePoint(firstX, NSMinY(chart))];
    [area closePath];
    NSGradient *gradient = [[NSGradient alloc]
        initWithStartingColor:[color colorWithAlphaComponent:0.5]
                  endingColor:[color colorWithAlphaComponent:0.1]];
    [gradient drawInBezierPath:area angle:90];
    [line setLineWidth:1.5];
    [line setLineJoinStyle:NSLineJoinStyleRound];
    [color set];
    [line stroke];
  }
  if (line2.elementCount > 1) {
    [line2 setLineWidth:1.2];
    CGFloat dash[2] = {3, 2};
    [line2 setLineDash:dash count:2 phase:0];
    [[color colorWithAlphaComponent:0.6] set];
    [line2 stroke];
  }
  [NSGraphicsContext restoreGraphicsState];

  if (g_historyCount > 0) {
    if (line2) {
      [[color colorWithAlphaComponent:0.6] set];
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
    NSForegroundColorAttributeName : color
  };
  [label drawAtPoint:NSMakePoint(padL + 2, h - padT + 2)
      withAttributes:labelAttrs];

  // Legend for a two-series graph, right-aligned on the title row: a sample
  // of each line followed by its name.
  if (!scale.bare && secondary != kNoSeries && legend.length > 0 &&
      secondaryLegend.length > 0) {
    NSFont *legendFont = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    NSDictionary *firstAttrs = @{
      NSFontAttributeName : legendFont,
      NSForegroundColorAttributeName : menuBarLabelColor()
    };
    NSDictionary *secondAttrs = @{
      NSFontAttributeName : legendFont,
      NSForegroundColorAttributeName : labelDimColor()
    };
    CGFloat sampleW = 14, sampleGap = 4, entryGap = 12;
    // A narrow graph may have no room for it beside the title.
    CGFloat legendW = [legend sizeWithAttributes:firstAttrs].width +
                      [secondaryLegend sizeWithAttributes:secondAttrs].width +
                      2 * (sampleW + sampleGap) + entryGap;
    if (legendW > w - 4 - (padL + 2 + [label sizeWithAttributes:labelAttrs].width + 10))
      return;
    CGFloat rowY = h - padT + 4;
    CGFloat lineY = rowY + 7;
    CGFloat x = w - 4;

    NSSize s2 = [secondaryLegend sizeWithAttributes:secondAttrs];
    x -= s2.width;
    [secondaryLegend drawAtPoint:NSMakePoint(x, rowY) withAttributes:secondAttrs];
    x -= sampleGap + sampleW;
    NSBezierPath *dashed = [NSBezierPath bezierPath];
    [dashed moveToPoint:NSMakePoint(x, lineY)];
    [dashed lineToPoint:NSMakePoint(x + sampleW, lineY)];
    [dashed setLineWidth:1.2];
    CGFloat sampleDash[2] = {3, 2};
    [dashed setLineDash:sampleDash count:2 phase:0];
    [[color colorWithAlphaComponent:0.6] set];
    [dashed stroke];

    x -= entryGap;
    NSSize s1 = [legend sizeWithAttributes:firstAttrs];
    x -= s1.width;
    [legend drawAtPoint:NSMakePoint(x, rowY) withAttributes:firstAttrs];
    x -= sampleGap + sampleW;
    NSBezierPath *solid = [NSBezierPath bezierPath];
    [solid moveToPoint:NSMakePoint(x, lineY)];
    [solid lineToPoint:NSMakePoint(x + sampleW, lineY)];
    [solid setLineWidth:1.5];
    [color set];
    [solid stroke];
  }
}

// The CPU cluster graphs: they share one row of their own, as wide as the
// panel, split between the clusters the chip has, and one scale, drawn once
// at the right end of the row.
static NSArray<MactopRow *> *g_panelCpuSparks = nil;

// One CPU cluster: its usage - effective or plain, as the option says - and
// its clock. The title names the CPU: the graphs sit among those of the GPU
// and the rest, where a bare cluster name does not say whose it is. The cluster graphs share a scale: every clock is plotted
// against the top frequency of the fastest cluster, so the lines compare
// across graphs, and only the last graph in the row draws the axis and the
// legend.
static void drawClusterHistory(MactopChartView *view, NSSize size, int cluster,
                               NSString *titleKey) {
  BOOL effective = g_config.show_effective != 0;
  double topMHz = 0;
  for (int c = 0; c < ClusterCount; c++)
    topMHz = MAX(topMHz, g_clusterMaxMHz[c]);
  BOOL clock = topMHz > 0;
  chart_scale_t scale = clock ? chartPercentWithClock(topMHz) : kChartPercent;
  MactopRow *last = nil;
  for (MactopRow *item in g_panelCpuSparks) {
    if (!item.hidden)
      last = item;
  }
  scale.bare = last.view != view;
  drawHistory(view, size,
              (effective ? SeriesClusterEffective : SeriesClusterPlain) +
                  cluster,
              clock ? SeriesClusterFreq + cluster : kNoSeries, cpuColor(),
              [NSString
                  stringWithFormat:@"%@ %@", localize(@"Menu_CPU"),
                                   chartTitle(titleKey)
                                       .localizedUppercaseString],
              chartTitle(effective ? @"Menu_Effective" : @"Menu_Usage"),
              chartTitle(@"Menu_Frequency"), scale);
}

// The arrows tie the rows to the two readouts of the network graph.
static NSString *netDownLabel(void) {
  return [NSString stringWithFormat:@"\u2193 %@", localize(@"Menu_Download")];
}
static NSString *netUpLabel(void) {
  return [NSString stringWithFormat:@"\u2191 %@", localize(@"Menu_Upload")];
}

static void persistConfig(void) {
  dispatch_async(
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        GoSaveMenuBarConfig(
            g_config.sparkline_width, g_config.sparkline_height,
            g_config.show_cpu, g_config.show_gpu, g_config.show_ane,
            g_config.show_memory, g_config.show_power, g_config.show_percent,
            g_config.show_effective, g_config.show_cpu_cores,
            g_config.show_temp_fans, g_config.gpu_area,
            g_config.font_size, g_config.power_font_size,
            g_config.history_minutes,
            g_config.item_spacing, g_config.system_colors, g_config.cpu_color,
            g_config.gpu_color, g_config.ane_color, g_config.mem_color,
            g_config.label_color);
      });
}

// ---- Panel ----

// Columns -> sections -> rows, the first row of a section being its header.
static NSPanel *g_panel = nil;
static NSArray<NSArray<NSArray<MactopRow *> *> *> *g_panelColumns = nil;
static NSArray<MactopRow *> *g_panelSparks = nil;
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
@property(assign, nonatomic) SEL action;
@property(assign, nonatomic) BOOL hovered;
@end
@implementation MactopActionView
- (instancetype)initWithTitle:(NSString *)title
                     shortcut:(NSString *)shortcut
                       action:(SEL)action {
  self = [super initWithFrame:NSMakeRect(0, 0, 100, kPanelActionH)];
  if (self) {
    _title = [title copy];
    _shortcut = [shortcut copy];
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
  self.needsDisplay = YES;
}
- (void)mouseUp:(NSEvent *)event {
  NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
  if (!NSPointInRect(point, self.bounds))
    return;
  self.hovered = NO;
  self.needsDisplay = YES;
  closePanel();
  [NSApp sendAction:self.action to:g_delegate from:self];
}
- (void)drawRect:(NSRect)dirtyRect {
  NSColor *textColor = menuBarLabelColor();
  NSColor *hintColor = labelDimColor();
  if (self.hovered) {
    [[NSColor selectedContentBackgroundColor] set];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:5 yRadius:5]
        fill];
    textColor = [NSColor alternateSelectedControlTextColor];
    hintColor = [textColor colorWithAlphaComponent:0.75];
  }
  NSFont *font = [NSFont menuFontOfSize:13];
  NSDictionary *titleAttrs =
      @{NSFontAttributeName : font, NSForegroundColorAttributeName : textColor};
  NSDictionary *hintAttrs =
      @{NSFontAttributeName : font, NSForegroundColorAttributeName : hintColor};
  CGFloat hintW = 0;
  if (self.shortcut.length > 0) {
    NSSize hs = [self.shortcut sizeWithAttributes:hintAttrs];
    hintW = hs.width + 6;
    [self.shortcut
           drawAtPoint:NSMakePoint(self.bounds.size.width - hs.width - 8,
                                   (self.bounds.size.height - hs.height) / 2.0)
        withAttributes:hintAttrs];
  }
  NSSize ts = [self.title sizeWithAttributes:titleAttrs];
  NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
  style.lineBreakMode = NSLineBreakByTruncatingTail;
  NSMutableDictionary *clipped = [titleAttrs mutableCopy];
  clipped[NSParagraphStyleAttributeName] = style;
  [self.title drawInRect:NSMakeRect(8, (self.bounds.size.height - ts.height) / 2.0,
                                    self.bounds.size.width - 16 - hintW,
                                    ts.height)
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
  NSInteger cpuSparkRows = cpuSparks > 0 ? 1 : 0;
  NSInteger sparkRows = cpuSparkRows + ((NSInteger)g_panelSparks.count + 1) / 2;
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
  NSUInteger columnIndex = 0;
  for (NSArray<NSArray<MactopRow *> *> *column in g_panelColumns) {
    CGFloat x = kPanelPad + columnIndex * (colW + kPanelColGap);
    CGFloat cy = top;
    for (NSArray<MactopRow *> *section in column) {
      BOOL shown = panelSectionRows(section) > 0;
      if (shown && cy != top)
        cy -= kPanelSectionGap;
      for (MactopRow *item in section) {
        NSView *row = item.view;
        row.hidden = !shown || item.hidden;
        if (row.hidden)
          continue;
        cy -= kPanelRowH;
        [(id)row setRowWidth:colW];
        [row setFrameOrigin:NSMakePoint(x, cy)];
      }
    }
    columnIndex++;
  }

  y = top - columnsH - kPanelSectionGap - kPanelRowH;
  MactopLabelView *history = (MactopLabelView *)g_panelHistoryHeader.view;
  [history setRowWidth:contentW];
  history.label.stringValue = historyHeaderTitle();
  [history setFrameOrigin:NSMakePoint(kPanelPad, y)];
  // Only the last cluster graph has the axis; it is wider by that much, so
  // the plots themselves come out equally wide.
  CGFloat cpuAxisExtra = chartGutterWidth() - kChartBarePadR;
  CGFloat cpuSparkW =
      floor((contentW - 2 * kPanelRowInset - cpuAxisExtra -
             kPanelColGap * ((CGFloat)MAX((NSUInteger)1, cpuSparks) - 1)) /
            (CGFloat)MAX((NSUInteger)1, cpuSparks));
  NSUInteger cpuIndex = 0;
  for (MactopRow *item in g_panelCpuSparks) {
    MactopChartView *spark = (MactopChartView *)item.view;
    spark.hidden = item.hidden;
    if (item.hidden)
      continue;
    BOOL last = cpuIndex + 1 == cpuSparks;
    [spark setCellWidth:cpuSparkW + (last ? cpuAxisExtra : 0)];
    [spark setFrameOrigin:NSMakePoint(kPanelPad + kPanelRowInset +
                                          cpuIndex * (cpuSparkW + kPanelColGap),
                                      y - sparkH)];
    cpuIndex++;
  }
  for (NSUInteger i = 0; i < g_panelSparks.count; i++) {
    MactopChartView *spark = (MactopChartView *)g_panelSparks[i].view;
    [spark setCellWidth:sparkW];
    [spark setFrameOrigin:NSMakePoint(kPanelPad + kPanelRowInset +
                                          (i % 2) * (sparkW + kPanelColGap),
                                      y - (cpuSparkRows + i / 2 + 1) * sparkH)];
  }
  y -= sparkRows * sparkH;

  y -= 4;
  g_panelSepBottom.frame =
      NSMakeRect(kPanelPad + kPanelRowInset, y, contentW - 2 * kPanelRowInset, 1);
  y -= 5 + kPanelActionH;
  CGFloat actionGap = 6;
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
  [g_panelFrameTimer invalidate];
  g_panelFrameTimer = nil;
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
  if (!g_panelFrameTimer) {
    g_panelFrameTimer =
        [NSTimer timerWithTimeInterval:kPanelFrameInterval
                               repeats:YES
                                 block:^(NSTimer *timer) {
                                   invalidateCharts();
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
    g_delegate.cpuEffectiveItem =
        makeMetricItem(localize(@"Menu_Effective"), dash);
    g_delegate.cpuEClusterItem =
        makeMetricItem(localize(@"Menu_ECluster"), dash);
    g_delegate.cpuPClusterItem =
        makeMetricItem(localize(@"Menu_PCluster"), dash);
    g_delegate.cpuSClusterItem =
        makeMetricItem(localize(@"Menu_SCluster"), dash);
    g_delegate.cpuSClusterItem.hidden =
        YES; // Hidden until S-cluster data arrives
    g_delegate.cpuWattsItem = makeMetricItem(localize(@"Menu_Power"), dash);
    g_delegate.cpuTempItem = makeMetricItem(localize(@"Menu_Temp"), dash);

    MactopRow *aneHeader = makeHeaderItem(localize(@"Overlay_ANE"));
    g_delegate.aneUsageItem = makeMetricItem(localize(@"Menu_Usage"), dash);
    g_delegate.aneWattsItem = makeMetricItem(localize(@"Menu_Power"), dash);

    MactopRow *gpuHeader = makeHeaderItem(localize(@"Menu_GPU"));
    g_delegate.gpuUsageItem = makeMetricItem(localize(@"Menu_Usage"), dash);
    g_delegate.gpuEffectiveItem =
        makeMetricItem(localize(@"Menu_Effective"), dash);
    g_delegate.gpuWattsItem = makeMetricItem(localize(@"Menu_Power"), dash);
    g_delegate.gpuTflopsItem = makeMetricItem(localize(@"Menu_TFLOPs"), dash);
    g_delegate.gpuTempItem = makeMetricItem(localize(@"Menu_Temp"), dash);

    MactopRow *memHeader = makeHeaderItem(localize(@"Menu_MEMORY"));
    g_delegate.memUsageItem = makeMetricItem(localize(@"Menu_RAM"), dash);
    g_delegate.memSwapItem = makeMetricItem(localize(@"Menu_Swap"), dash);
    g_delegate.dramBwItem = makeMetricItem(localize(@"Menu_DRAMBW"), dash);

    MactopRow *netHeader = makeHeaderItem(localize(@"Menu_NETWORK"));
    g_delegate.netItem = makeMetricItem(netDownLabel(), dash);
    g_delegate.netOutItem = makeMetricItem(netUpLabel(), dash);
    g_delegate.rdmaItem = makeMetricItem(localize(@"Menu_RDMA"), dash);

    MactopRow *diskHeader = makeHeaderItem(localize(@"Menu_DISK"));
    g_delegate.diskItem = makeMetricItem(localize(@"Menu_Read"), dash);
    g_delegate.diskWriteItem = makeMetricItem(localize(@"Menu_Write"), dash);

    MactopRow *powerHeader = makeHeaderItem(localize(@"Menu_POWER"));
    g_delegate.powerTotalItem = makeMetricItem(localize(@"Menu_Total"), dash);
    g_delegate.powerPackageItem =
        makeMetricItem(localize(@"Menu_System"), dash);
    g_delegate.powerCpuItem = makeMetricItem(withColon(@"Menu_CPU"), dash);
    g_delegate.powerGpuItem = makeMetricItem(withColon(@"Menu_GPU"), dash);
    g_delegate.powerAneItem = makeMetricItem(withColon(@"Overlay_ANE"), dash);
    g_delegate.powerDramItem = makeMetricItem(withColon(@"Overlay_DRAM"), dash);
    g_delegate.thermalItem = makeMetricItem(localize(@"Menu_Thermal"), dash);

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
                      clock ? SeriesGPUFreq : kNoSeries, gpuColor(),
                      localize(@"Menu_GPU"),
                      chartTitle(effective ? @"Menu_Effective" : @"Menu_Usage"),
                      chartTitle(@"Menu_Frequency"),
                      clock ? chartPercentWithClock(g_gpuFreqMaxMHz)
                            : kChartPercent);
        });
    g_delegate.aneSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawHistory(view, size, SeriesANE, kNoSeries, aneColor(),
                      localize(@"Overlay_ANE"), nil, nil, kChartPercent);
        });
    g_delegate.memSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawHistory(view, size, SeriesMem, SeriesMemBW, memColor(),
                      chartTitle(@"Menu_RAM"), chartTitle(@"Menu_Usage"),
                      chartTitle(@"Menu_DRAMBW"), kChartPercentBandwidth);
        });
    g_delegate.diskSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawHistory(view, size, SeriesDiskRead, SeriesDiskWrite,
                      [NSColor systemYellowColor], chartTitle(@"Menu_DISK"),
                      chartTitle(@"Menu_Read"), chartTitle(@"Menu_Write"),
                      kChartThroughput);
        });
    g_delegate.netSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          drawHistory(view, size, SeriesNetIn, SeriesNetOut,
                      [NSColor systemBlueColor], chartTitle(@"Menu_NETWORK"),
                      [NSString stringWithFormat:@"↓ %@",
                                                 chartTitle(@"Menu_Download")],
                      [NSString stringWithFormat:@"↑ %@",
                                                 chartTitle(@"Menu_Upload")],
                      kChartThroughput);
        });
    g_delegate.powerSparkItem =
        makeChartItem(^(MactopChartView *view, NSSize size) {
          NSString *title = [NSString
              stringWithFormat:@"%@ / %@", chartTitle(@"Menu_POWER"),
                               chartTitle(@"Menu_Thermal")
                                   .localizedUppercaseString];
          drawHistory(view, size, SeriesPowerTotal, SeriesCPUTemp,
                      [NSColor systemTealColor], title,
                      chartTitle(@"Menu_Power"), chartTitle(@"Menu_Temp"),
                      kChartWattsCelsius);
        });

    g_panelColumns = @[
      @[
        @[
          cpuHeader, g_delegate.cpuUsageItem, g_delegate.cpuEffectiveItem,
          g_delegate.cpuEClusterItem, g_delegate.cpuPClusterItem,
          g_delegate.cpuSClusterItem, g_delegate.cpuWattsItem,
          g_delegate.cpuTempItem
        ],
        @[ aneHeader, g_delegate.aneUsageItem, g_delegate.aneWattsItem ],
        @[
          g_delegate.fanHeaderItem, g_delegate.fan0Item, g_delegate.fan1Item,
          g_delegate.fan2Item, g_delegate.fan3Item
        ]
      ],
      @[
        @[
          gpuHeader, g_delegate.gpuUsageItem, g_delegate.gpuEffectiveItem,
          g_delegate.gpuWattsItem, g_delegate.gpuTflopsItem,
          g_delegate.gpuTempItem
        ],
        @[
          memHeader, g_delegate.memUsageItem, g_delegate.memSwapItem,
          g_delegate.dramBwItem
        ],
        @[ diskHeader, g_delegate.diskItem, g_delegate.diskWriteItem ]
      ],
      @[
        @[
          powerHeader, g_delegate.powerTotalItem, g_delegate.powerPackageItem,
          g_delegate.powerCpuItem, g_delegate.powerGpuItem,
          g_delegate.powerAneItem, g_delegate.powerDramItem,
          g_delegate.thermalItem
        ],
        @[
          netHeader, g_delegate.netItem, g_delegate.netOutItem,
          g_delegate.rdmaItem
        ]
      ]
    ];
    g_panelSparks = @[
      g_delegate.gpuSparkItem, g_delegate.aneSparkItem,
      g_delegate.memSparkItem, g_delegate.powerSparkItem,
      g_delegate.diskSparkItem, g_delegate.netSparkItem
    ];
    g_panelCpuSparks = @[
      g_delegate.cpuESparkItem, g_delegate.cpuPSparkItem,
      g_delegate.cpuSSparkItem
    ];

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
    background.layer.cornerRadius = 12;
    background.layer.masksToBounds = YES;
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
      @[ localize(@"Menu_Settings"), @"⌘,", @"openSettings:" ],
      @[ localize(@"Menu_OpenGitHub"), @"", @"openGitHub:" ],
      @[ localize(@"Menu_OpenTUI"), @"⌘T", @"openTUI:" ],
      @[ localize(@"Menu_Quit"), @"⌘Q", @"quitApp:" ]
    ];
    for (NSArray *spec in actions) {
      MactopActionView *action =
          [[MactopActionView alloc] initWithTitle:spec[0]
                                         shortcut:spec[1]
                                           action:NSSelectorFromString(spec[2])];
      [g_panelActions addObject:action];
      [background addSubview:action];
    }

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
    // What the bars, percentages and history show for CPU and GPU: plain
    // usage, or usage scaled by current/top frequency when the option is on.
    // The history keeps both, so switching the option redraws the whole
    // graph in the other figure instead of leaving it half one, half the
    // other.
    double cpuShown = g_config.show_effective ? metrics.cpu_effective_percent
                                              : metrics.cpu_percent;
    double gpuShown = g_config.show_effective ? metrics.gpu_effective_percent
                                              : metrics.gpu_percent;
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
    for (int c = 0; c < ClusterCount; c++) {
      // An unknown clock leaves usage as it is, as it does for the totals.
      double ratio = 1;
      if (clusterFreq[c] > 0 && clusterMax[c] > 0)
        ratio = MIN(1.0, (double)clusterFreq[c] / clusterMax[c]);
      sample[SeriesClusterPlain + c] = clusterActive[c];
      sample[SeriesClusterEffective + c] = clusterActive[c] * ratio;
      sample[SeriesClusterFreq + c] = clusterFreq[c];
      g_clusterMaxMHz[c] = clusterMax[c];
    }
    sample[SeriesGPU] = metrics.gpu_effective_percent;
    sample[SeriesGPUPlain] = metrics.gpu_percent;
    sample[SeriesGPUFreq] = metrics.gpu_freq_mhz;
    g_gpuFreqMaxMHz = metrics.gpu_freq_max_mhz;
    sample[SeriesANE] = metrics.ane_percent;
    sample[SeriesMem] = memPct;
    sample[SeriesMemBW] = metrics.dram_bw_combined_gbs;
    sample[SeriesNetIn] = metrics.net_in_bytes_per_sec;
    sample[SeriesNetOut] = metrics.net_out_bytes_per_sec;
    sample[SeriesDiskRead] = metrics.disk_read_kb_per_sec * 1024.0;
    sample[SeriesDiskWrite] = metrics.disk_write_kb_per_sec * 1024.0;
    sample[SeriesPowerTotal] = metrics.total_watts;
    sample[SeriesCPUTemp] = metrics.cpu_temp;
    historyPush(sample);

    g_coreClusters[0] = metrics.e_core_count;
    g_coreClusters[1] = metrics.p_core_count;
    g_coreClusters[2] = metrics.s_core_count;
    self.statusItem.button.image =
        drawStatusBarImage(cpuShown, gpuShown, metrics.ane_percent, memPct,
                           metrics.total_watts,
                           g_config.show_effective
                               ? metrics.core_effective_percent
                               : metrics.core_percent,
                           metrics.core_count, metrics.cpu_temp,
                           metrics.fan_rpm, metrics.fan_count,
                           g_config.show_effective ? metrics.cpu_percent : -1,
                           g_config.show_effective ? metrics.gpu_percent : -1,
                           g_config.show_effective ? metrics.core_percent
                                                   : NULL);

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
        stringWithFormat:@"%s  (%@)", metrics.model_name, coreStr];
    g_panelUptime.attributedStringValue =
        panelUptimeText(systemUptimeSeconds());

    MactopMetricView *v = (MactopMetricView *)self.cpuUsageItem.view;
    [v setTwoToneLabel:localize(@"Menu_Usage")
                 value:[NSString
                           stringWithFormat:@"%.1f%%", metrics.cpu_percent]];
    v = (MactopMetricView *)self.cpuEffectiveItem.view;
    [v setTwoToneLabel:localize(@"Menu_Effective")
                 value:[NSString stringWithFormat:@"%.1f%%",
                                                  metrics.cpu_effective_percent]];
    // E-Cluster: hide when e_core_count is 0 (M5+ has no E-cores)
    if (metrics.e_core_count > 0) {
      self.cpuEClusterItem.hidden = NO;
      v = (MactopMetricView *)self.cpuEClusterItem.view;
      [v setTwoToneLabel:localize(@"Menu_ECluster")
                   value:[NSString stringWithFormat:@"%d MHz (%.1f%%)",
                                                    metrics.ecluster_freq_mhz,
                                                    metrics.ecluster_active]];
    } else {
      self.cpuEClusterItem.hidden = YES;
    }
    v = (MactopMetricView *)self.cpuPClusterItem.view;
    [v setTwoToneLabel:localize(@"Menu_PCluster")
                 value:[NSString stringWithFormat:@"%d MHz (%.1f%%)",
                                                  metrics.pcluster_freq_mhz,
                                                  metrics.pcluster_active]];

    // S-Cluster: only show when data is present (M5+)
    if (metrics.scluster_freq_mhz > 0 || metrics.scluster_active > 0) {
      self.cpuSClusterItem.hidden = NO;
      v = (MactopMetricView *)self.cpuSClusterItem.view;
      [v setTwoToneLabel:localize(@"Menu_SCluster")
                   value:[NSString stringWithFormat:@"%d MHz (%.1f%%)",
                                                    metrics.scluster_freq_mhz,
                                                    metrics.scluster_active]];
    }
    v = (MactopMetricView *)self.cpuWattsItem.view;
    [v setTwoToneLabel:localize(@"Menu_Power")
                 value:[NSString
                           stringWithFormat:@"%.2f W", metrics.cpu_watts]];
    v = (MactopMetricView *)self.cpuTempItem.view;
    [v setTwoToneLabel:localize(@"Menu_Temp")
                 value:[NSString stringWithFormat:@"%.1f°C", metrics.cpu_temp]];

    v = (MactopMetricView *)self.aneUsageItem.view;
    [v setTwoToneLabel:localize(@"Menu_Usage")
                 value:[NSString
                           stringWithFormat:@"%.1f%%", metrics.ane_percent]];
    v = (MactopMetricView *)self.aneWattsItem.view;
    [v setTwoToneLabel:localize(@"Menu_Power")
                 value:[NSString
                           stringWithFormat:@"%.2f W", metrics.ane_watts]];

    v = (MactopMetricView *)self.gpuUsageItem.view;
    [v setTwoToneLabel:localize(@"Menu_Usage")
                 value:[NSString stringWithFormat:@"%.1f%% (%d MHz)",
                                                  metrics.gpu_percent,
                                                  metrics.gpu_freq_mhz]];
    v = (MactopMetricView *)self.gpuEffectiveItem.view;
    [v setTwoToneLabel:localize(@"Menu_Effective")
                 value:[NSString stringWithFormat:@"%.1f%%",
                                                  metrics.gpu_effective_percent]];
    v = (MactopMetricView *)self.gpuWattsItem.view;
    [v setTwoToneLabel:localize(@"Menu_Power")
                 value:[NSString
                           stringWithFormat:@"%.2f W", metrics.gpu_watts]];
    // tflops_fp32 is the figure at the top GPU clock, so it has to be scaled by
    // effective usage (busy share x current/top frequency). Plain usage would
    // report 30% busy at an idle clock the same as 30% busy at full clock.
    double activeTF =
        (metrics.gpu_effective_percent / 100.0) * metrics.tflops_fp32;
    v = (MactopMetricView *)self.gpuTflopsItem.view;
    [v setTwoToneLabel:localize(@"Menu_TFLOPs")
                 value:[NSString stringWithFormat:@"%.2f / %.2f FP32", activeTF,
                                                  metrics.tflops_fp32]];
    v = (MactopMetricView *)self.gpuTempItem.view;
    [v setTwoToneLabel:localize(@"Menu_Temp")
                 value:[NSString stringWithFormat:@"%.1f°C", metrics.gpu_temp]];

    double memUsedGB =
        (double)metrics.mem_used_bytes / (1024.0 * 1024.0 * 1024.0);
    double memTotalGB =
        (double)metrics.mem_total_bytes / (1024.0 * 1024.0 * 1024.0);
    v = (MactopMetricView *)self.memUsageItem.view;
    [v setTwoToneLabel:localize(@"Menu_RAM")
                 value:[NSString stringWithFormat:@"%.1f / %.0f GB (%.1f%%)",
                                                  memUsedGB, memTotalGB,
                                                  memPct]];
    double swapUsedGB =
        (double)metrics.swap_used_bytes / (1024.0 * 1024.0 * 1024.0);
    double swapTotalGB =
        (double)metrics.swap_total_bytes / (1024.0 * 1024.0 * 1024.0);
    v = (MactopMetricView *)self.memSwapItem.view;
    [v setTwoToneLabel:localize(@"Menu_Swap")
                 value:[NSString stringWithFormat:@"%.1f / %.1f GB", swapUsedGB,
                                                  swapTotalGB]];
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

    v = (MactopMetricView *)self.powerTotalItem.view;
    [v setTwoToneLabel:localize(@"Menu_Total")
                 value:[NSString
                           stringWithFormat:@"%.2f W", metrics.total_watts]];
    v = (MactopMetricView *)self.powerPackageItem.view;
    [v setTwoToneLabel:localize(@"Menu_System")
                 value:[NSString
                           stringWithFormat:@"%.2f W", metrics.package_watts]];
    v = (MactopMetricView *)self.powerCpuItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Menu_CPU")]
                 value:[NSString
                           stringWithFormat:@"%.2f W", metrics.cpu_watts]];
    v = (MactopMetricView *)self.powerGpuItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Menu_GPU")]
                 value:[NSString
                           stringWithFormat:@"%.2f W", metrics.gpu_watts]];
    v = (MactopMetricView *)self.powerAneItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Overlay_ANE")]
                 value:[NSString
                           stringWithFormat:@"%.2f W", metrics.ane_watts]];
    v = (MactopMetricView *)self.powerDramItem.view;
    [v setTwoToneLabel:[NSString stringWithFormat:@"%@:", localize(@"Overlay_Memory")]
                 value:[NSString
                           stringWithFormat:@"%.2f W", metrics.dram_watts]];
    v = (MactopMetricView *)self.thermalItem.view;
    [v setTwoToneLabel:localize(@"Menu_Thermal")
                 value:[NSString stringWithUTF8String:metrics.thermal_state]];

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
