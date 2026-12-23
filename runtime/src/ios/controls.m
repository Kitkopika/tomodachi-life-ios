#import "controls.h"
#import <GameController/GameController.h>
#include <stdlib.h>
#include <string.h>
#include "../pad.h"

// All device selection, preferences and event callbacks run on the main queue.
// Only nx_hid_pad crosses into the guest thread.
static GCController *player;
static BOOL active, playing;
static NxPad preview, screenPad;
static NSString *const overlayMode = @"nx.overlay.mode";
static NSString *const overlaySize = @"nx.overlay.size";
static NSString *const overlayOpacity = @"nx.overlay.opacity";
static NSString *const overlayLayout = @"nx.overlay.layout";
static void update_overlay(void);
static void publish(void) {
    if (!playing || !active) return;
    NxPad p = nx_pad_combine(preview, screenPad);
    nx_hid_pad(&p);
}
static NSMutableDictionary *profile;
static NSString *profileKey;
static uint8_t mapping[16];
static NSString *const changed = @"nx.controls.changed";
static NSString *const prompts = @"nx.controls.prompts";
static NSArray<NSString *> *labels, *physical;

static void read_pad(GCExtendedGamepad *g) {
    if (!active || !g || g != player.extendedGamepad || [profile[@"off"] boolValue]) return;
    BOOL down[] = {
        g.buttonB.pressed, g.buttonA.pressed, g.buttonY.pressed, g.buttonX.pressed,
        g.leftThumbstickButton.pressed, g.rightThumbstickButton.pressed,
        g.leftShoulder.pressed, g.rightShoulder.pressed, g.leftTrigger.pressed, g.rightTrigger.pressed,
        g.buttonMenu.pressed, g.buttonOptions.pressed,
        g.dpad.left.pressed, g.dpad.up.pressed, g.dpad.right.pressed, g.dpad.down.pressed
    };
    uint16_t raw = 0;
    for (int i = 0; i < 16; i++) if (down[i]) raw |= 1u << i;
    preview.buttons = nx_pad_map(raw, mapping);
    nx_pad_axis(preview.left, g.leftThumbstick.xAxis.value, g.leftThumbstick.yAxis.value,
                [profile[@"ld"] floatValue], [profile[@"lg"] floatValue], [profile[@"li"] boolValue]);
    nx_pad_axis(preview.right, g.rightThumbstick.xAxis.value, g.rightThumbstick.yAxis.value,
                [profile[@"rd"] floatValue], [profile[@"rg"] floatValue], [profile[@"ri"] boolValue]);
    publish();
}

static void resample(void) {
    nx_hid_pad(NULL);
    preview = screenPad = (NxPad){0};
    update_overlay();
    read_pad(player.extendedGamepad);
}

static void load_profile(void) {
    profileKey = [@"nx.controls.v1." stringByAppendingString:player.productCategory ?: @"default"];
    profile = [@{@"ld": @0.12, @"rd": @0.12, @"lg": @1, @"rg": @1} mutableCopy];
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:profileKey];
    if (saved) [profile addEntriesFromDictionary:saved];
    NSData *map = profile[@"map"];
    for (int i = 0; i < 16; i++) mapping[i] = i;
    if ([map isKindOfClass:NSData.class] && map.length == sizeof mapping) {
        unsigned seen = 0;
        const uint8_t *bytes = map.bytes;
        for (int i = 0; i < 16; i++) if (bytes[i] < 16) seen |= 1u << bytes[i];
        if (seen == 0xffff) memcpy(mapping, bytes, sizeof mapping);
    }
}

static void refresh(void) {
    resample();
    [NSNotificationCenter.defaultCenter postNotificationName:changed object:nil];
}

static void save_profile(void) {
    profile[@"map"] = [NSData dataWithBytes:mapping length:sizeof mapping];
    [NSUserDefaults.standardUserDefaults setObject:profile forKey:profileKey];
    refresh();
}

static void select_pad(GCController *next) {
    player.extendedGamepad.valueChangedHandler = nil;
    player = next;
    load_profile();
    if (player) {
        player.handlerQueue = dispatch_get_main_queue();
        player.extendedGamepad.valueChangedHandler = ^(GCExtendedGamepad *g, GCControllerElement *element) {
            read_pad(g);
        };
    }
    refresh();
}

static NSArray<GCController *> *devices(void) {
    NSMutableArray *pads = [NSMutableArray array];
    for (GCController *c in GCController.controllers) if (c.extendedGamepad) [pads addObject:c];
    return pads;
}

void nx_controls_init(void) {
    [NSUserDefaults.standardUserDefaults registerDefaults:@{overlayMode:@0, overlaySize:@1, overlayOpacity:@0.65}];
    labels = @[@"A", @"B", @"X", @"Y", @"L3", @"R3", @"L", @"R", @"ZL", @"ZR", @"+", @"−", @"←", @"↑", @"→", @"↓"];
    physical = @[@"Face right", @"Face bottom", @"Face top", @"Face left", @"Left stick click", @"Right stick click",
                 @"Left shoulder", @"Right shoulder", @"Left trigger", @"Right trigger", @"Menu", @"Options",
                 @"D-pad left", @"D-pad up", @"D-pad right", @"D-pad down"];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:GCControllerDidConnectNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) {
        GCController *c = n.object;
        if (!player && c.extendedGamepad) select_pad(c);
        else [center postNotificationName:changed object:nil];
    }];
    [center addObserverForName:GCControllerDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) {
        if (player == n.object) {
            NSMutableArray *remaining = [devices() mutableCopy];
            [remaining removeObject:n.object];
            select_pad(remaining.firstObject);
        } else [center postNotificationName:changed object:nil];
    }];
    select_pad(devices().firstObject);
}

void nx_controls_active(BOOL value) {
    active = value;
    NSArray *connected = devices();
    if (active && (!player || ![connected containsObject:player])) select_pad(connected.firstObject);
    else resample();
}

void nx_controls_playing(BOOL value) {
    playing = value;
    resample();
}

@interface NxPadView : UIView
@property(nonatomic) BOOL editingLayout;
@end
static __weak NxPadView *overlay;

static void update_overlay(void) {
    NSInteger mode = [NSUserDefaults.standardUserDefaults integerForKey:overlayMode];
    BOOL connected = player && ![profile[@"off"] boolValue];
    overlay.hidden = !playing || !active || mode == 1 || (mode == 0 && connected);
    overlay.alpha = [NSUserDefaults.standardUserDefaults floatForKey:overlayOpacity];
    [overlay setNeedsLayout];
}

void nx_controls_start(UIView *host, UIView *game) {
    NxPadView *pad = [[NxPadView alloc] initWithFrame:host.bounds];
    pad.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [host insertSubview:pad aboveSubview:game];
    overlay = pad;
    // Fonts are patched once at boot. Preserve prompts even for a pad connected mid-game.
    BOOL show = [NSUserDefaults.standardUserDefaults objectForKey:prompts] == nil ||
                [NSUserDefaults.standardUserDefaults boolForKey:prompts];
    setenv("NXRT_HIDEBUTTONGLYPHS", show ? "0" : "1", 0);
    nx_controls_playing(YES);
}

@interface NxOverlaySettings : UITableViewController
@end
@interface NxControls : UITableViewController
@property(nonatomic, strong) NSArray<GCController *> *pads;
@property(nonatomic, strong) NSTimer *timer;
@end

@implementation NxControls
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Controls";
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshList:) name:changed object:nil];
    [self refreshList:nil];
}
- (void)refreshList:(NSNotification *)note {
    self.pads = devices();
    [self.tableView reloadData];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    __weak NxControls *weakSelf = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        [weakSelf updatePreview];
    }];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.timer invalidate];
}
- (void)updatePreview {
    if (!player) return;
    UITableViewCell *c = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]];
    if (!c) return;
    NSMutableArray *held = [NSMutableArray array];
    for (int i = 0; i < 16; i++) if (preview.buttons & (1u << i)) [held addObject:labels[i]];
    c.textLabel.text = [NSString stringWithFormat:@"%@\nL %4d %4d    R %4d %4d",
        held.count ? [held componentsJoinedByString:@" "] : @"No buttons pressed",
        preview.left[0]*100/32767, preview.left[1]*100/32767, preview.right[0]*100/32767, preview.right[1]*100/32767];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return player ? 6 : 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    if (!s) return MAX(1, self.pads.count) + 2;
    return s == 1 ? 2 : s == 4 ? 16 : 3;
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
    return @[@"Player 1", @"Input test", @"Left stick", @"Right stick", @"Button mapping", @"Presets"][s];
}
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    if (!s) return @"Button prompts apply on the next app launch. Touch gestures stay available.";
    if (s == 1) return @"Stick values run from −100 to 100. Settings are shared by controllers of this model.";
    if (s == 4) return @"Choosing a button swaps its assignment with the previous one.";
    return nil;
}
- (void)toggle:(UISwitch *)sw {
    if (sw.tag == 0) [NSUserDefaults.standardUserDefaults setBool:sw.on forKey:prompts];
    else {
        profile[sw.tag == 1 ? @"off" : sw.tag == 2 ? @"li" : @"ri"] = @(sw.tag == 1 ? !sw.on : sw.on);
        save_profile();
    }
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    NSInteger s = ip.section, r = ip.row;
    if (!s && r == 1) {
        c.textLabel.text = @"On-screen controller";
        c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return c;
    }
    if (!s && r > 1) {
        GCController *pad = self.pads.count ? self.pads[r-2] : nil;
        c.textLabel.text = pad.vendorName ?: (pad ? pad.productCategory : @"No gamepad connected");
        if (pad && player == pad) c.accessoryType = UITableViewCellAccessoryCheckmark;
        return c;
    } else if (s == 1 && !r) {
        c.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
        c.textLabel.numberOfLines = 0;
        c.textLabel.text = @"Input test\nMove either stick";
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        return c;
    } else if (s == 5) {
        c.textLabel.text = @[@"Nintendo positions", @"Xbox positions", @"Reset this profile"][r];
        c.textLabel.textColor = self.view.tintColor;
        return c;
    } else if (s == 4 || ((s == 2 || s == 3) && r < 2)) {
        BOOL remap = s == 4;
        NSString *key = s == 2 ? (r ? @"lg" : @"ld") : (r ? @"rg" : @"rd");
        NSArray *values = r ? @[@0.5, @0.75, @1, @1.25, @1.5, @2] : @[@0, @0.05, @0.12, @0.2, @0.3];
        c.textLabel.text = remap ? physical[r] : (r ? @"Sensitivity" : @"Dead zone");
        NSMutableArray *items = [NSMutableArray array];
        GCController *owner = player;
        for (int i = 0; i < (remap ? 16 : (int)values.count); i++) {
            NSString *title = remap ? labels[i] : [NSString stringWithFormat:@"%.0f%%", [values[i] floatValue]*100];
            UIAction *item = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *action) {
                if (owner != player) return;
                if (remap) {
                    for (int j = 0; j < 16; j++) if (mapping[j] == i) { mapping[j] = mapping[r]; break; }
                    mapping[r] = i;
                } else profile[key] = values[i];
                save_profile();
            }];
            if (remap ? mapping[r] == i : [profile[key] isEqual:values[i]]) item.state = UIMenuElementStateOn;
            [items addObject:item];
        }
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.menu = [UIMenu menuWithChildren:items];
        button.showsMenuAsPrimaryAction = YES;
        button.changesSelectionAsPrimaryAction = YES;
        [button sizeToFit];
        button.frame = CGRectMake(0, 0, 80, 44);
        c.accessoryView = button;
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        return c;
    }
    UISwitch *sw = [UISwitch new];
    sw.tag = s;
    c.textLabel.text = !s ? @"Show button prompts" : s == 1 ? @"Use controller" : @"Invert Y";
    if (!s) sw.on = ![NSUserDefaults.standardUserDefaults objectForKey:prompts] || [NSUserDefaults.standardUserDefaults boolForKey:prompts];
    else sw.on = s == 1 ? ![profile[@"off"] boolValue] : [profile[s == 2 ? @"li" : @"ri"] boolValue];
    [sw addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];
    c.accessoryView = sw;
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (!ip.section && ip.row == 1) {
        [self.navigationController pushViewController:[[NxOverlaySettings alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
        return;
    }
    if (!ip.section && ip.row >= 2 && ip.row - 2 < self.pads.count) select_pad(self.pads[ip.row-2]);
    if (ip.section != 5) return;
    if (ip.row == 2) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:profileKey];
        load_profile();
        refresh();
    } else {
        for (int i = 0; i < 16; i++) mapping[i] = ip.row && i < 4 ? (i ^ 1) : i;
        save_profile();
    }
}
@end

UIViewController *nx_controls_screen(void) {
    return [[NxControls alloc] initWithStyle:UITableViewStyleInsetGrouped];
}

// Each control owns one finger. Empty space passes through to the gesture layer.
@interface NxPadKey : UIControl
@property(nonatomic, strong) UILabel *caption;
@end
@implementation NxPadKey
- (void)track:(UITouch *)touch {
    self.backgroundColor = [UIColor colorWithRed:0.1 green:0.6 blue:0.86 alpha:1];
    if (((NxPadView *)self.superview).editingLayout) return;
    if (self.tag < 16) screenPad.buttons |= 1u << self.tag;
    else {
        CGPoint p = [touch locationInView:self];
        CGFloat radius = self.bounds.size.width / 2;
        int32_t *stick = self.tag == 16 ? screenPad.left : screenPad.right;
        nx_pad_axis(stick, (p.x-radius)/radius, (radius-p.y)/radius, .10f, 1.25f, 0);
        self.caption.center = CGPointMake(radius + stick[0]*radius/65534, radius - stick[1]*radius/65534);
    }
    publish();
}
- (BOOL)beginTracking:(UITouch *)touch withEvent:(UIEvent *)event {
    [self track:touch];
    return YES;
}
- (BOOL)continueTracking:(UITouch *)touch withEvent:(UIEvent *)event {
    [self track:touch];
    return YES;
}
- (void)releaseKey {
    self.backgroundColor = [UIColor colorWithWhite:.08 alpha:.8];
    if (self.tag < 16) screenPad.buttons &= ~(1ull << self.tag);
    else memset(self.tag == 16 ? screenPad.left : screenPad.right, 0, sizeof screenPad.left);
    self.caption.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    publish();
}
- (void)endTracking:(UITouch *)touch withEvent:(UIEvent *)event { [self releaseKey]; }
- (void)cancelTrackingWithEvent:(UIEvent *)event { [self releaseKey]; }
@end

@implementation NxPadView
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.multipleTouchEnabled = YES;
    for (NSInteger i = 0; i < 18; i++) {
        NxPadKey *key = [NxPadKey new];
        key.tag = i;
        key.caption = [UILabel new];
        key.caption.text = i < 16 ? labels[i] : i == 16 ? @"LS" : @"RS";
        key.caption.textColor = UIColor.whiteColor;
        key.caption.textAlignment = NSTextAlignmentCenter;
        key.caption.font = [UIFont boldSystemFontOfSize:15];
        key.accessibilityLabel = key.caption.text;
        key.isAccessibilityElement = YES;
        key.accessibilityTraits = UIAccessibilityTraitButton;
        key.layer.borderWidth = 1.5;
        key.layer.borderColor = UIColor.whiteColor.CGColor;
        key.backgroundColor = [UIColor colorWithWhite:.08 alpha:.8];
        [key addSubview:key.caption];
        [self addSubview:key];
    }
    return self;
}
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:p withEvent:event];
    return v == self ? nil : v;
}
- (void)setEditingLayout:(BOOL)editingLayout {
    _editingLayout = editingLayout;
    if (editingLayout) for (NxPadKey *key in self.subviews) {
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moveKey:)];
        pan.delaysTouchesBegan = YES;
        [key addGestureRecognizer:pan];
    }
}
- (void)moveKey:(UIPanGestureRecognizer *)pan {
    CGRect area = self.safeAreaLayoutGuide.layoutFrame;
    CGPoint p = [pan locationInView:self];
    NSUserDefaults *u = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *layout = [[u dictionaryForKey:overlayLayout] mutableCopy] ?: [NSMutableDictionary dictionary];
    layout[@(pan.view.tag).stringValue] = @[@((p.x-area.origin.x)/MAX(1,area.size.width)), @((p.y-area.origin.y)/MAX(1,area.size.height))];
    [u setObject:layout forKey:overlayLayout];
    [self setNeedsLayout];
    [overlay setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect area = self.safeAreaLayoutGuide.layoutFrame;
    CGFloat w = area.size.width, h = area.size.height;
    NSUserDefaults *u = NSUserDefaults.standardUserDefaults;
    CGFloat d = MIN(MIN(w/12, h/7), 42 * [u floatForKey:overlaySize]);
    NSDictionary *layout = [u dictionaryForKey:overlayLayout];
    // Coordinates in button diameters, mirrored around the lower corners.
    const CGFloat pos[][2] = {{-0.65,1.8},{-1.8,.65},{-1.8,2.95},{-2.95,1.8},
        {4.35,.65},{-4.35,.65},{.65,4.25},{-.65,4.25},{1.8,4.25},{-1.8,4.25},
        {-5.55,.65},{5.55,.65},{.65,1.8},{1.8,2.95},{2.95,1.8},{1.8,.65},{4.65,2.65},{-4.65,2.65}};
    for (NxPadKey *key in self.subviews) {
        NSInteger i = key.tag;
        CGFloat x = pos[i][0]*d, y = h-pos[i][1]*d, radius = i < 16 ? d/2 : d;
        if (x < 0) x += w;
        NSArray *custom = layout[@(i).stringValue];
        if (custom.count == 2) { x = [custom[0] doubleValue]*w; y = [custom[1] doubleValue]*h; }
        key.bounds = CGRectMake(0,0,2*radius,2*radius);
        key.center = CGPointMake(area.origin.x + MAX(radius,MIN(w-radius,x)), area.origin.y + MAX(radius,MIN(h-radius,y)));
        key.layer.cornerRadius = radius;
        key.caption.frame = key.bounds;
    }
}
@end

@implementation NxOverlaySettings
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"On-screen controller";
}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return 5; }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    return @"Auto hides the overlay when a gamepad is connected. Always keeps both available. Off keeps touch gestures and physical controls.";
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    NSInteger r = ip.row;
    cell.textLabel.text = @[@"Show", @"Size", @"Opacity", @"Move buttons", @"Reset layout"][r];
    if (r == 0) {
        UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[@"Auto",@"Off",@"Always"]];
        seg.selectedSegmentIndex = [NSUserDefaults.standardUserDefaults integerForKey:overlayMode];
        [seg addTarget:self action:@selector(modeChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = seg;
    } else if (r < 3) {
        UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0,0,160,32)];
        slider.tag = r;
        slider.minimumValue = r == 1 ? .7 : .2;
        slider.maximumValue = r == 1 ? 1.3 : 1;
        slider.value = [NSUserDefaults.standardUserDefaults floatForKey:r == 1 ? overlaySize : overlayOpacity];
        [slider addTarget:self action:@selector(adjust:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = slider;
    } else cell.textLabel.textColor = self.view.tintColor;
    return cell;
}
- (void)modeChanged:(UISegmentedControl *)seg {
    [NSUserDefaults.standardUserDefaults setInteger:seg.selectedSegmentIndex forKey:overlayMode];
    resample();
}
- (void)adjust:(UISlider *)slider {
    [NSUserDefaults.standardUserDefaults setFloat:slider.value forKey:slider.tag == 1 ? overlaySize : overlayOpacity];
    update_overlay();
}
- (void)closeEditor { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.row == 4) {
        for (NSString *key in @[overlayLayout,overlaySize,overlayOpacity])
            [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
        [tv reloadData];
        update_overlay();
    } else if (ip.row == 3) {
        UIViewController *editor = [UIViewController new];
        editor.modalPresentationStyle = UIModalPresentationFullScreen;
        editor.view.backgroundColor = UIColor.systemGrayColor;
        NxPadView *layout = [[NxPadView alloc] initWithFrame:editor.view.bounds];
        layout.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        layout.editingLayout = YES;
        [editor.view addSubview:layout];
        UIButton *done = [UIButton buttonWithType:UIButtonTypeSystem];
        [done setTitle:@"Done" forState:UIControlStateNormal];
        done.backgroundColor = UIColor.systemBackgroundColor;
        done.layer.cornerRadius = 16;
        [done addTarget:self action:@selector(closeEditor) forControlEvents:UIControlEventTouchUpInside];
        done.translatesAutoresizingMaskIntoConstraints = NO;
        [editor.view addSubview:done];
        [NSLayoutConstraint activateConstraints:@[
            [done.centerXAnchor constraintEqualToAnchor:editor.view.centerXAnchor],
            [done.topAnchor constraintEqualToAnchor:editor.view.safeAreaLayoutGuide.topAnchor constant:8],
            [done.widthAnchor constraintEqualToConstant:88],
            [done.heightAnchor constraintEqualToConstant:40]
        ]];
        [self presentViewController:editor animated:YES completion:nil];
    }
}
@end
