// NivoVK — small AppKit building blocks shared by the Launcher and the panel
// Copyright 2026 Sercan Firat (Nivogli) · SPDX-License-Identifier: Apache-2.0
//
// Only system fonts, colours, symbols and controls, so both windows follow the user's appearance,
// accent colour, contrast and text settings without any code of our own.

#pragma once
#import <Cocoa/Cocoa.h>

__attribute__((unused)) static NSTextField *nuiLabel(NSString *text, CGFloat size, NSFontWeight weight, NSColor *color) {
  NSTextField *l = [NSTextField labelWithString:text ?: @""];
  l.font = [NSFont systemFontOfSize:size weight:weight];
  l.textColor = color ?: NSColor.labelColor;
  l.translatesAutoresizingMaskIntoConstraints = NO;
  return l;
}

__attribute__((unused)) static NSTextField *nuiCaption(NSString *text) {
  NSTextField *l = [NSTextField wrappingLabelWithString:text ?: @""];
  l.font = [NSFont systemFontOfSize:11];
  l.textColor = NSColor.secondaryLabelColor;
  l.selectable = NO;
  l.translatesAutoresizingMaskIntoConstraints = NO;
  [l setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  return l;
}

__attribute__((unused)) static NSImage *nuiSymbol(NSString *name, NSString *description) {
  return [NSImage imageWithSystemSymbolName:name accessibilityDescription:description];
}

// The square artwork in the shape and size of a Mac app icon (824 of 1024 points, rounded, soft shadow).
__attribute__((unused)) static NSImage *nuiAppIcon(NSString *path) {
  NSImage *art = path ? [[NSImage alloc] initWithContentsOfFile:path] : nil;
  if (!art) return nil;
  return [NSImage imageWithSize:NSMakeSize(512, 512) flipped:NO drawingHandler:^BOOL(NSRect r) {
    const CGFloat u = r.size.width / 1024;
    NSRect body = NSInsetRect(r, 100 * u, 100 * u);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:body xRadius:185 * u yRadius:185 * u];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *sh = [[NSShadow alloc] init];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.3];
    sh.shadowBlurRadius = 20 * u;
    sh.shadowOffset = NSMakeSize(0, -10 * u);
    [sh set];
    [NSColor.blackColor setFill];
    [shape fill];
    [NSGraphicsContext restoreGraphicsState];
    [NSGraphicsContext saveGraphicsState];
    [shape addClip];
    [art drawInRect:body];
    [NSGraphicsContext restoreGraphicsState];
    return YES;
  }];
}

__attribute__((unused)) static NSStackView *nuiStack(NSUserInterfaceLayoutOrientation o, CGFloat spacing, NSArray<NSView *> *views) {
  NSStackView *s = [NSStackView stackViewWithViews:views];
  s.orientation = o;
  s.spacing = spacing;
  s.alignment = o == NSUserInterfaceLayoutOrientationVertical ? NSLayoutAttributeLeading : NSLayoutAttributeCenterY;
  s.detachesHiddenViews = YES;
  s.translatesAutoresizingMaskIntoConstraints = NO;
  return s;
}

// The app menu every Mac app has: without it Cmd-Q, Cmd-W, Cmd-H and copy/paste do nothing.
__attribute__((unused)) static NSMenuItem *nuiItem(NSMenu *m, NSString *title, SEL action, NSString *key, NSEventModifierFlags mods, id target) {
  NSMenuItem *it = [m addItemWithTitle:title action:action keyEquivalent:key ?: @""];
  if (key.length) it.keyEquivalentModifierMask = mods;
  it.target = target;
  return it;
}

__attribute__((unused)) static NSMenu *nuiSubmenu(NSMenu *bar, NSString *title) {
  NSMenuItem *holder = [bar addItemWithTitle:title action:nil keyEquivalent:@""];
  NSMenu *m = [[NSMenu alloc] initWithTitle:title];
  holder.submenu = m;
  return m;
}

__attribute__((unused)) static void nuiAddEditMenu(NSMenu *bar) {
  NSMenu *m = nuiSubmenu(bar, @"Edit");
  const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
  nuiItem(m, @"Undo", @selector(undo:), @"z", cmd, nil);
  nuiItem(m, @"Redo", @selector(redo:), @"z", cmd | NSEventModifierFlagShift, nil);
  [m addItem:NSMenuItem.separatorItem];
  nuiItem(m, @"Cut", @selector(cut:), @"x", cmd, nil);
  nuiItem(m, @"Copy", @selector(copy:), @"c", cmd, nil);
  nuiItem(m, @"Paste", @selector(paste:), @"v", cmd, nil);
  nuiItem(m, @"Select All", @selector(selectAll:), @"a", cmd, nil);
}

__attribute__((unused)) static void nuiAddHideItems(NSMenu *m) {
  const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
  nuiItem(m, @"Hide NivoVK", @selector(hide:), @"h", cmd, NSApp);
  nuiItem(m, @"Hide Others", @selector(hideOtherApplications:), @"h", cmd | NSEventModifierFlagOption, NSApp);
  nuiItem(m, @"Show All", @selector(unhideAllApplications:), nil, 0, NSApp);
}

// Shared reasons for why a feature didn't run, used identically in the Launcher and Control Panel.
__attribute__((unused)) static NSString *nuiFgWhyText(NSString *code) {
  if ([code isEqualToString:@"noupscale"]) return @"No DLSS seen. Turn DLSS on in the game's settings, if it has it.";
  return nil;
}

__attribute__((unused)) static NSString *nuiAneWhyText(NSString *code) {
  if ([code isEqualToString:@"metal3"]) return @"This game's graphics aren't supported yet.";
  if ([code isEqualToString:@"failed"]) return @"Could not be loaded.";
  return nil;
}
