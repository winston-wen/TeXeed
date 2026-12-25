using TeXeed.Core;

namespace TeXeed.Tests;

public static class TabWorkspaceTests
{
    public static void Run()
    {
        var tabs = new TabWorkspace(); tabs.Reset("main.tex"); tabs.Open("one.tex");
        Check.Equal(TabSide.Left, tabs.Owner("one.tex")!.Value);
        Check.Equal("main.tex", tabs.Adjacent(TabSide.Left, backwards: false)!);
        Check.True(tabs.Adjacent(TabSide.Right, backwards: false) is null);
        tabs.Move(TabWorkspace.PreviewKey, TabSide.Left);
        Check.True(!tabs.Has(TabSide.Right), "Moving the final tab closes its empty pane");
        tabs.Split(TabWorkspace.PreviewKey, TabSide.Left);
        Check.True(tabs.Tabs(TabSide.Left).SequenceEqual(new[] { TabWorkspace.PreviewKey }));
        Check.True(tabs.Tabs(TabSide.Right).SequenceEqual(new[] { "main.tex", "one.tex" }), "A left-edge split preserves the other tabs on the right");
        tabs.Move("one.tex", TabSide.Left, 0);
        tabs.Close(TabWorkspace.PreviewKey, TabCloseRange.This);
        Check.True(tabs.Owner(TabWorkspace.PreviewKey) is null, "Primary preview can close");
        tabs.Open(TabWorkspace.PreviewKey); tabs.Move(TabWorkspace.PreviewKey, TabSide.Left);
        var closed = tabs.Close("one.tex", TabCloseRange.All); Check.Equal(2, closed.Count);
        Check.True(tabs.Owner(TabWorkspace.PreviewKey) is null, "Close all includes the preview");
        tabs.Open(TabWorkspace.PreviewKey); tabs.Move(TabWorkspace.PreviewKey, TabSide.Left);
        tabs.Move("main.tex", TabSide.Left); Check.True(!tabs.Has(TabSide.Right));
        tabs.Split(TabWorkspace.PreviewKey, TabSide.Right);
        Check.True(tabs.Tabs(TabSide.Right).SequenceEqual(new[] { TabWorkspace.PreviewKey }));
        tabs.Move("main.tex", TabSide.Right); Check.True(!tabs.Has(TabSide.Left));
        tabs.Open("new.tex"); Check.Equal(TabSide.Left, tabs.Owner("new.tex")!.Value);
        tabs.Close("main.tex", TabCloseRange.All); Check.True(tabs.Owner(TabWorkspace.PreviewKey) is null);
        tabs.Open(TabWorkspace.PreviewKey);
        Check.Equal(1, tabs.Tabs(TabSide.Right).Count);
        var first = TabWorkspace.AiConversationKey("first");
        var second = TabWorkspace.AiConversationKey("second");
        tabs.Open(first); tabs.Open(second); tabs.Open(first); tabs.Open(TabWorkspace.AiHistoryKey);
        Check.Equal(1, tabs.Tabs(TabSide.Right).Count(key => key == first));
        Check.True(!TabWorkspace.IsSource(first) && !TabWorkspace.IsSource(TabWorkspace.AiHistoryKey));
        Check.True(!tabs.Sources.Contains(first) && !tabs.Sources.Contains(TabWorkspace.AiHistoryKey));
        tabs.Move(first, TabSide.Left);
        Check.Equal(TabSide.Left, tabs.Owner(first)!.Value);
        Check.Equal(TabSide.Right, tabs.Owner(second)!.Value);
        tabs.Close(first, TabCloseRange.This);
        Check.True(tabs.Owner(second) is not null && tabs.Owner(TabWorkspace.AiHistoryKey) is not null);
        var renamed = new TabWorkspace(); renamed.Reset("old.tex"); renamed.Open("second.tex"); renamed.Move("old.tex", TabSide.Right, 0);
        var order = renamed.Tabs(TabSide.Right).ToArray(); var focus = renamed.FocusedSide;
        renamed.RenameSource("old.tex", "new.tex");
        Check.True(renamed.Owner("old.tex") is null && renamed.Owner("new.tex") == TabSide.Right && renamed.Active(TabSide.Right) == "new.tex" && renamed.FocusedSide == focus);
        Check.True(renamed.Tabs(TabSide.Right).SequenceEqual(order.Select(path => path == "old.tex" ? "new.tex" : path)));
        var extra = TabWorkspace.PreviewKeyFor("other.tex");
        Check.True(TabWorkspace.IsPreview(extra) && !TabWorkspace.IsSource(extra));
        Check.Equal(Path.GetFullPath("other.tex"), TabWorkspace.PreviewEntry(extra)!);
        tabs.Open(extra); Check.True(!tabs.Sources.Contains(extra) && tabs.Owner(extra) == TabSide.Right);
        tabs.RenamePreviewEntry("other.tex", "renamed.tex");
        var movedPreview = TabWorkspace.PreviewKeyFor("renamed.tex");
        Check.True(tabs.Owner(extra) is null && tabs.Owner(movedPreview) == TabSide.Right);
        tabs.Close(movedPreview, TabCloseRange.This);
        Check.True(tabs.Owner(movedPreview) is null && tabs.Owner(TabWorkspace.PreviewKey) is not null);
        var groups = new TabWorkspace(); groups.Reset("main.tex"); groups.Open(extra);
        var firstDock = groups.AddGroup(); var secondDock = groups.AddGroup();
        groups.Move(extra, firstDock); groups.Move(TabWorkspace.PreviewKey, secondDock);
        Check.True(groups.Owner(extra) == firstDock && groups.Owner(TabWorkspace.PreviewKey) == secondDock && groups.Has(TabSide.Left));
        groups.Move(extra, secondDock, 0);
        Check.True(!groups.Has(firstDock) && groups.Tabs(secondDock).SequenceEqual(new[] { extra, TabWorkspace.PreviewKey }));
        Check.True(groups.Adjacent(firstDock, backwards: true) is null);
        Check.Equal(TabWorkspace.PreviewKey, groups.Adjacent(secondDock, backwards: true)!);
        Check.Equal(TabWorkspace.PreviewKey, groups.Adjacent(secondDock, backwards: false)!);
        Check.Equal(extra, groups.Active(secondDock)!);
        groups.RemoveGroup(firstDock);
        Check.True(!groups.ExtraGroups.Contains(firstDock));
        groups.RenamePreviewEntry("other.tex", "renamed.tex");
        Check.True(groups.Owner(movedPreview) == secondDock);
        groups.Close(movedPreview, TabCloseRange.This);
        Check.True(groups.Owner(movedPreview) is null && groups.Owner(TabWorkspace.PreviewKey) == secondDock);
        groups.Reset("next.tex");
        Check.True(!groups.ExtraGroups.Any() && groups.Owner(TabWorkspace.PreviewKey) == TabSide.Right);
        Console.WriteLine("PASS: source-left defaults, closable preview, reorder/move/rename, edge splitting, empty-pane collapse and scoped bulk close");
    }
}
