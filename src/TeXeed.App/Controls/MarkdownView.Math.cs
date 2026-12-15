using System.Text;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using Markdig.Extensions.CustomContainers;
using Markdig.Syntax;
using TeXeed.App.AI;

namespace TeXeed.App.Controls;

public sealed partial class MarkdownView
{
    private int _columnCount = 1;
    private ChatMath _math = new();
    private readonly Dictionary<string, Paragraph> _equations = [];
    private readonly Dictionary<string, TextPointer?> _annotationPointers = [];
    private readonly Dictionary<Inline, ChatMath.Token> _clipboardMath = [];
    private readonly List<(FrameworkElement Grid, int Columns)> _formulaWidths = [];
    private double _measuredWidth = double.NaN;
    private static double FormulaAvailableWidth(double width, int columns) => Math.Max(80, (width - 34) / columns - (columns > 1 ? 64 : 32));
    protected override Size MeasureOverride(Size availableSize)
    {
        // Size embedded formula rows BEFORE FlowDocument formats its paragraphs.
        // Binding every row to ActualWidth used to invalidate the whole document
        // after arrange, causing repeated bottomless formatting and scroll stalls.
        if (double.IsFinite(availableSize.Width) && availableSize.Width != _measuredWidth)
        {
            _measuredWidth = availableSize.Width;
            foreach (var (grid, columns) in _formulaWidths) grid.Width = FormulaAvailableWidth(_measuredWidth, columns);
            SizeMedia();
            foreach (var field in _formBlockWidths) field.Width = MediaWidth;
        }
        var measured = base.MeasureOverride(availableSize);
        return _renderPending ? new Size(measured.Width, Math.Max(measured.Height, _estimatedHeight)) : measured;
    }
    internal TextPointer? AnnotationPointer(string id, TeXeed.App.AI.AiAnswerAnchor anchor)
    {
        if (_annotationPointers.TryGetValue(id, out var cached)) return cached;
        var offset = anchor.TextOffset;
        TextPointer? result = null;
        if (offset < 0) result = LegacyAnnotationPointer(anchor.Offset);
        else for (var p = Document.ContentStart; p is not null && p.CompareTo(Document.ContentEnd) < 0;)
        {
            if (IsDecoration(p, out var paddingEnd)) { p = paddingEnd; continue; }
            if (EmbeddedTable(p) is { } table)
            {
                var length = table.Text.Length;
                if (offset < length) { result = table.View.AnnotationPointer(id, anchor with { TextOffset = offset }); break; }
                offset -= length; p = table.Block.ElementEnd; continue;
            }
            if (p.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.ElementStart &&
                SourceObject(p.GetAdjacentElement(LogicalDirection.Forward), out var source) is { } ui)
            {
                if (offset == source.Length) { result = ui.ElementEnd; break; }
                if (offset < source.Length) { result = p; break; }
                offset -= source.Length; p = ui.ElementEnd; continue;
            }
            if (p.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.Text)
            {
                var text = p.GetTextInRun(LogicalDirection.Forward);
                if (offset < text.Length) { result = p.GetPositionAtOffset(offset); break; }
                offset -= text.Length; p = p.GetPositionAtOffset(text.Length); continue;
            }
            if (p.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.ElementEnd && p.GetAdjacentElement(LogicalDirection.Forward) is Paragraph)
            { if (offset < Environment.NewLine.Length) { result = p; break; } offset -= Environment.NewLine.Length; }
            p = p.GetNextContextPosition(LogicalDirection.Forward);
        }
        _annotationPointers[id] = result;
        return result;
    }
    private void AddMathText(InlineCollection target, string text)
    {
        if (_math.Tokens.Count == 0 || !text.Contains(_math.Prefix, StringComparison.Ordinal))
        {
            AddEmojiText(target, text);
            return;
        }
        var offset = 0;
        foreach (Match match in Regex.Matches(text, Regex.Escape(_math.Prefix) + @"\d+END"))
        {
            AddEmojiText(target, text[offset..match.Index]);
            var token = _math.Tokens[match.Value];
            if (token.Reference is { } reference)
            {
                var frozen = (_tableOwner ?? this)._historicalEquations?.GetValueOrDefault(token.OriginalOffset);
                if (frozen?.Reference != reference) frozen = null;
                var number = frozen?.Caption ?? EquationNumber(reference);
                target.Add(frozen is not null || token.Parenthesize || AiEquationIndex.TrySplit(reference, out _, out _)
                    ? new EquationReference(this, reference, number, token.Parenthesize, frozen) : EquationLink(reference, number));
            }
            else target.Add(FormulaInline(token));
            offset = match.Index + match.Length;
        }
        AddEmojiText(target, text[offset..]);
    }
    private string EquationNumber(string reference)
    {
        var owner = _tableOwner ?? this;
        if (AiEquationIndex.TrySplit(reference, out _, out var key) && owner.EquationPanel is { } panel)
        {
            var target = panel.ResolveEquation(owner.EquationSource, reference, key, out var number);
            return target is null ? reference + " ?" : target.TurnId == owner.EquationSource?.Id ? target.Equation.Number! : $"{number}:{target.Equation.Number}";
        }
        var local = LocalEquationKey(reference);
        return RevisionEquationLabels?.GetValueOrDefault(local) ?? _math.Labels.GetValueOrDefault(local, reference + " ?");
    }
    internal string? RevisionEquationSegment { get; set; }
    private string LocalEquationKey(string reference)
    {
        var owner = _tableOwner ?? this;
        return AiEquationIndex.EffectiveKey(owner.EquationSource, reference, reference,
            owner.RevisionEquationSegment ?? (owner.DataContext as AiSegment)?.Id);
    }
    internal string ReferenceText(string label, bool parenthesize) =>
        parenthesize ? "(" + EquationNumber(label) + ")" : EquationNumber(label);
    private void AddEmojiText(InlineCollection target, string text)
    {
        if (!text.Any(c => char.IsSurrogate(c) || c is '\uFE0F' or '\u20E3'))
        { target.Add(MathRemainder(text)); return; }
        var plain = new StringBuilder();
        var group = new Span { Tag = EmojiSprite.Marker };
        foreach (var (value, emoji) in EmojiSprite.Split(text))
        {
            var image = emoji ? EmojiSprite.Create(value, FontSize) : null;
            if (image is null) { plain.Append(value); continue; }
            if (plain.Length > 0) { group.Inlines.Add(MathRemainder(plain.ToString())); plain.Clear(); }
            group.Inlines.Add(new InlineUIContainer(image) { Tag = value, BaselineAlignment = BaselineAlignment.TextBottom });
        }
        if (plain.Length > 0) group.Inlines.Add(MathRemainder(plain.ToString()));
        target.Add(group);
    }
    private Run MathRemainder(string text)
    {
        var run = new Run(text);
        if (_math.HasUnclosedMath && (text.Contains('$') || text.Contains(@"\(") || text.Contains(@"\[")))
        { run.FontFamily = new FontFamily("Consolas"); run.FontSize = 14; run.SetResourceReference(TextElement.BackgroundProperty, "PanelBackground"); }
        return run;
    }
    private Inline FormulaInline(ChatMath.Token token)
    {
        var asset = FormulaAsset?.Invoke(token.Source, token.Display);
        Span? group = null;
        var version = _renderVersion;
        ChatFormula? formula = null;
        void LoadedFormula()
        {
            if (version != _renderVersion) return;
            NotifyAsyncLayoutChanging();
            LayoutVersion++;
            if (group is not null && formula is not null) AddSlices(group, formula);
        }
        formula = new ChatFormula(token.Source, token.Display, LoadedFormula, asset);
        formula.SetValue(TextElement.FontSizeProperty, FontSize);
        if (!token.Display && UsesChatTypography && (formula.Asset is { } rendered
                ? rendered.InlineSlices.Count != 0 : ChatInlineBreaks.Positions(token.Source).Length != 0))
            group = new Span { Tag = token };
        var inline = new InlineUIContainer(formula)
            { BaselineAlignment = BaselineAlignment.Baseline, Tag = group is null ? "$" + token.Source + "$" : null };
        Inline owner = (Inline?)group ?? inline;
        _clipboardMath.Add(owner, token);
        EnableFormulaSelection(inline, owner);
        if (group is not null)
        {
            group.Inlines.Add(inline);
            AddSlices(group, formula);
        }
        return owner;
    }

    private void AddSlices(Span group, ChatFormula first) => AddSlices(group, first, FontSize, this);

    internal static void AddSlices(Span group, ChatFormula first, double fontSize, MarkdownView? selectionOwner = null)
    {
        if (first.Asset is not { InlineSlices.Count: > 1 } svg) return;
        first.SetInlineSlice(0);
        for (var i = 1; i < svg.InlineSlices.Count; i++)
        {
            var piece = new ChatFormula(first.Source, false, asset: svg);
            piece.SetValue(TextElement.FontSizeProperty, fontSize);
            piece.SetInlineSlice(i);
            var inline = new InlineUIContainer(piece) { BaselineAlignment = BaselineAlignment.Baseline };
            selectionOwner?.EnableFormulaSelection(inline, group);
            group.Inlines.Add(inline);
        }
    }

    private void EnableFormulaSelection(InlineUIContainer piece, Inline owner)
    {
        var formula = (ChatFormula)piece.Child;
        formula.Tag = piece;
        formula.PreviewMouseRightButtonDown += (_, _) =>
        {
            if (!SelectionContainsFormulaPiece(piece)) SelectBookmarkObject(owner);
        };
    }
    private Paragraph DisplayFormula(ChatMath.Token token)
    {
        var paragraph = new Paragraph { Margin = ChatMode ? new Thickness(0, 0, 0, ChatParagraphSpacing) : new Thickness(0, 12, 0, 18),
            Padding = ChatMode ? new Thickness(0) : new Thickness(8), LineHeight = double.NaN };
        var formula = new ChatFormula(token.Source, true, () => { NotifyAsyncLayoutChanging(); LayoutVersion++; }, FormulaAsset?.Invoke(token.Source, true));
        formula.SetValue(TextElement.FontSizeProperty, FontSize);
        var grid = new ChatFormulaRow(formula, token.Number, ChatMode ? Math.Max(0, 4 * FontSize - paragraph.Padding.Left) : 0, ChatMode);
        _formulaWidths.Add((grid, _columnCount));
        grid.Width = FormulaAvailableWidth(double.IsFinite(_measuredWidth) ? _measuredWidth : 0, _columnCount);
        var inline = new InlineUIContainer(grid) { Tag = "$$" + token.Source + (token.Label is null ? "" : @"\label{" + token.Label + "}") + @"\tag{" + token.Number + "}$$" };
        paragraph.Inlines.Add(inline);
        grid.PreviewMouseRightButtonDown += (_, _) => SelectBookmarkObject(inline);
        _clipboardMath.Add(inline, token);
        _equations.TryAdd(token.Label ?? "eq-" + token.Number, paragraph);
        _equations.TryAdd("eq-" + token.Number, paragraph);
        _bookmarkFormulas.TryAdd(token.PreparedOffset, paragraph);
        return paragraph;
    }

    private Hyperlink EquationLink(string label, string? text)
    {
        var link = new Hyperlink { ToolTip = "跳转到公式 " + label };
        if (text is not null) link.Inlines.Add(new Run(text));
        link.SetResourceReference(TextElement.ForegroundProperty, "Accent");
        link.Click += (_, e) =>
        {
            if (LocalLink is not null && label.StartsWith("snapshot-", StringComparison.Ordinal)) LocalLink(label);
            else
            {
                var owner = _tableOwner ?? this;
                if (owner._equations.TryGetValue(LocalEquationKey(label), out var target)) owner.NavigateEquation(target);
                else link.ToolTip = "未找到公式：" + label;
            }
            e.Handled = true;
        };
        return link;
    }

    private void NavigateEquation(Paragraph target)
    {
        Reveal(target);
        for (var node = VisualTreeHelper.GetParent(this); node is not null; node = VisualTreeHelper.GetParent(node))
        {
            if (node is not ChatScrollViewer conversation) continue;
            var pointer = target.ContentStart;
            var view = _tableViews.FirstOrDefault(table => pointer.IsInSameDocument(table.View.Document.ContentStart))?.View ?? this;
            conversation.NavigateText(view, pointer);
            return;
        }
        target.BringIntoView();
    }
    private void AddColumns(BlockCollection target, CustomContainer source, int depth)
    {
        var columns = source.OfType<CustomContainer>().Where(c => c.Info == "column").ToArray();
        if (columns.Length < 2 || (ActualWidth > 0 && ActualWidth < 560)) { AddBlocks(target, source, depth + 1); return; }
        var table = new Table { CellSpacing = 12, Margin = new Thickness(0, 4, 0, 12) };
        var row = new TableRow(); var group = new TableRowGroup(); group.Rows.Add(row); table.RowGroups.Add(group);
        foreach (var column in columns)
        {
            table.Columns.Add(new TableColumn { Width = new GridLength(1, GridUnitType.Star) });
            var cell = new TableCell { Padding = new Thickness(10), BorderThickness = new Thickness(1) };
            cell.SetResourceReference(TableCell.BorderBrushProperty, "Guide");
            var previous = _columnCount; _columnCount *= columns.Length;
            AddBlocks(cell.Blocks, column, depth + 1); _columnCount = previous; row.Cells.Add(cell);
        }
        target.Add(table);
    }
    internal string CopySource(TextPointer start, TextPointer end)
    {
        var output = new StringBuilder();
        for (var p = start; p is not null && p.CompareTo(end) < 0;)
        {
            if (IsDecoration(p, out var paddingEnd)) { p = paddingEnd; continue; }
            if (EmbeddedTable(p) is { } table)
            { output.Append(table.Text); p = table.Block.ElementEnd; continue; }
            if (p.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.ElementStart &&
                SourceObject(p.GetAdjacentElement(LogicalDirection.Forward), out var source) is { } ui)
            { output.Append(source); p = ui.ElementEnd; continue; }
            if (p.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.Text)
            {
                var text = p.GetTextInRun(LogicalDirection.Forward); var length = Math.Min(text.Length, p.GetOffsetToPosition(end));
                output.Append(text.AsSpan(0, length)); p = p.GetPositionAtOffset(length); continue;
            }
            if (p.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.ElementEnd && p.GetAdjacentElement(LogicalDirection.Forward) is Paragraph) output.AppendLine();
            p = p.GetNextContextPosition(LogicalDirection.Forward);
        }
        return output.ToString();
    }

    internal int CopySourceLength(TextPointer start, TextPointer end)
    {
        var length = 0;
        for (var p = start; p is not null && p.CompareTo(end) < 0;)
        {
            if (IsDecoration(p, out var paddingEnd)) { p = paddingEnd; continue; }
            if (EmbeddedTable(p) is { } table)
            { length += table.Text.Length; p = table.Block.ElementEnd; continue; }
            if (p.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.ElementStart &&
                SourceObject(p.GetAdjacentElement(LogicalDirection.Forward), out var source) is { } ui)
            { length += source.Length; p = ui.ElementEnd; continue; }
            if (p.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.Text)
            {
                var count = Math.Min(p.GetTextRunLength(LogicalDirection.Forward), p.GetOffsetToPosition(end));
                length += count; p = p.GetPositionAtOffset(count); continue;
            }
            if (p.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.ElementEnd && p.GetAdjacentElement(LogicalDirection.Forward) is Paragraph) length += Environment.NewLine.Length;
            p = p.GetNextContextPosition(LogicalDirection.Forward);
        }
        return length;
    }
}
