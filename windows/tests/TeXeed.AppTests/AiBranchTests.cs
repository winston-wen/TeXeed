using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckAiBranchesAsync(MainWindow owner, string output)
    {
        var mathHome = Path.Combine(AiStorage.Home, "math-svg");
        if (Environment.GetEnvironmentVariable("TEXEED_BRANCH_REAL_TEX") == "1")
        {
            if (Directory.Exists(mathHome) && Directory.EnumerateFiles(mathHome, "*.svg").Any())
                throw new Exception("Real formula regression requires a fresh isolated cache");
            Console.WriteLine("Branch formulas: using a fresh cache and the real TeX engine.");
        }
        else
        {
            var root = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "../../../../../../"));
            var fixtureHome = Path.Combine(root, "tests", "TeXeed.AppTests", "Fixtures", "branch-formulas");
            Directory.CreateDirectory(mathHome);
            foreach (var (file, source, display) in new[] { ("inline-a-plus-b.svg", "a+b", false), ("display-a-plus-b.svg", "a+b", true), ("inline-absolute-x.svg", "|x|", false) })
            {
                var fixture = Path.Combine(fixtureHome, file);
                if (ChatSvg.Read(fixture).Geometry.IsEmpty()) throw new Exception("Branch formula SVG fixture is empty: " + file);
                File.Copy(fixture, Path.Combine(mathHome, ChatTexRenderer.CacheFileName(source, display)), overwrite: true);
            }
            Console.WriteLine("Branch formulas: using TeX-generated SVG fixtures in the isolated cache.");
        }
        static IEnumerable<Paragraph> Paragraphs(BlockCollection blocks) => blocks.SelectMany(block => block switch { Paragraph p => [p], Section s => Paragraphs(s.Blocks), _ => [] });
        var graphVertices = new[] { new AiRelationVertex("a", "A"), new AiRelationVertex("b", "B"), new AiRelationVertex("c", "C"), new AiRelationVertex("d", "D"), new AiRelationVertex("unrelated", "Unrelated") };
        var graphEdges = new[] { new AiRelationEdge("a", "b"), new AiRelationEdge("b", "c"), new AiRelationEdge("c", "a"), new AiRelationEdge("a", "d"), new AiRelationEdge("b", "d"), new AiRelationEdge("a", "a"), new AiRelationEdge("a", "d"), new AiRelationEdge("d", "a") };
        var graphLayout = AiRelationGraphLayout.Build(graphVertices, graphEdges, "c");
        if (graphLayout.Nodes.Count != 4 || graphLayout.Edges.Count != 8 || graphLayout.Nodes.Any(n => n.Vertex.Id == "unrelated")) throw new Exception("Graph lost a cycle, shared descendant, or component boundary");
        var routes = AiRelationGraphLayout.Routes(graphLayout.Edges);
        if (!routes.Where(r => r.Edge.From == "a" && r.Edge.To == "d" || r.Edge.From == "d" && r.Edge.To == "a").Select(r => r.Lane).SequenceEqual([0, 1, 2]) || !routes.Any(r => r.Edge.From == "a" && r.Edge.To == "a")) throw new Exception("Parallel, opposite, or self-loop edges were not preserved as distinct directed routes");
        if (graphLayout.Nodes.Select(n => n.Vertex.Id).Distinct().Count() != 4 || graphLayout.Nodes.Select(n => n.Bounds.Y).Distinct().Count() != 4) throw new Exception("Graph produced duplicate or overlapping nodes");
        string? graphOpened = null; var graphControl = new AiConversationGraph(graphVertices, graphEdges, "c", id => graphOpened = id);
        if (graphControl.ActivateAt(new Point(0, 0), 2) || graphOpened is not null) throw new Exception("Graph opened a node from blank space");
        var nodeBounds = graphControl.Layout.Nodes.Single(n => n.Vertex.Id == "d").Bounds;
        if (!graphControl.ActivateAt(new Point(nodeBounds.X + 4, nodeBounds.Y + 4), 2) || graphOpened != "d") throw new Exception("Graph double click did not open the chosen node");
        var cycleWindow = new Window { Owner = owner, Content = new ScrollViewer { Content = graphControl, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, Width = 540, Height = 500 };
        cycleWindow.Show(); cycleWindow.UpdateLayout();
        var graphRevision = graphControl.SceneRevision;
        graphControl.ActivateAt(new Point(nodeBounds.X + 4, nodeBounds.Y + 4), 1); cycleWindow.UpdateLayout();
        if (graphRevision == 0 || graphControl.SceneRevision != graphRevision) throw new Exception("Selecting a node rebuilt the static graph drawing");
        Capture(cycleWindow, Path.Combine(output, "branch-graph-cycles.png")); cycleWindow.Close();
        var stressVertices = Enumerable.Range(0, 501).Select(i => new AiRelationVertex("stress-" + i, new string('长', 80) + i)).ToArray();
        var stressEdges = stressVertices.Skip(1).Select(v => new AiRelationEdge("stress-0", v.Id)).ToArray();
        var stressGraph = new AiConversationGraph(stressVertices, stressEdges, "stress-0", _ => { });
        var stressScroll = new ScrollViewer { Content = stressGraph, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var stressWindow = new Window { Owner = owner, Content = stressScroll, Width = 540, Height = 500 };
        stressWindow.Show(); stressWindow.UpdateLayout(); await stressWindow.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle); stressWindow.UpdateLayout();
        if (stressGraph.RenderedNodeCount is < 1 or > 20 || stressGraph.FirstRenderedNodeId != "stress-0") throw new Exception("Graph drew wrong or offscreen nodes on first open");
        var initialScene = stressGraph.SceneRevision;
        stressScroll.ScrollToVerticalOffset(7800); stressWindow.UpdateLayout(); await stressWindow.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle); stressWindow.UpdateLayout();
        if (stressGraph.SceneRevision <= initialScene || stressGraph.RenderedNodeCount is < 1 or > 20 || stressGraph.FirstRenderedNodeId == "stress-0") throw new Exception("Scrolling did not update the visible graph efficiently");
        stressWindow.Close();
        var project = Path.Combine(output, "branches.tex");
        var panel = new AiPanel(new AiConnection(new AiFakeHandler()));
        panel.InitializeBranchUi();
        var host = new Window { Owner = owner, Content = panel, Width = 850, Height = 560 };
        host.Show();
        try
        {
            File.WriteAllText(project, @"\documentclass{article}\begin{document}Test\end{document}");
            await panel.SetProjectAsync(project);
            var book = (AiNotebook)Field(panel, "_book")!;
            var root = book.Active;
            ((TextBox)panel.FindName("Composer")).Text = "保留主会话草稿";
            root.Turns.Add(new AiTurn("问题", "# 标题\n\n这里是需要追问的内容。\n\n甲重复乙，丙重复丁。\n\n继续阅读。"));
            Invoke(panel, "RefreshTranscript"); host.UpdateLayout();
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var views = (Dictionary<string, AiTurnView>)Field(panel, "_turnViews")!;
            var view = views[root.Turns[0].Id].Answers.Single(); await view.RenderTask;
            var paragraph = Paragraphs(view.Document.Blocks).First(p => new TextRange(p.ContentStart, p.ContentEnd).Text.Contains("需要追问"));
            view.Selection.Select(paragraph.ContentStart, paragraph.ContentEnd);
            string? opened = null; panel.ConversationOpenRequested += (_, id) => opened = id;
            await panel.BranchFromSelectionAsync(view);
            var child = book.Conversations.Single(c => c.ParentConversationId == root.Id);
            if (opened != child.Id || child.InheritedTurns.Count != 1 || child.BranchAnchor is null || root.Draft != "保留主会话草稿") throw new Exception("Branch failed to preserve origin, context or draft");
            await panel.SelectConversationAsync(child.Id);
            var branchOrigin = child.Entries.Single();
            if (branchOrigin.AnswerAnchor != child.BranchAnchor || !branchOrigin.ReferenceSelected || branchOrigin.CanRemoveReference ||
                !AiSessionExcerptReferences.IsPendingReference(child, branchOrigin) ||
                !AiSessionExcerptReferences.TryRead(branchOrigin, out var originInfo) || originInfo?.SourceConversationId != root.Id)
                throw new Exception("New branch did not expose a protected, selected source reference");
            child.LastSentAt = DateTimeOffset.Now;
            if (AiSessionExcerptReferences.IsPendingReference(child, branchOrigin))
                throw new Exception("A checkpointed first message still exposes the origin as pending");
            child.LastSentAt = null;
            if (!AiSessionExcerptReferences.IsPendingReference(child, branchOrigin))
                throw new Exception("An uncommitted first message lost its pending source");
            host.UpdateLayout(); await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var originSurface = (ContentControl)panel.FindName("BranchOriginPreview");
            var originText = Descendants<MarkdownView>(originSurface).Single();
            await originText.RenderTask;
            var displayed = new TextRange(originText.Document.ContentStart, originText.Document.ContentEnd).Text;
            if (!originSurface.IsVisible || !displayed.Contains("这里是需要追问的内容。") || displayed.Contains("甲重复乙"))
                throw new Exception("An unsent branch must display only its selected source excerpt");
            Capture(host, Path.Combine(output, "branch-origin-preview.png"));
            AiConversation? previewNavigation = null;
            panel.BranchSourceRequested += (_, conversation) => previewNavigation = conversation;
            Descendants<Button>(originSurface).Single(button => Equals(button.Content, "返回原文"))
                .RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if (previewNavigation != child) throw new Exception("The source preview did not navigate back to its origin");
            var literalView = new MarkdownView { ChatMode = true,
                Markdown = "\\# 标记 1. 条目 \\`字面\\` `![示例](https://example.org/pic.png)`  \n换行与 $a+b$ 之后" };
            var literalWindow = new Window { Owner = host, Content = literalView, Width = 600, Height = 350 };
            literalWindow.Show(); literalWindow.UpdateLayout(); await literalView.RenderTask;
            literalView.Selection.Select(literalView.Document.ContentStart, literalView.Document.ContentEnd);
            var selectedParts = literalView.SelectedReferenceParts();
            if (!selectedParts.Any(part => part.Kind == "text" && part.Text.Contains("![示例](https://example.org/pic.png)")) ||
                !selectedParts.Any(part => part.Kind == "formula" && part.Text == "a+b") ||
                !selectedParts.Any(part => part.Kind == "text" && part.Text.Contains('\n')))
                throw new Exception("The selection did not retain literal text, line breaks and the inline formula separately");
            literalWindow.Close();
            var literalAnchor = child.BranchAnchor with { Quote = "选中文本", PreviewKind = null, PreviewSource = null, PreviewParts = selectedParts };
            var persistedAnchor = System.Text.Json.JsonSerializer.Deserialize<AiAnswerAnchor>(System.Text.Json.JsonSerializer.Serialize(literalAnchor));
            if (persistedAnchor?.PreviewParts is null || !persistedAnchor.PreviewParts.SequenceEqual(selectedParts))
                throw new Exception("A saved selection lost literal text or formula metadata");
            var literalBranch = new AiConversation { ParentConversationId = root.Id, BranchAnchor = persistedAnchor };
            book.Conversations.Add(literalBranch);
            await panel.SelectConversationAsync(literalBranch.Id); host.UpdateLayout();
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var literalPreview = Descendants<MarkdownView>(originSurface).Single();
            var literalDisplayed = literalPreview.CopySource(literalPreview.Document.ContentStart, literalPreview.Document.ContentEnd).Replace("\r\n", "\n");
            if (!literalDisplayed.Contains("# 标记 1. 条目 `字面` ![示例](https://example.org/pic.png)\n换行与 $a+b$ 之后") ||
                Descendants<MarkdownPicture>(literalPreview).Any() || Paragraphs(literalPreview.Document.Blocks).Any(p => p.Inlines.OfType<Hyperlink>().Any()))
                throw new Exception("A literal selection was parsed as Markdown or lost a line break");
            var literalFormula = Descendants<ChatFormula>(literalPreview).Single(); await literalFormula.RenderTask;
            if (literalFormula.Error is not null || literalFormula.SvgPath is not { } literalSvg || !File.Exists(literalSvg) || ChatSvg.Read(literalSvg).Geometry.IsEmpty())
                throw new Exception("The selected inline formula did not render: " + literalFormula.Error);
            literalBranch.BranchAnchor = literalAnchor with { PreviewParts = null, Quote = "![示例](https://example.org/pic.png)\n# 旧文字" };
            Invoke(panel, "RefreshTranscript"); host.UpdateLayout();
            var oldLiteral = Descendants<MarkdownView>(originSurface).Single();
            if (Descendants<MarkdownPicture>(oldLiteral).Any() || !oldLiteral.CopySource(oldLiteral.Document.ContentStart, oldLiteral.Document.ContentEnd).Contains("![示例](https://example.org/pic.png)"))
                throw new Exception("A legacy text selection was interpreted as an external image");
            var formulaAnchor = child.BranchAnchor with { Quote = "$$a+b$$", PreviewKind = "formula", PreviewSource = "a+b" };
            var formulaBranch = new AiConversation { ParentConversationId = root.Id, BranchAnchor = formulaAnchor, Draft = "公式草稿" };
            book.Conversations.Add(formulaBranch);
            await panel.SelectConversationAsync(formulaBranch.Id); host.UpdateLayout();
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var formulaView = Descendants<MarkdownView>(originSurface).Single(); await formulaView.RenderTask;
            if (!Descendants<ChatFormula>(formulaView).Any() || ((TextBox)panel.FindName("Composer")).Text != "公式草稿")
                throw new Exception("An unsent formula branch lost its rendered source or draft");
            var imagePath = Path.Combine(output, "branch-preview.png");
            using (var stream = File.Create(imagePath))
            {
                var bitmap = System.Windows.Media.Imaging.BitmapSource.Create(1, 1, 96, 96, System.Windows.Media.PixelFormats.Bgra32, null, new byte[] { 0, 0, 0, 255 }, 4);
                var encoder = new System.Windows.Media.Imaging.PngBitmapEncoder();
                encoder.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(bitmap)); encoder.Save(stream);
            }
            var mediaView = new MarkdownView { ChatMode = true, ImageBaseDirectory = output,
                Markdown = "![测试图](branch-preview.png)\n\n| 题号 | 数值 |\n| --- | --- |\n| `x_y` | $|x|$ |" };
            var mediaWindow = new Window { Owner = host, Content = mediaView, Width = 600, Height = 400 };
            mediaWindow.Show(); mediaWindow.UpdateLayout(); await mediaView.RenderTask;
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var selectedPicture = Descendants<MarkdownPicture>(mediaView).Single();
            selectedPicture.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, 0, MouseButton.Right)
                { RoutedEvent = UIElement.PreviewMouseRightButtonDownEvent });
            if (mediaView.SelectedReferenceImageUri() != new Uri(imagePath).AbsoluteUri)
                throw new Exception("Right-clicking an image did not capture its source URI");
            var tableScroll = Descendants<ScrollViewer>(mediaView).Single(scroll => scroll.Content is MarkdownView tableView && tableView.Document.Blocks.FirstBlock is Table);
            tableScroll.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, 0, MouseButton.Right)
                { RoutedEvent = UIElement.PreviewMouseRightButtonDownEvent });
            if (mediaView.SelectedReferenceTableMarkdown() is not null)
                throw new Exception("Pressing the right button selected the table before the button was released");
            tableScroll.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, 0, MouseButton.Right)
                { RoutedEvent = UIElement.PreviewMouseRightButtonUpEvent });
            var selectedTable = mediaView.SelectedReferenceTableMarkdown();
            if (selectedTable is null || !selectedTable.Contains("| 题号 | 数值 |") || !selectedTable.Contains("| `x_y` | $|x|$ |"))
                throw new Exception("Right-clicking a table did not capture its row and column structure");
            mediaWindow.Close();
            var imageAnchor = child.BranchAnchor with { Quote = "[图片] 测试图", PreviewKind = "image", PreviewSource = "测试图", PreviewImageUri = new Uri(imagePath).AbsoluteUri, PreviewParts = null };
            var imageBranch = new AiConversation { ParentConversationId = root.Id, BranchAnchor = imageAnchor };
            book.Conversations.Add(imageBranch);
            await panel.SelectConversationAsync(imageBranch.Id); host.UpdateLayout();
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var displayedPicture = Descendants<MarkdownPicture>(originSurface).Single();
            await displayedPicture.LoadTask;
            if (displayedPicture.SourceUri != new Uri(imagePath) || displayedPicture.Child is not Image)
                throw new Exception("An unsent image branch did not display its source image");
            imageBranch.BranchAnchor = imageAnchor with { PreviewImageUri = null };
            Invoke(panel, "RefreshTranscript"); host.UpdateLayout();
            var legacyImage = Descendants<MarkdownView>(originSurface).Single(); await legacyImage.RenderTask;
            if (!new TextRange(legacyImage.Document.ContentStart, legacyImage.Document.ContentEnd).Text.Contains("测试图"))
                throw new Exception("A legacy image branch without an image URI lost its source description");
            imageBranch.BranchAnchor = imageAnchor with { PreviewImageUri = null, PreviewKind = null, PreviewTableMarkdown = selectedTable };
            Invoke(panel, "RefreshTranscript"); host.UpdateLayout();
            var tablePreview = Descendants<MarkdownView>(originSurface).First(); await tablePreview.RenderTask;
            var renderedTable = Descendants<MarkdownView>(tablePreview).SingleOrDefault(view => view.Document.Blocks.FirstBlock is Table);
            if (renderedTable is null)
                throw new Exception("An unsent table branch did not render a table");
            var inlineFormula = Descendants<ChatFormula>(renderedTable).Single(); await inlineFormula.RenderTask;
            if (inlineFormula.Error is not null || inlineFormula.SvgPath is not { } tableSvg || !File.Exists(tableSvg) ||
                ChatSvg.Read(tableSvg).Geometry.IsEmpty() || !((System.Collections.ICollection)Field(renderedTable, "_inlineCodeSurfaces")!).Count.Equals(1))
                throw new Exception("An unsent table branch lost its inline formula or code formatting: " + inlineFormula.Error);
            await panel.SelectConversationAsync(child.Id);
            book.Conversations.Remove(formulaBranch); book.Conversations.Remove(imageBranch); book.Conversations.Remove(literalBranch);
            Invoke(panel, "RemoveReference", branchOrigin);
            if (!child.Entries.Contains(branchOrigin)) throw new Exception("Protected branch source was removed");
            var sentOrigin = AiPanel.SnapshotSelectedParts(branchOrigin, true, false, 1);
            panel.ConsumeSelectedParts(book, branchOrigin, true, false);
            if (!child.Entries.Contains(branchOrigin) || branchOrigin.ReferenceSelected || !AiSessionExcerptReferences.TryRead(sentOrigin, out _))
                throw new Exception("Sending discarded the branch source or its branchOrigin metadata");
            branchOrigin.ReferenceSelected = true;
            var other = new AiConversation { Title = "同标识的其他会话" };
            other.Turns.Add(root.Turns[0]); book.Conversations.Add(other);
            if (!AiSessionExcerptReferences.TryResolve(book, branchOrigin, out var foundSource, out _, out _) || foundSource != root)
                throw new Exception("Explicit source was ambiguous when a different conversation contained the same turn");
            book.Conversations.Remove(other);
            var restoredOld = new AiConversation { ParentConversationId = root.Id, BranchAnchor = child.BranchAnchor, BranchContextBefore = child.BranchContextBefore, BranchContextAfter = child.BranchContextAfter, Draft = "旧草稿" };
            restoredOld.Turns.Add(new AiTurn("旧问题", "旧回答"));
            if (AiSessionExcerptReferences.EnsureBranchOrigin(restoredOld) || restoredOld.Entries.Count != 0 || restoredOld.Draft != "旧草稿")
                throw new Exception("An already sent old branch acquired a pending source or lost its draft");
            var staleOrigin = AiSessionExcerptReferences.Create(root.Id, child.BranchAnchor!, null, null, protectOrigin: true);
            var normalReference = AiSessionExcerptReferences.Create(root.Id, child.BranchAnchor!, null, null);
            normalReference.Title = "追问出处";
            staleOrigin.Question = "保留用户批注";
            staleOrigin.Images.Add(new AiPastedImage("aW1hZ2U="));
            staleOrigin.Files.Add(new AiAttachedFile("note.txt", "text/plain", "bm90ZQ=="));
            staleOrigin.AdditionalData!["future-field"] = System.Text.Json.JsonSerializer.SerializeToElement("保留扩展数据");
            restoredOld.Entries.AddRange([staleOrigin, normalReference]);
            if (AiSessionExcerptReferences.IsPendingReference(restoredOld, staleOrigin) || !AiSessionExcerptReferences.IsPendingReference(restoredOld, normalReference))
                throw new Exception("An old branch origin remained pending or a normal reference was hidden");
            var loadedOld = System.Text.Json.JsonSerializer.Deserialize<AiConversation>(System.Text.Json.JsonSerializer.Serialize(restoredOld))!;
            var loadedOrigin = loadedOld.Entries.Single(entry => entry.Id == staleOrigin.Id);
            if (AiSessionExcerptReferences.EnsureBranchOrigin(loadedOld) || AiSessionExcerptReferences.IsPendingReference(loadedOld, loadedOrigin) ||
                loadedOrigin.Question != staleOrigin.Question || loadedOrigin.Images.Count != 1 || loadedOrigin.Files.Count != 1 ||
                loadedOrigin.AdditionalData?["future-field"].GetString() != "保留扩展数据" || loadedOld.Draft != "旧草稿")
                throw new Exception("Opening an old branch changed a source annotation, attachment, extension or draft");
            ((TextBox)panel.FindName("Composer")).Text = "保留追问草稿";
            child.Turns.Add(new AiTurn("继续问", "# 回答\n\n子会话中的追问内容。"));
            Invoke(panel, "Rebind"); Invoke(panel, "RefreshTranscript"); host.UpdateLayout();
            if (((ItemsControl)panel.FindName("Entries")).Items.Cast<object>().Contains(branchOrigin) ||
                !Equals(((Button)panel.FindName("EntriesButton")).Content, "引用 · 0"))
                throw new Exception("A sent branch origin remained in the reference menu or count");
            if (originSurface.IsVisible) throw new Exception("Source preview remained after the first message was sent");
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            views = (Dictionary<string, AiTurnView>)Field(panel, "_turnViews")!;
            var childView = views[child.Turns[0].Id].Answers.Single(); await childView.RenderTask;
            var childParagraph = Paragraphs(childView.Document.Blocks).First(p => new TextRange(p.ContentStart, p.ContentEnd).Text.Contains("子会话"));
            childView.Selection.Select(childParagraph.ContentStart, childParagraph.ContentEnd);
            await panel.BranchFromSelectionAsync(childView);
            var grandchild = book.Conversations.Single(c => c.ParentConversationId == child.Id);
            if (grandchild.InheritedTurns.Count != 2 || child.Draft != "保留追问草稿") throw new Exception("Nested branch lost inherited context or draft");
            await panel.SelectConversationAsync(root.Id); host.UpdateLayout();
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            if (!await panel.NavigateBranchSourceAsync(child.BranchAnchor!)) throw new Exception("Cannot return to branch origin");
            views = (Dictionary<string, AiTurnView>)Field(panel, "_turnViews")!;
            var rootView = views[root.Turns[0].Id].Answers.Single();
            await rootView.RenderTask; await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            if (!Descendants<Button>(rootView).Any(button => button.Content?.ToString()?.StartsWith("🗨️") == true)) throw new Exception("Branch link was not shown in source answer");
            Capture(host, Path.Combine(output, "branch-source-link.png"));
            var unrelated = new AiConversation { Title = "无关会话" }; book.Conversations.Add(unrelated);
            var tree = panel.CreateConversationRelations(id => opened = id);
            var graph = new Window { Owner = host, Content = tree, Width = 480, Height = 560 }; graph.Show(); await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            graph.UpdateLayout(); Capture(graph, Path.Combine(output, "branch-graph.png"));
            if (tree.Items.Count != 1) throw new Exception("Unrelated conversation appeared in the relationship tree");
            var rootNode = (TreeViewItem)tree.ItemContainerGenerator.ContainerFromIndex(0);
            rootNode.UpdateLayout();
            var childNode = (TreeViewItem)rootNode.ItemContainerGenerator.ContainerFromIndex(0);
            childNode.UpdateLayout();
            var grandchildNode = (TreeViewItem)childNode.ItemContainerGenerator.ContainerFromIndex(0);
            opened = null;
            tree.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left) { RoutedEvent = Control.MouseDoubleClickEvent });
            if (!graph.IsVisible || opened is not null) throw new Exception("Double-clicking graph background opened a conversation");
            tree.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left) { RoutedEvent = Control.MouseDoubleClickEvent, Source = grandchildNode });
            if (!graph.IsVisible || opened != grandchild.Id) throw new Exception("Double-clicking a graph node did not open its conversation");
            graph.Close();
            for (var i = 0; i < 30; i++) book.Conversations.Add(new AiConversation { Title = "追问 " + i, ParentConversationId = root.Id });
            tree = panel.CreateConversationRelations(id => opened = id);
            graph = new Window { Owner = host, Content = tree, Width = 480, Height = 560 }; graph.Show(); await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle); graph.UpdateLayout();
            rootNode = (TreeViewItem)tree.ItemContainerGenerator.ContainerFromIndex(0); rootNode.UpdateLayout();
            childNode = (TreeViewItem)rootNode.ItemContainerGenerator.ContainerFromIndex(0); childNode.UpdateLayout();
            grandchildNode = (TreeViewItem)childNode.ItemContainerGenerator.ContainerFromIndex(0);
            opened = null;
            tree.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left) { RoutedEvent = Control.MouseDoubleClickEvent, Source = grandchildNode });
            if (!graph.IsVisible || opened != grandchild.Id) throw new Exception("Virtualized graph did not open the nested conversation");
            graph.Close();
            var resumed = Paragraphs(rootView.Document.Blocks).First(p => new TextRange(p.ContentStart, p.ContentEnd).Text.Contains("继续阅读"));
            rootView.Selection.Select(resumed.ContentStart, resumed.ContentEnd);
            if (!rootView.GetAnnotationSelection().Quote.Contains("继续阅读")) throw new Exception("Branch link disrupted subsequent text selection");
            var duplicate = Paragraphs(rootView.Document.Blocks).First(p => new TextRange(p.ContentStart, p.ContentEnd).Text.Contains("甲重复乙"));
            var run = duplicate.Inlines.OfType<Run>().First(r => r.Text.Contains("甲重复乙"));
            var start = run.ContentStart.GetPositionAtOffset(run.Text.IndexOf("重复", StringComparison.Ordinal))!;
            rootView.Selection.Select(start, start.GetPositionAtOffset(2)!);
            await panel.BranchFromSelectionAsync(rootView);
            var repeatedBranch = book.Conversations.Last();
            if (repeatedBranch.BranchAnchor?.Quote != "重复" || !await panel.NavigateBranchSourceAsync(repeatedBranch.BranchAnchor, repeatedBranch.BranchContextBefore, repeatedBranch.BranchContextAfter)) throw new Exception("Repeated text could not be located using surrounding context");
            var heading = Paragraphs(rootView.Document.Blocks).First(p => p.Inlines.OfType<Hyperlink>().Any());
            heading.Inlines.OfType<Hyperlink>().First().RaiseEvent(new RoutedEventArgs(Hyperlink.ClickEvent));
            host.UpdateLayout();
            if (!await panel.NavigateBranchSourceAsync(child.BranchAnchor!, child.BranchContextBefore, child.BranchContextAfter)) throw new Exception("Could not reveal origin in collapsed section");
            await panel.SaveAsync();
            var restored = AiStorage.Load(project);
            if (restored.Conversations.Single(c => c.Id == grandchild.Id).InheritedTurns.Count != 2 || restored.Conversations.Single(c => c.Id == root.Id).Draft != "保留主会话草稿") throw new Exception("Reload lost branch context or draft");
            var restoredOrigin = restored.Conversations.Single(c => c.Id == child.Id).Entries.Single(e => AiSessionExcerptReferences.IsProtected(e));
            if (!restoredOrigin.ReferenceSelected || !AiSessionExcerptReferences.TryRead(restoredOrigin, out var restoredSource) || restoredSource?.SourceConversationId != root.Id)
                throw new Exception("Reload lost branch source metadata or the user's selection");
            await CallAsync(owner, "InitializeAiProjectAsync", project);
            ((FrameworkElement)owner.FindName("Welcome")).Visibility = Visibility.Collapsed;
            ((FrameworkElement)owner.FindName("Workspace")).Visibility = Visibility.Visible;
            Invoke(owner, "OpenAiRelations", child.Id); owner.UpdateLayout();
            var tabs = (TabWorkspace)Field(owner, "_workspaceTabs")!;
            var relationKey = TabWorkspace.AiRelationsKey(child.Id);
            if (tabs.FocusedTab != relationKey || TabWorkspace.IsSource(relationKey)) throw new Exception("Relations did not open in a workspace tab");
            var relationViews = (Dictionary<string, FrameworkElement>)Field(owner, "_aiRelationViews")!;
            if (!relationViews[relationKey].IsVisible || Application.Current.Windows.OfType<Window>().Any(w => w.Title == "会话关系")) throw new Exception("Relations opened as a separate window instead of a tab");
            var relationTree = Descendants<AiConversationGraph>(relationViews[relationKey]).Single();
            if (relationTree.Layout.Nodes.Any(n => n.Vertex.Id == unrelated.Id)) throw new Exception("Relations tab included an unrelated conversation");
            if (!relationTree.Layout.Nodes.Any(n => n.Vertex.Id == child.Id)) throw new Exception("Current conversation is absent from the relationship tab");
            Capture(owner, Path.Combine(output, "branch-tab.png"));
            await CallAsync(owner, "OpenAiConversationAsync", child.Id);
            var workspaceBook = ((AiWorkspaceStore)Field(owner, "_aiStore")!).Book;
            workspaceBook.Conversations.Add(new AiConversation { Title = "稍后新追问", ParentConversationId = child.Id });
            tabs.Select(tabs.Owner(relationKey)!.Value, relationKey);
            Invoke(owner, "RefreshWorkspaceViews"); owner.UpdateLayout();
            await owner.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            relationTree = Descendants<AiConversationGraph>(relationViews[relationKey]).Single();
            if (!relationTree.Layout.Nodes.Any(n => n.Vertex.Title == "稍后新追问")) throw new Exception("Returning to relations omitted a newly created branch");
            var buttons = Descendants<Button>(panel).Where(b => b.Content is string s && (s == "会话关系" || s == "↑ 上游会话" || s == "↓ 下游会话")).ToArray();
            if (buttons.Length != 3 || buttons.Select(b => b.TranslatePoint(new Point(0, b.ActualHeight / 2), panel).Y).Max() - buttons.Select(b => b.TranslatePoint(new Point(0, b.ActualHeight / 2), panel).Y).Min() > 0.5) throw new Exception("Navigation controls are not vertically aligned");
            if (buttons.Single(b => Equals(b.Content, "↑ 上游会话")).IsEnabled || !buttons.Single(b => Equals(b.Content, "↓ 下游会话")).IsEnabled) throw new Exception("Relationship navigation availability is incorrect");
            var childButton = buttons.Single(b => Equals(b.Content, "↓ 下游会话"));
            opened = null; childButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var childMenu = childButton.ContextMenu ?? throw new Exception("Child conversation menu was not created");
            if (opened is not null) throw new Exception("Opening the child menu unexpectedly navigated");
            var childItem = childMenu.Items.OfType<MenuItem>().Single(item => Equals(item.ToolTip, child.Title));
            childItem.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent)); childMenu.IsOpen = false;
            if (opened != child.Id) throw new Exception("Child navigation opened the wrong conversation");
            await panel.SelectConversationAsync(child.Id); host.UpdateLayout();
            AiConversation? origin = null; panel.BranchSourceRequested += (_, conversation) => origin = conversation;
            var parentButton = buttons.Single(b => Equals(b.Content, "↑ 上游会话"));
            if (!parentButton.IsEnabled) throw new Exception("Parent navigation was not enabled on a branch");
            parentButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if (origin?.Id != child.Id) throw new Exception("Parent navigation did not request this branch's source");
            Console.WriteLine("AI branches: nested context, origin navigation and reload passed.");
        }
        finally
        {
            await panel.StopAndSaveAsync();
            host.Content = null;
            panel.Dispose();
            host.Close();
        }
    }
}
