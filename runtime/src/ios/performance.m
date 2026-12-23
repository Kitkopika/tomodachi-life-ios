#import "performance.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include "../game_profile.h"
#include <stdlib.h>

static NSString *const baseKey = @"nx.tuning." NX_GAME_VERSION;
static NSString *const modsKey = @"nx.mods." NX_GAME_VERSION;
static NSString *const activeKey = @"nx.activeMod." NX_GAME_VERSION;
static NSUserDefaults *prefs(void) { return NSUserDefaults.standardUserDefaults; }
static NSArray *fields(void) { return @[@"fps", @"cpu", @"textureMB", @"audioMs"]; }
static NSArray *choices(NSString *key) {
    return @{@"fps":@[@30,@60], @"cpu":@[@"system",@"balanced",@"interactive"],
             @"textureMB":@[@512,@700,@896], @"audioMs":@[@20,@40,@80]}[key];
}
static BOOL valid(NSDictionary *mod) {
    if (![mod isKindOfClass:NSDictionary.class] || mod.count != 4 ||
        ![mod[@"titleId"] isEqual:@NX_TITLE_ID] || ![mod[@"version"] isEqual:@NX_GAME_VERSION] ||
        ![mod[@"name"] isKindOfClass:NSString.class] || ![mod[@"name"] length] || [mod[@"name"] length] > 48)
        return NO;
    NSDictionary *values = mod[@"settings"];
    if (![values isKindOfClass:NSDictionary.class] || !values.count) return NO;
    for (NSString *key in values) if (![choices(key) containsObject:values[key]]) return NO;
    return YES;
}
static NSArray *mods(void) { return [prefs() arrayForKey:modsKey] ?: @[]; }
static NSDictionary *selected(void) {
    NSString *name = [prefs() stringForKey:activeKey];
    for (NSDictionary *m in mods()) if (valid(m) && [m[@"name"] isEqual:name]) return m;
    return nil;
}
static NSDictionary *settings(void) {
    NSMutableDictionary *v = [@{@"fps":@30, @"cpu":@"balanced", @"textureMB":@700, @"audioMs":@40} mutableCopy];
    NSDictionary *custom = [prefs() dictionaryForKey:baseKey];
    for (NSString *k in custom) if ([choices(k) containsObject:custom[k]]) v[k] = custom[k];
    NSDictionary *overrides = selected()[@"settings"];
    if (overrides) [v addEntriesFromDictionary:overrides];
    return v;
}
NSString *nx_performance_key(void) {
    NSDictionary *v = settings();
    return [NSString stringWithFormat:@"%@/%@/%@/%@", v[@"fps"], v[@"cpu"], v[@"textureMB"], v[@"audioMs"]];
}
void nx_apply_performance(void) {
    NSDictionary *v = settings();
    // Explicit environment overrides still take precedence.
    if ([v[@"fps"] intValue] == 60) setenv("NXRT_FPS", "60", 0);
    setenv("NXRT_GUEST_QOS", [v[@"cpu"] isEqual:@"system"] ? "0" : [v[@"cpu"] isEqual:@"interactive"] ? "1" : "2", 0);
    setenv("NXRT_TEXBUDGET", [v[@"textureMB"] stringValue].UTF8String, 0);
    setenv("NXRT_AUDIO_LATENCY_MS", [v[@"audioMs"] stringValue].UTF8String, 0);
}

@interface NxPerformance : UITableViewController <UIDocumentPickerDelegate>
@end
@implementation NxPerformance
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Performance & Mods";
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 3; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    return s == 0 ? 4 : s == 1 ? 3 : 2 + mods().count;
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
    return @[@"Runtime", @"Presets", @"Settings mods"][s];
}
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    if (s == 0) return @"Changes take effect on a fresh start. 60 FPS is experimental and can fluctuate. CPU priority changes thread scheduling. A smaller texture budget may increase reloads.";
    if (s == 1) {
        NSProcessInfo *device = NSProcessInfo.processInfo;
        BOOL constrained = device.physicalMemory < (7ull << 30) || device.lowPowerModeEnabled ||
                           device.thermalState >= NSProcessInfoThermalStateSerious;
        NSString *suggestion = constrained ? @"Lower memory use" : @"Balanced";
        return [NSString stringWithFormat:@"Suggested starting point for this device: %@. Presets replace the four settings and disable the active mod. Resolution is set separately.", suggestion];
    }
    return @"Game build " NX_GAME_VERSION @". Import a JSON profile for this build. Tap a mod to activate it or swipe to delete it. Only one can override settings at a time.";
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    NSInteger r = ip.row;
    if (ip.section == 0) {
        NSString *key = fields()[r];
        c.textLabel.text = @[@"Frame rate", @"CPU priority", @"Textures (MB)", @"Audio buffer (ms)"][r];
        id current = settings()[key];
        if (selected()[@"settings"][key]) {
            c.detailTextLabel.text = [NSString stringWithFormat:@"%@ (mod)", current];
            c.selectionStyle = UITableViewCellSelectionStyleNone;
            return c;
        }
        NSMutableArray *actions = [NSMutableArray array];
        __weak NxPerformance *weakSelf = self;
        for (id option in choices(key)) {
            UIAction *action = [UIAction actionWithTitle:[[option description] capitalizedString] image:nil identifier:nil handler:^(UIAction *a) {
                NSMutableDictionary *saved = [[prefs() dictionaryForKey:baseKey] mutableCopy] ?: [NSMutableDictionary dictionary];
                saved[key] = option;
                [prefs() setObject:saved forKey:baseKey];
                [weakSelf.tableView reloadData];
            }];
            if ([option isEqual:current]) action.state = UIMenuElementStateOn;
            [actions addObject:action];
        }
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:[[current description] capitalizedString] forState:UIControlStateNormal];
        button.menu = [UIMenu menuWithChildren:actions];
        button.showsMenuAsPrimaryAction = YES;
        button.frame = CGRectMake(0,0,108,44);
        c.accessoryView = button;
    } else if (ip.section == 1) {
        c.textLabel.text = @[@"Lower memory use", @"Balanced (default)", @"High frame rate"][r];
    } else {
        NSDictionary *mod = r >= 2 ? mods()[r-2] : nil;
        c.textLabel.text = r == 0 ? @"Import JSON…" : r == 1 ? @"Disable mods" : mod[@"name"];
        if (r && (mod ? [mod isEqual:selected()] : !selected())) c.accessoryType = UITableViewCellAccessoryCheckmark;
    }
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSInteger r = ip.row;
    if (ip.section == 0) return;
    if (ip.section == 1) {
        [prefs() removeObjectForKey:activeKey];
        [prefs() setObject:@[@{@"textureMB":@512,@"cpu":@"system"}, @{}, @{@"fps":@60,@"cpu":@"interactive"}][r] forKey:baseKey];
    } else if (!r) {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJSON] asCopy:YES];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
        return;
    } else if (r == 1) [prefs() removeObjectForKey:activeKey];
    else [prefs() setObject:mods()[r-2][@"name"] forKey:activeKey];
    [tv reloadData];
}
- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip {
    return ip.section == 2 && ip.row >= 2;
}
- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip {
    if (style != UITableViewCellEditingStyleDelete) return;
    NSMutableArray *list = [mods() mutableCopy];
    if ([list[ip.row-2] isEqual:selected()]) [prefs() removeObjectForKey:activeKey];
    [list removeObjectAtIndex:ip.row-2];
    [prefs() setObject:list forKey:modsKey];
    [tv reloadData];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:urls.firstObject error:nil];
    NSData *data = [file readDataUpToLength:16385 error:nil];
    [file closeFile];
    NSDictionary *mod = data.length && data.length <= 16384 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSMutableArray *list = [mods() mutableCopy];
    NSString *issue = nil;
    if (!valid(mod)) issue = @"Choose a settings JSON file for build " NX_GAME_VERSION @" with supported values (16 KB maximum).";
    else if ([[list valueForKey:@"name"] containsObject:mod[@"name"]]) issue = @"A mod with that name already exists.";
    if (issue) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Cannot import mod" message:issue preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    [list addObject:mod];
    [prefs() setObject:list forKey:modsKey];
    [self.tableView reloadData];
}
@end
UIViewController *nx_performance_screen(void) {
    return [[NxPerformance alloc] initWithStyle:UITableViewStyleInsetGrouped];
}
