using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.App.Services;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckWorkspaceTabCycleAsync(MainWindow window, string output)
    {
        var folder = Directory.CreateDirectory(Path.Combine(output, "tab-cycle-project")).FullName;
        var main = Path.Combine(folder, "main.tex");
        var one = Path.Combine(folder, "one.tex");
        var two = Path.Combine(folder, "two.tex");
        File.WriteAllText(main, "\\documentclass{article}\n\\begin{document}\n\\input{one}\\input{two}\n\\end{document}");
        File.WriteAllText(one, "Part one.");
        File.WriteAllText(two, "Part two.");
        var book = AiStorage.Load(main);
        var aiId = book.Active.Id;
        const string draft = "等待提交的独立草稿";
        book.Active.Draft = draft;
        AiStorage.Save(main, book);
        var aiKey = TabWorkspace.AiConversationKey(aiId);
        ProjectReadingStore.Save(main, new ProjectReadingState
        {
            LeftTabs = [main, two, aiKey], LeftActive = aiKey,
            RightTabs = [one, TabWorkspace.PreviewKey], RightActive = one
        });

        await CallAsync(window, "OpenAsync", main);
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        var ai = (AiPanel)Field(window, "_aiPanel")!;
        await Flush();

        var left = (LatexEditor)window.FindName("LeftEditor");
        var right = (LatexEditor)window.FindName("RightEditor");
        var composer = (TextBox)ai.FindName("Composer");
        var hwnd = new WindowInteropHelper(window).Handle;
        window.Activate();
        composer.Focus();
        Check(composer.IsKeyboardFocused && tabs.FocusedSide == TabSide.Left, "Keyboard focus in the AI composer must select its own group");

        await PressTab(false, TabSide.Left, main, one);
        Check(left.TextArea.IsKeyboardFocused, $"Cycling to source must focus the editor. Actual focus: {Keyboard.FocusedElement}; editor attached: {PresentationSource.FromVisual(left.TextArea) is not null}; visible: {left.TextArea.IsVisible}; window active: {window.IsActive}");
        await PressTab(false, TabSide.Left, two, one);
        left.Document.Insert(left.Document.TextLength, " An unsaved edit.");
        await PressTab(false, TabSide.Left, aiKey, one);
        Check(Keyboard.FocusedElement is Button { Tag: var key } && Equals(key, aiKey), "Cycling to AI must keep keyboard focus in its group");
        Check(composer.Text == draft, "Switching tabs discarded the AI draft");
        await PressTab(true, TabSide.Left, two, one);
        Check(left.Text.EndsWith(" An unsaved edit.", StringComparison.Ordinal), "Switching tabs replaced the dirty source buffer");
        left.Undo();
        await PressTab(true, TabSide.Left, main, one);
        await PressTab(true, TabSide.Left, aiKey, one);
        Capture(window, Path.Combine(output, "same-pane-ai-cycle.png"));

        right.TextArea.Focus();
        Check(right.TextArea.IsKeyboardFocused && tabs.FocusedSide == TabSide.Right, "Focusing the right editor must switch the keyboard group");
        await PressTab(false, TabSide.Right, TabWorkspace.PreviewKey, aiKey);
        Check(Keyboard.FocusedElement is Button { Tag: var preview } && Equals(preview, TabWorkspace.PreviewKey), "Cycling to PDF must keep keyboard focus in its group");
        await PressTab(false, TabSide.Right, one, aiKey);
        await PressTab(true, TabSide.Right, TabWorkspace.PreviewKey, aiKey);
        Invoke(window, "CloseTabs", one, TabCloseScope.This);
        await Flush();
        await PressTab(false, TabSide.Right, TabWorkspace.PreviewKey, aiKey);

        var secondMain = Path.Combine(folder, "second-main.tex");
        File.WriteAllText(secondMain, "\\documentclass{article}\n\\begin{document}\nIndependent PDF.\n\\end{document}");
        await CallAsync(window, "OpenProjectEntryAsync", secondMain, false, true, true);
        var secondPreview = TabWorkspace.PreviewKeyFor(secondMain);
        Invoke(window, "CreatePreviewDock", TabWorkspace.PreviewKey, Dock.Bottom);
        var dock = tabs.ExtraGroups.Single();
        Invoke(window, "MoveWorkspaceTab", secondPreview, dock, int.MaxValue, false);
        if (Field(window, "_entryPreviewSwitch") is Task pending) await pending;
        await Flush();
        var strip = (EditorTabStrip)Invoke(window, "GroupStrip", dock)!;
        var secondTitle = Descendants<Button>(strip).Single(button => Equals(button.Tag, secondPreview) && button.Content is TextBlock);
        Check(secondTitle.Focus(), "Could not focus the second preview in the docked group");
        await PressTab(false, dock, TabWorkspace.PreviewKey, aiKey);
        await PressTab(true, dock, secondPreview, aiKey);
        Console.WriteLine("PASS: native Ctrl+Tab and Ctrl+Shift+Tab cycle only within the focused group, retain source and AI drafts, and handle single-tab groups.");

        static void Check(bool condition, string failure)
        {
            if (!condition) throw new InvalidOperationException(failure);
        }

        async Task Flush()
        {
            await window.Dispatcher.InvokeAsync(window.UpdateLayout, DispatcherPriority.ApplicationIdle);
        }

        async Task PressTab(bool backwards, TabSide side, string expected, string other)
        {
            var original = new byte[256];
            Check(GetKeyboardState(original) && GetFocus() == hwnd, "The fixture must have native keyboard focus before cycling");
            var modifiers = (byte[])original.Clone();
            modifiers[0x11] = modifiers[0xa2] = 128;
            if (backwards) modifiers[0x10] = modifiers[0xa0] = 128;
            try
            {
                Check(SetKeyboardState(modifiers), "Could not set Ctrl+Tab modifiers");
                Check(PostMessage(hwnd, 0x0100, 0x09, 0x000f0001), "Could not send Tab down");
                await Flush();
                Check(PostMessage(hwnd, 0x0101, 0x09, unchecked((int)0xc00f0001)), "Could not send Tab up");
                await Flush();
            }
            finally { SetKeyboardState(original); }
            Check(tabs.FocusedSide == side && tabs.Active(side) == expected
                && tabs.Active(side == TabSide.Left ? TabSide.Right : TabSide.Left) == other,
                $"Tab cycling landed on {tabs.FocusedSide}/{tabs.FocusedTab} instead of {side}/{expected} or changed the inactive group");
        }
    }
}
