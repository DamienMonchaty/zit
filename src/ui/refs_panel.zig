const std = @import("std");
const dvui = @import("dvui");
const style = @import("style.zig");
const git = @import("../git/git.zig");
const window_chrome = @import("window_chrome.zig");
const graph_view = @import("graph_view.zig");
const diff_view = @import("diff_view.zig");
const rebase_view = @import("rebase_view.zig");
const commit_view = @import("commit_view.zig");
const pr_editor = @import("pr_editor.zig");
const dialog_views = @import("dialog_views.zig");
const github_actions = @import("../github/github_actions.zig");
const github_connect = @import("../github/github_connect.zig");
const app = @import("../main.zig");

// === Left: refs ===

/// The left panel. Each view brings its own: the branches for the history,
/// the changed files for a diff, the conflicts for a merge.
pub fn sidebarPane() void {
    var panel = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .both,
        .background = true,
        .color_fill = .{ .color = style.surface() },
        .border = .{ .w = 1 },
        .color_border = .{ .color = style.border() },
        .padding = dvui.Rect.all(0),
        .margin = dvui.Rect.all(0),
    });
    defer panel.deinit();

    // A merge or rebase under way: what is left of it first, the branches
    // after — it is the one thing to finish before anything else.
    if (app.active_view == .graph and app.history != null and app.history.?.state != .none) mergeSidebar();
    refsSidebar();
}

/// One line of small capitals over a list.
fn sidebarLabel(src: std.builtin.SourceLocation, caption: []const u8, count: ?usize) void {
    var row = dvui.box(src, .{ .dir = .horizontal }, .{
        .expand = .horizontal,
        .background = false,
        .padding = .{
            .x = style.space.lg,
            .y = style.space.sm,
            .w = style.space.lg,
            .h = style.space.xs,
        },
    });
    defer row.deinit();

    dvui.label(@src(), "{s}", .{caption}, .{
        .font = style.section(),
        .color_text = .{ .color = style.textFaint() },
        .gravity_y = 0.5,
        .padding = dvui.Rect.all(0),
    });

    const n = count orelse return;

    _ = dvui.spacer(@src(), .{ .expand = .horizontal });

    dvui.label(@src(), "{d}", .{n}, .{
        .font = style.tiny(),
        .color_text = .{ .color = style.textFaint() },
        .gravity_y = 0.5,
        .padding = dvui.Rect.all(0),
    });
}

/// History view: branches, remotes, stashes, tags.
fn refsSidebar() void {
    // A filter over the branches and tags: in a repository with a hundred of
    // them it is how anything is found, as in the "Branches:" menu.
    _ = dialog_views.searchField(@src(), &rebase_view.sidebar_filter, "Filter branches and tags…", "sidebar_filter", .{ .x = style.space.md, .y = style.space.sm, .w = style.space.md, .h = style.space.sm });

    var scroll = dvui.scrollArea(@src(), .{ .scroll_info = &side_scroll }, .{
        .expand = .both,
        .background = false,
        .padding = dvui.Rect.all(0),
        // Only the height the window leaves: dvui asks for all of its
        // content, and every section open pushed the status bar out of it.
        .max_size_content = .height(0),
    });
    defer scroll.deinit();

    // Collected outside the loop: checking a branch out rebuilds the history
    // these refs point into.
    var chosen: ?git.Ref = null;

    const fill = openSectionFill();
    for (std.enums.values(diff_view.Section), 0..) |section, i| {
        const f = if (fill) |x| (if (x.section == section) x.height else null) else null;
        if (rebase_view.sidebarSection(@src(), section, i, f)) |ref| chosen = ref;
    }

    if (chosen) |ref| github_actions.checkout(ref);
}

var side_scroll: dvui.ScrollInfo = .{};

/// One section open and the rest folded: that one's list takes the height
/// the headers leave, so the folded ones below it sit at the sidebar's
/// bottom rather than straight under a short list. Null otherwise, and
/// while filtering — that opens the sections it searches. Sized on the
/// height the sidebar had last frame.
fn openSectionFill() ?struct { section: diff_view.Section, height: f32 } {
    if (rebase_view.sidebarFiltering() or side_scroll.viewport.h <= 0) return null;
    var open: ?diff_view.Section = null;
    var headers: f32 = 0;
    for (std.enums.values(diff_view.Section)) |section| {
        if (!rebase_view.sectionListed(section)) continue;
        headers += commit_view.SECTION_HEAD_H;
        if (diff_view.section_collapsed[@backingInt(section)]) continue;
        if (open != null) return null;
        open = section;
    }
    const section = open orelse return null;
    // An empty one says so on a line of its own, with no list to stretch.
    if (rebase_view.sectionCount(section) == 0) return null;
    // A pixel short, so rounding never brings the sidebar's scroll bar up.
    return .{ .section = section, .height = side_scroll.viewport.h - headers - 1 };
}

/// A merge or rebase under way, over the branches: what it is, how much is
/// left, and the way on — continue, skip, or abort.
fn mergeSidebar() void {
    const w = app.work orelse return;
    const pending = dialog_views.conflictCount();

    var card = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .horizontal,
        .background = true,
        .color_fill = .{ .color = style.surfaceRaised() },
        .corners = style.radius.input,
        .padding = dvui.Rect.all(style.space.md),
        .margin = .{ .x = style.space.md, .y = style.space.md, .w = style.space.md, .h = style.space.sm },
    });
    defer card.deinit();

    if (pending > 0) {
        dvui.label(@src(), "{d} conflicted file{s}", .{ pending, window_chrome.plural(pending) }, .{
            .font = style.bodyBold(),
            .color_text = .{ .color = style.text() },
            .padding = dvui.Rect.all(0),
            .margin = .{ .h = style.space.xs },
        });
    } else {
        dvui.label(@src(), "Every conflict is resolved", .{}, .{
            .font = style.bodyBold(),
            .color_text = .{ .color = style.success() },
            .padding = dvui.Rect.all(0),
        });
        if (github_connect.canContinue()) dvui.label(@src(), "Continue from the bar above — Ctrl+Enter", .{}, .{
            .font = style.small(),
            .color_text = .{ .color = style.textMuted() },
            .margin = .{ .y = style.space.xs },
            .padding = dvui.Rect.all(0),
        });
    }

    // Each one a click away: the list the resolving goes down.
    for (w.unstaged, 0..) |change, i| {
        if (change.status != .conflicted) continue;
        conflictFileRow(i, change.path);
    }
}

/// A conflicted file in the sidebar's card: lit while it is the one open.
fn conflictFileRow(id: usize, path: []const u8) void {
    const open = github_connect.viewingConflict() and std.mem.eql(u8, app.selected_path.items, path);
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{
        .id_extra = id,
        .tag = dialog_views.frameTag("conflict_file", path),
        .expand = .horizontal,
        .background = true,
        .color_fill = .{ .color = if (open) style.accentDim() else style.surfaceRaised() },
        .color_fill_hover = .{ .color = if (open) style.accentDim() else style.rowHover() },
        .corners = style.radius.input,
        .margin = .{ .y = 2 },
        .padding = .{ .x = style.space.sm, .y = 5, .w = style.space.sm, .h = 5 },
    });
    defer bw.deinit();
    bw.processEvents();
    bw.drawBackground();
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .background = false });
        defer row.deinit();
        dvui.icon(@src(), "conflict_icon", dvui.entypo.warning, .{ .fill_color = .{ .color = style.get().yellow } }, .{
            .min_size_content = .{ .w = 11, .h = 11 },
            .gravity_y = 0.5,
            .margin = .{ .w = style.space.sm },
        });
        var buf: [rebase_view.MAX_SHOWN_LINE]u8 = undefined;
        dvui.label(@src(), "{s}", .{graph_view.fitText(&buf, path, style.small(), 170)}, .{
            .font = style.small(),
            .color_text = .{ .color = if (open) style.accent() else style.text() },
            .gravity_y = 0.5,
            .padding = dvui.Rect.all(0),
        });
    }
    if (bw.clicked()) app.selectChange(path, .unstaged);
}

/// The sidebar's width that shows every name in its open sections whole:
/// branches, remotes and their branches, tags, worktrees, and the section
/// titles. Stash messages and request titles are sentences, cut as before.
/// Room is kept for what a line ends with — a pin, ahead and behind. Never
/// so wide that the content beside it, `body_w` wide with it, drops under
/// the width where the commit panel folds away.
pub fn fittedWidth(body_w: f32) f32 {
    const font = style.small();
    var widest: f32 = 0;
    for (std.enums.values(diff_view.Section)) |section| {
        widest = @max(widest, style.smallBold().textSize(section.title()).w);
    }
    if (app.history) |h| {
        for (std.enums.values(diff_view.Section)) |section| {
            if (diff_view.section_collapsed[@backingInt(section)] and !rebase_view.sidebarFiltering()) continue;
            switch (section) {
                .remotes => {
                    for (h.remotes) |r| widest = @max(widest, font.textSize(r.name).w);
                    for (h.refs) |ref| if (ref.kind == .remote and rebase_view.sidebarMatches(ref.name)) {
                        widest = @max(widest, rebase_view.SIDE_NEST + font.textSize(github_actions.splitRemoteRef(ref.name).branch).w);
                    };
                },
                .worktrees => for (h.worktrees) |wt| {
                    widest = @max(widest, font.textSize(wt.name).w);
                },
                else => if (section.refKind()) |kind| for (h.refs) |ref| {
                    if (ref.kind != kind or !rebase_view.sidebarMatches(ref.name)) continue;
                    const f = if (ref.head) style.smallBold() else font;
                    widest = @max(widest, f.textSize(ref.name).w);
                },
            }
        }
    }
    // The line's icon before the name, what it ends with after.
    const tail: f32 = 11 + style.space.sm + 56;
    return @min(rebase_view.SIDE_TEXT_X + widest + tail + rebase_view.SIDE_RIGHT, body_w - pr_editor.DETAIL_FOLD_W - 1);
}
