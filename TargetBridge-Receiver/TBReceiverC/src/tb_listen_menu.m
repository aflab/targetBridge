#import <AppKit/AppKit.h>
#include "tb_listen_menu.h"
#include "net.h"
#include "tb_i18n.h"

#include <stdio.h>
#include <string.h>

static NSMenuItem *g_listen_menu_item = nil;
static char g_current[IFNAMSIZ_TB] = "";
static int g_enabled = 1;
static char g_choice[IFNAMSIZ_TB] = "";
static int g_has_choice = 0;

@interface TBListenMenuController : NSObject <NSMenuDelegate>
@end

@implementation TBListenMenuController

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];

    NSMenuItem *all = [[NSMenuItem alloc]
        initWithTitle:[NSString stringWithUTF8String:tb_i18n_get("receiver.listen.all")]
               action:@selector(choose:)
        keyEquivalent:@""];
    all.target = self;
    all.representedObject = @"";
    all.state = g_current[0] == '\0' ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:all];
    [menu addItem:[NSMenuItem separatorItem]];

    char names[16][IFNAMSIZ_TB];
    const int count = tb_net_list_ipv4_interfaces(names, 16);
    int current_listed = g_current[0] == '\0';
    for (int i = 0; i < count; i++) {
        char ip[64];
        if (tb_net_get_interface_ipv4(names[i], ip, sizeof(ip)) != 0) ip[0] = '\0';
        NSString *title = [NSString stringWithFormat:@"%s  ·  %s", names[i], ip];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(choose:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = [NSString stringWithUTF8String:names[i]];
        if (strcmp(names[i], g_current) == 0) {
            item.state = NSControlStateValueOn;
            current_listed = 1;
        }
        [menu addItem:item];
    }
    /* Keep a chosen interface visible while it is down or unplugged. */
    if (!current_listed) {
        NSString *title = [NSString stringWithFormat:@"%s  ·  %s", g_current,
                           tb_i18n_get("receiver.listen.unavailable")];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(choose:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = [NSString stringWithUTF8String:g_current];
        item.state = NSControlStateValueOn;
        [menu addItem:item];
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    (void)item;
    return g_enabled ? YES : NO;
}

- (void)choose:(NSMenuItem *)item {
    NSString *name = item.representedObject;
    snprintf(g_choice, sizeof(g_choice), "%s", name ? name.UTF8String : "");
    g_has_choice = 1;
}

@end

static TBListenMenuController *g_controller = nil;

static NSString *tb_listen_menu_title(void) {
    return [NSString stringWithUTF8String:tb_i18n_get("receiver.menu.network_interface")];
}

void tb_listen_menu_install(void) {
    @autoreleasepool {
        NSMenu *main_menu = NSApp.mainMenu;
        if (!main_menu || g_listen_menu_item) return;
        g_controller = [TBListenMenuController new];
        NSMenu *menu = [[NSMenu alloc] initWithTitle:tb_listen_menu_title()];
        menu.delegate = g_controller;
        menu.autoenablesItems = YES;
        g_listen_menu_item = [[NSMenuItem alloc] initWithTitle:tb_listen_menu_title() action:nil keyEquivalent:@""];
        g_listen_menu_item.submenu = menu;
        /* After the application menu, before SDL's Window menu. */
        const NSInteger index = main_menu.numberOfItems > 0 ? 1 : 0;
        [main_menu insertItem:g_listen_menu_item atIndex:index];
    }
}

void tb_listen_menu_update(const char *current_interface, int enabled) {
    snprintf(g_current, sizeof(g_current), "%s", current_interface ? current_interface : "");
    g_enabled = enabled ? 1 : 0;
    if (g_listen_menu_item) {
        NSString *title = tb_listen_menu_title();
        if (![g_listen_menu_item.title isEqualToString:title]) {
            g_listen_menu_item.title = title;
            g_listen_menu_item.submenu.title = title;
        }
    }
}

int tb_listen_menu_take_choice(char *out, unsigned long out_size) {
    if (!g_has_choice || !out || out_size == 0) return 0;
    g_has_choice = 0;
    snprintf(out, out_size, "%s", g_choice);
    return 1;
}
