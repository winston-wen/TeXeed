using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Text;
using Markdig.Extensions.Tables;

namespace TeXeed.App.Controls;

/// <summary>A rendered pipe table with one native text editor in the active cell.</summary>
internal sealed partial class MarkdownTableEditor : Grid
{
    private readonly FontFamily _font;
    private readonly double _fontSize;
    private readonly Typeface _codeFace;
    private readonly double _codeSize;
    private Border? _frame;
    private bool _fitPending;
    private readonly string? _imageBaseDirectory;
    private readonly Func<string, ReadOnlySpan<MarkdownTableEdit>, string, bool> _replace;
    private readonly Action<bool> _undoOrRedo;
    private readonly Action<Key, bool> _returnToDocument;
    private readonly List<Cell> _cells = [];
    private MarkdownTableLayout _layout;
    private TextBox? _sourceEditor;
    private Cell? _activeCell;
    private readonly EditSequence _cellEdits = new();
    private UIElement? _activePreview;
    private bool _updating;
    private (Cell Cell, Point Point)? _press;

    internal MarkdownTableEditor(MarkdownTableLayout layout, double width, FontFamily font, double fontSize, Typeface codeFace, double codeSize, string? imageBaseDirectory,
        Func<string, ReadOnlySpan<MarkdownTableEdit>, string, bool> replace, Action<bool> undoOrRedo, Action<Key, bool> returnToDocument, Action<string, TableChange> restructure)
    {
        _restructure = restructure;
        _layout = layout;
        Width = width;
        _font = font;
        _fontSize = fontSize;
        _codeFace = codeFace;
        _codeSize = codeSize;
        _imageBaseDirectory = imageBaseDirectory;
        _replace = replace;
        _undoOrRedo = undoOrRedo;
        _returnToDocument = returnToDocument;
        AutomationProperties.SetName(this, "Markdown 表格");
        BuildCells();
        Unloaded += (_, _) => { CancelTracking(); ClearRange(); HideTools(); _cachedTools = null; };
        PreviewMouseLeftButtonDown += BeginCellClick;
        PreviewMouseLeftButtonUp += FinishCellClick;
        PreviewMouseMove += DragMove;
        PreviewMouseLeftButtonUp += EndDrag;
        LostMouseCapture += (_, e) =>
        {
            if (e.OriginalSource != this) return;
            CancelTracking();
            ClearDrag();
        };
        PreviewKeyDown += (_, e) => { if (_drag != null && e.Key == Key.Escape) { ClearDrag(); e.Handled = true; } };
    }

    internal void FitColumns(Border frame, double viewportWidth)
    {
        _frame = frame;
        var minimum = 0d;
        for (var i = 0; i < ColumnDefinitions.Count; i++) minimum += ColumnDefinitions[i].MinWidth;
        Width = Math.Max(viewportWidth, minimum);
        if (frame.Child is ScrollViewer existing)
        {
            existing.Width = viewportWidth;
            return;
        }
        if (Width <= viewportWidth) { frame.Child = this; return; }
        frame.Child = null;
        frame.Child = new ScrollViewer { Width = viewportWidth, Content = this, Focusable = false,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    private double DefaultMinimum => 6 * _fontSize + 18;

    private async Task FitFormulaAsync(Cell cell, FrameworkElement view, Task<double> measure)
    {
        var width = await measure;
        if (cell.PreviewView == view) SetFormulaWidth(cell, width);
    }

    private void SetFormulaWidth(Cell cell, double width)
    {
        width = width > DefaultMinimum ? width : 0;
        if (cell.FormulaWidth == width) return;
        cell.FormulaWidth = width;
        var column = ColumnDefinitions[cell.Column];
        var minimum = DefaultMinimum;
        for (var index = cell.Column; index < _cells.Count; index += _layout.Columns.Count)
            minimum = Math.Max(minimum, _cells[index].FormulaWidth);
        if (minimum == column.MinWidth) return;
        column.MinWidth = minimum;
        if (_fitPending || _frame == null) return;
        _fitPending = true;
        Dispatcher.InvokeAsync(() =>
        {
            _fitPending = false;
            FitColumns(_frame, _frame.MaxWidth);
        }, System.Windows.Threading.DispatcherPriority.Loaded);
    }

    internal bool CanReuse(MarkdownTableLayout layout)
        => _layout.Columns.SequenceEqual(layout.Columns) && _layout.Rows.Count == layout.Rows.Count;
    internal string Source => _layout.Source;

    internal void UpdateLayoutSource(MarkdownTableLayout layout)
    {
        ClearRange();
        var old = _layout;
        _layout = layout;
        foreach (var cell in _cells)
        {
            var next = layout.Rows[cell.Row].Cells[cell.Column];
            var prior = old.Rows[cell.Row].Cells[cell.Column];
            cell.Container.Cursor = next.CanEdit ? Cursors.IBeam : null;
            var changed = prior.Text != next.Text || prior.Markdown != next.Markdown;
            if (ReferenceEquals(cell, _activeCell))
            {
                if (changed)
                {
                    _activePreview = null;
                    cell.PreviewView = null;
                }
                if (!_updating && _sourceEditor is { } editor && prior.Text != next.Text && editor.Text != next.Text)
                    SetInput(editor, next.Text);
            }
            else if (changed)
                cell.Container.Child = Preview(cell);
        }
    }

    // Shape code as written while the entire cell fits on one line.
    private sealed class CellBorder : Border
    {
        internal MarkdownTableCell.Part[]? Parts;
        internal bool HasBreaks;

        protected override Size MeasureOverride(Size constraint)
        {
            var size = base.MeasureOverride(constraint);
            if (Parts is not { } parts) return size;
            var text = Child is CodeCell code ? code.Text : Child as TextBlock;
            if (text == null) return size;

            var multiline = text.DesiredSize.Height > 1.5 * text.LineHeight;
            if (multiline == HasBreaks) return size;
            var changed = false;
            var inline = text.Inlines.FirstInline;
            foreach (var part in parts)
            {
                if (part.Code && inline is Run run)
                {
                    var next = multiline ? MarkdownView.WrapCellCode(part.Content, parts.Length == 1) : part.Content;
                    if (run.Text != next)
                    {
                        run.Text = next;
                        changed = true;
                    }
                }
                inline = inline?.NextInline;
            }
            HasBreaks = multiline;
            if (!changed) Parts = null;
            if (changed && Child is CodeCell overlay) overlay.Layer.InvalidateVisual();
            return changed ? base.MeasureOverride(constraint) : size;
        }
    }

    // Retain the original Run for wrapping and selection, including the zero-width
    // breaks inserted between graphemes when an identifier spans several rows.
    private sealed class CodeCell : Grid
    {
        internal readonly TextBlock Text;
        internal readonly FrameworkElement Layer;

        internal CodeCell(TextBlock text, bool header)
        {
            Text = text;
            Layer = new CodeEmoji(text, header) { IsHitTestVisible = false };
            Children.Add(Text);
            Children.Add(Layer);
            IsHitTestVisible = false;
            VerticalAlignment = VerticalAlignment.Center;
        }
    }

    private sealed class CodeEmoji(TextBlock text, bool header) : FrameworkElement
    {
        protected override void OnRender(DrawingContext context)
        {
            foreach (var run in text.Inlines.OfType<Run>())
            {
                var source = run.Text;
                for (int i = 0; i < source.Length;)
                {
                    var next = EditorEmoji.Next(source.AsSpan(i), out var length, out var image);
                    if (next < 0) break;
                    i += next;
                    var start = run.ContentStart.GetPositionAtOffset(i)!.GetCharacterRect(LogicalDirection.Forward);
                    i += length;
                    var end = run.ContentStart.GetPositionAtOffset(i)!.GetCharacterRect(LogicalDirection.Backward);
                    if (start.IsEmpty || end.IsEmpty || start.Top != end.Top) continue;
                    var bounds = new Rect(start.TopLeft, end.BottomRight);
                    var size = Math.Min(run.FontSize, Math.Min(bounds.Height, bounds.Width));
                    context.DrawRectangle(run.Background ?? (Brush)FindResource(header ? "PanelBackground" : "EditorBackground"), null, bounds);
                    context.DrawImage(image, new Rect(bounds.X + (bounds.Width - size) / 2, bounds.Y + (bounds.Height - size) / 2, size, size));
                }
            }
        }
    }

    private void BuildCells()
    {
        foreach (var _ in _layout.Columns) ColumnDefinitions.Add(new ColumnDefinition { MinWidth = DefaultMinimum });
        for (var row = 0; row < _layout.Rows.Count; row++)
        {
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto, MinHeight = 36 });
            for (var column = 0; column < _layout.Columns.Count; column++)
            {
                var container = new CellBorder
                {
                    Background = Brushes.Transparent, BorderThickness = new Thickness(0, 0, 0, 1),
                    Padding = new Thickness(9, 5, 9, 5), Tag = (row, column)
                };
                var cell = new Cell(row, column, container, _layout.Rows[row].IsHeader,
                    _layout.Columns[column] switch { TableColumnAlign.Right => TextAlignment.Right, TableColumnAlign.Center => TextAlignment.Center, _ => TextAlignment.Left });
                _cells.Add(cell);
                SetCellAppearance(cell, false);
                container.Child = Preview(cell);
                container.Cursor = _layout.Rows[row].Cells[column].CanEdit ? Cursors.IBeam : null;
                container.PreviewMouseRightButtonDown += (_, e) =>
                {
                    // Defer the focus change until the context menu opens. A right-first
                    // scroll chord must not move the table before the second button.
                    if (e.LeftButton == MouseButtonState.Released) e.Handled = true;
                };
                container.ContextMenuOpening += (_, e) =>
                {
                    e.Handled = true;
                    ShowMenu(cell, container, true, e.CursorLeft >= 0 ? Mouse.GetPosition(this) : null);
                };
                SetRow(container, row);
                SetColumn(container, column);
                Children.Add(container);
            }
        }
    }

    private void BeginCellClick(object sender, MouseButtonEventArgs e)
    {
        CancelTracking();
        if (Keyboard.Modifiers == ModifierKeys.Shift && e.RightButton == MouseButtonState.Released &&
            _activeCell is { } origin && ExtendToPointer(origin, e)) return;
        ClearRange();
        if (e.RightButton == MouseButtonState.Released && _activeCell is { } active &&
            e.OriginalSource is DependencyObject hit && active.Container.IsAncestorOf(hit))
        {
            _press = (active, e.GetPosition(this));
            return;
        }
        if (e.RightButton == MouseButtonState.Pressed ||
            e.OriginalSource is not Border { Tag: ValueTuple<int, int> position } container) return;
        var (row, column) = position;
        if ((uint)row >= _layout.Rows.Count || (uint)column >= _layout.Columns.Count) return;
        var cell = _cells[row * _layout.Columns.Count + column];
        if (cell.Container != container) return;
        if (StartDrag(cell, e)) { e.Handled = true; return; }
        if (ReferenceEquals(cell, _activeCell) || !_layout.Rows[row].Cells[column].CanEdit) return;
        // The second button may start a pan. Only a completed click opens source.
        _press = (cell, e.GetPosition(this));
        e.Handled = true;
    }

    private void FinishCellClick(object sender, MouseButtonEventArgs e)
    {
        if (_press is not { } press) return;
        if (_anchor != null)
        {
            var endpoint = _returnOffset;
            CancelTracking();
            if (endpoint is int local && _prose is { FromProse: true } prose)
            {
                ClearRange();
                prose.Retract(prose.Offset, local, true);
            }
            e.Handled = true;
            return;
        }
        _press = null;
        if (press.Cell == _activeCell || e.RightButton == MouseButtonState.Pressed || e.OriginalSource != press.Cell.Container ||
            (e.GetPosition(this) - press.Point).Length > SystemParameters.MinimumHorizontalDragDistance) return;
        Activate(press.Cell);
        var source = _sourceEditor!;
        source.UpdateLayout();
        var index = source.GetCharacterIndexFromPoint(e.GetPosition(source), true);
        if (index >= 0) source.CaretIndex = index;
        e.Handled = true;
    }

    private FrameworkElement Preview(Cell cell)
    {
        var value = _layout.Rows[cell.Row].Cells[cell.Column];
        cell.Container.Parts = (value as MarkdownTableCell.WithCode)?.Parts;
        cell.Container.HasBreaks = false;
        var weight = cell.Header ? FontWeights.SemiBold : FontWeights.Normal;
        if (value is not MarkdownTableCell.WithCode && (EditorEmoji.HasMarker(value.Markdown) || NeedsMarkup(value.Markdown)))
        {
            if (SimpleMathPreview(cell, value.Markdown, weight) is { } preview) return preview;
            var rich = new MarkdownView
            {
                UseChatEmphasis = true, FontFamily = _font, FontSize = _fontSize, FontWeight = weight,
                Padding = new Thickness(0), Margin = new Thickness(-5, 0, -5, 0),
                LocalImagesOnly = true, IsHitTestVisible = false, Focusable = false,
                VerticalAlignment = VerticalAlignment.Center, ImageBaseDirectory = _imageBaseDirectory
            };
            rich.RenderTableCell(value.Markdown, cell.Alignment, _codeFace, _codeSize);
            cell.PreviewView = rich;
            _ = FitFormulaAsync(cell, rich, rich.MinimumFormulaColumnWidthAsync());
            return rich;
        }
        cell.PreviewView = null;
        SetFormulaWidth(cell, 0);
        var text = CreateCellText(cell, weight);
        if (value is not MarkdownTableCell.WithCode { Parts: var parts }) text.Text = value.PreviewText;
        else
        {
            var standalone = parts.Length == 1;
            if (standalone) text.Padding = new Thickness(4, 0, 4, 0);
            var width = cell.Container.ActualWidth > 0 ? cell.Container.ActualWidth : Math.Max(DefaultMinimum, Width / _layout.Columns.Count);
            var padding = cell.Container.Padding;
            var wrap = LikelyMultiline(parts, width - padding.Left - padding.Right - text.Padding.Left - text.Padding.Right);
            cell.Container.HasBreaks = wrap;
            foreach (var part in parts)
            {
                if (!part.Code) { text.Inlines.Add(new Run(part.Content)); continue; }
                var run = new Run(wrap ? MarkdownView.WrapCellCode(part.Content, standalone) : part.Content)
                    { FontFamily = _codeFace.FontFamily, FontWeight = _codeFace.Weight, FontSize = _codeSize };
                Typography.SetStylisticSet4(run, false);
                run.SetResourceReference(TextElement.BackgroundProperty, "PanelBackground");
                text.Inlines.Add(run);
            }
            if (EditorEmoji.HasMarker(value.Markdown)) return new CodeCell(text, cell.Header);
        }
        return text;
    }

    // Avoid mutating a live Run and measuring it again for obvious wraps.
    // CellBorder checks the rendered height on every width or font change.
    private bool LikelyMultiline(MarkdownTableCell.Part[] parts, double remaining)
    {
        foreach (var part in parts)
        {
            var half = (part.Code ? _codeSize : _fontSize) / 2;
            foreach (var c in part.Content)
            {
                remaining -= c >= 0x2E80 ? 2 * half : half;
                if (remaining < 0) return true;
            }
        }
        return false;
    }

    private static bool NeedsMarkup(string source)
    {
        if (source.AsSpan().IndexOfAny("*`[<$~&\\") >= 0) return true;
        // An underscore inside an identifier cannot open or close emphasis.
        for (var i = source.IndexOf('_'); i >= 0; i = source.IndexOf('_', i + 1))
            if (i == 0 || i == source.Length - 1 || !char.IsLetterOrDigit(source[i - 1]) || !char.IsLetterOrDigit(source[i + 1]))
                return true;
        return false;
    }

    private TextBlock? SimpleMathPreview(Cell cell, string source, FontWeight weight)
    {
        if (source.AsSpan().IndexOfAny('$', '\\') < 0 || source.Contains('`')) return null;
        var math = new ChatMath { InlineOnly = true };
        var prepared = math.Prepare(source, MarkdownDocumentLayout.Pipeline);
        if (math.Tokens.Count == 0 || math.HasUnclosedMath || NeedsMarkup(prepared) ||
            prepared.Any(char.IsSurrogate) || math.Tokens.Values.Any(t => t.Display || t.Reference != null)) return null;

        var text = CreateCellText(cell, weight);
        cell.PreviewView = text;
        // An inline object alone gives WPF no font ascent for the line.
        // Supply the same metrics as mixed text without adding visible width.
        if (math.Tokens.Count == 1 && math.Tokens.Values.First().OriginalLength == source.Length)
            text.Inlines.Add(new Run("\u2060"));
        var offset = 0;
        foreach (var token in math.Tokens.Values)
        {
            if (token.OriginalOffset > offset) text.Inlines.Add(new Run(source[offset..token.OriginalOffset]));
            text.Inlines.Add(InlineFormula(token.Source));
            offset = token.OriginalOffset + token.OriginalLength;
        }
        if (offset < source.Length) text.Inlines.Add(new Run(source[offset..]));
        _ = FitFormulaAsync(cell, text, MarkdownView.MinimumFormulaColumnWidthAsync(text.Inlines));
        return text;
    }

    private Span InlineFormula(string source)
    {
        var group = new Span();
        ChatFormula? formula = null;
        // Cached assets can complete inside the constructor, before assignment.
        formula = new ChatFormula(source, false, () =>
        {
            if (formula != null) MarkdownView.AddSlices(group, formula, _fontSize);
        });
        formula.SetValue(TextElement.FontSizeProperty, _fontSize);
        group.Inlines.Add(new InlineUIContainer(formula) { BaselineAlignment = BaselineAlignment.Baseline });
        MarkdownView.AddSlices(group, formula, _fontSize);
        return group;
    }

    private TextBlock CreateCellText(Cell cell, FontWeight weight)
    {
        var text = new TextBlock
        {
            FontFamily = _font, FontSize = _fontSize, FontWeight = weight,
            LineHeight = AiChatTypography.LineHeight,
            TextAlignment = cell.Alignment, TextWrapping = TextWrapping.Wrap,
            VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false
        };
        text.SetResourceReference(TextBlock.ForegroundProperty, "EditorForeground");
        return text;
    }

    private static void SetCellAppearance(Cell cell, bool active)
    {
        cell.Container.SetResourceReference(Border.BorderBrushProperty, active ? "Accent" : "Guide");
        if (active || cell.Header)
            cell.Container.SetResourceReference(Border.BackgroundProperty, active ? "CurrentLine" : "PanelBackground");
        else cell.Container.Background = Brushes.Transparent;
    }

    private void Activate(Cell cell, int? caret = null, int selectionLength = 0)
    {
        CloseCell(false);
        var input = _sourceEditor ??= CreateInput();
        if (_activeCell != cell) _cellEdits.Break();
        _activeCell = cell;
        input.TextAlignment = cell.Alignment;
        input.FontWeight = cell.Header ? FontWeights.SemiBold : FontWeights.Normal;
        AutomationProperties.SetName(input, $"第 {cell.Row + 1} 行，第 {cell.Column + 1} 列");
        var source = _layout.Rows[cell.Row].Cells[cell.Column].Text;
        var useCode = source.Contains('\x60') || source.Contains("](", StringComparison.Ordinal);
        input.FontFamily = useCode ? _codeFace.FontFamily : _font;
        input.FontSize = useCode ? _codeSize : _fontSize;
        if (useCode) input.FontWeight = _codeFace.Weight;
        // The shared editor displaces just one preview. Keep its measured
        // content until a source change invalidates it, including during undo.
        _activePreview = cell.Container.Child;
        SetInput(input, source, caret ?? int.MaxValue, selectionLength);
        cell.Container.Child = input;
        SetCellAppearance(cell, true);
        input.Focus();
        cell.Container.BringIntoView();
        ShowTools(cell);
    }

    private TextBox CreateInput()
    {
        var input = new TextBox
        {
            FontFamily = _font, FontSize = _fontSize,
            // WPF reserves two DIP at each side of the text host for the caret.
            // Give the editor the same usable width and origin as the preview.
            Margin = new Thickness(-2, 0, -2, 0),
            Background = Brushes.Transparent, BorderThickness = new Thickness(0), Padding = new Thickness(0),
            TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center, IsUndoEnabled = false,
            // Let the cell own right-click commands even over the active text.
            ContextMenu = null, AcceptsReturn = true, Tag = this
        };
        TextBlock.SetLineHeight(input, AiChatTypography.LineHeight);
        TextBlock.SetLineStackingStrategy(input, LineStackingStrategy.MaxHeight);
        input.SetResourceReference(TextBox.ForegroundProperty, "EditorForeground");
        input.SetResourceReference(TextBox.CaretBrushProperty, "EditorForeground");
        input.SetResourceReference(TextBox.SelectionBrushProperty, "TextSelectionBackground");
        input.SetResourceReference(TextBox.SelectionTextBrushProperty, "TextSelectionForeground");
        input.SelectionOpacity = 1;
        input.PreviewTextInput += (_, e) =>
        {
            if (_selection == null || string.IsNullOrEmpty(e.Text)) return;
            e.Handled = true;
            var text = CurrencyInput.ConvertTyped(e.Text);
            ReplaceRange(_farProse != null || _prose?.Before == true ? text : MarkdownTableBreaks.Paste(text).ReplaceLineEndings(""));
        };
        input.PreviewTextInput += (_, e) =>
        {
            if (e.Handled || input.IsReadOnly || !MarkdownMathInput.TryConvert(e.Text, out var typed)) return;
            var start = input.SelectionStart;
            var length = input.SelectionLength;
            if (e.TextComposition is FrameworkTextComposition { ResultOffset: >= 0, ResultLength: >= 0 } result)
                (start, length) = (result.ResultOffset, result.ResultLength);
            if (MarkdownMathInput.Contains(input.Text, start, length))
                CurrencyInput.ReplaceTyped(input, e, CurrencyInput.ConvertTyped(typed));
        };
        input.PreviewTextInput += CurrencyInput.OnPreviewTextInput;
        CommandManager.AddPreviewExecutedHandler(input, RangeCommand);
        CommandManager.AddPreviewCanExecuteHandler(input, (_, e) =>
        {
            if (_selection == null || e.Command != ApplicationCommands.Copy && e.Command != ApplicationCommands.Cut) return;
            e.CanExecute = true;
            e.Handled = true;
        });
        DataObject.AddPastingHandler(input, (_, e) =>
        {
            var grid = !e.IsDragDrop && e.DataObject.GetData(DataFormats.Html, false) is string html
                ? MarkdownTableClipboard.Read(html) : null;
            if (_selection is { } range)
            {
                e.CancelCommand();
                if (grid != null && _prose == null) ApplyRangeChange(_layout.PasteGrid(range, grid));
                else if (e.DataObject.GetData(DataFormats.UnicodeText) is string selected)
                    ReplaceRange(_farProse != null || _prose?.Before == true ? selected : MarkdownTableBreaks.Paste(selected).ReplaceLineEndings(""));
                return;
            }
            if (grid != null && _activeCell is { } cell &&
                _layout.PasteGrid(cell.Row, cell.Column, input.Text, input.SelectionStart, input.SelectionLength, grid) is { } change)
            {
                e.CancelCommand();
                if (change.Markdown == Source) FocusCell(change.Row, change.Column, change.Caret);
                else
                {
                    HideTools();
                    _restructure(Source, change);
                }
                return;
            }
            if (e.DataObject.GetData(DataFormats.UnicodeText) is not string text) return;
            var prepared = MarkdownTableBreaks.Paste(text);
            if (prepared != text) e.DataObject = new DataObject(DataFormats.UnicodeText, prepared);
        });
        input.TextChanged += (_, _) => ReplaceActiveText(input);
        input.LostKeyboardFocus += (_, _) => Dispatcher.BeginInvoke(new Action(() =>
        {
            if (!input.IsKeyboardFocusWithin && !_menuOpen) CloseCell();
        }));
        input.PreviewKeyDown += HandleCellKey;
        input.CommandBindings.Add(new CommandBinding(ApplicationCommands.Undo, (_, e) => { e.Handled = true; _undoOrRedo(false); },
            (_, e) => { e.CanExecute = true; e.Handled = true; }));
        input.CommandBindings.Add(new CommandBinding(ApplicationCommands.Redo, (_, e) => { e.Handled = true; _undoOrRedo(true); },
            (_, e) => { e.CanExecute = true; e.Handled = true; }));
        return input;
    }

    internal bool EnterFromEdge(bool backwards) => MoveTo(backwards ? _cells.Count - 1 : 0, backwards);

    private bool MoveTo(int index, bool backwards)
    {
        if ((uint)index >= _cells.Count) return false;
        var target = _cells[index];
        if (!_layout.Rows[target.Row].Cells[target.Column].CanEdit) return false;
        Activate(target, backwards ? null : 0);
        return true;
    }

    private bool NavigateCell(Cell cell, TextBox input, Key key)
    {
        if (input.SelectionLength != 0) return false;
        var step = key switch
        {
            Key.Left when input.CaretIndex == 0 => -1,
            Key.Right when input.CaretIndex == input.Text.Length => 1,
            Key.Up when input.GetLineIndexFromCharacterIndex(input.CaretIndex) == 0 => -_layout.Columns.Count,
            Key.Down when input.LineCount > 0 && input.GetLineIndexFromCharacterIndex(input.CaretIndex) == input.LineCount - 1 => _layout.Columns.Count,
            _ => 0
        };
        if (step == 0) return false;
        var next = cell.Row * _layout.Columns.Count + cell.Column + step;
        if ((uint)next < _cells.Count) return MoveTo(next, step < 0);
        ReturnToDocument(key);
        return true;
    }

    private void HandleCellKey(object sender, KeyEventArgs e)
    {
        if (_activeCell is not { } current) return;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (Keyboard.Modifiers == ModifierKeys.Control && key is Key.B or Key.I or Key.U && sender is TextBox formatting)
        {
            e.Handled = true;
            if (!e.IsRepeat && _prose == null) ToggleEmphasis(current, formatting, key);
            return;
        }
        if (sender is TextBox editor && HandleRangeKey(current, editor, key, Keyboard.Modifiers))
        {
            e.Handled = true;
            return;
        }
        if (Keyboard.Modifiers == ModifierKeys.Control && sender is TextBox text)
        {
            if (key is Key.Home or Key.End)
            {
                e.Handled = true;
                CancelTracking();
                ClearRange();
                ReturnToDocument(key, true);
                return;
            }
            // Keep native word movement inside the cell. At its edges and
            // for paragraph navigation, traverse the grid in reading order.
            if (_selection == null && text.SelectionLength == 0 &&
                (key is Key.Up or Key.Down || key == Key.Left && text.CaretIndex == 0 ||
                 key == Key.Right && text.CaretIndex == text.Text.Length))
            {
                e.Handled = true;
                var backwards = key is Key.Left or Key.Up;
                var index = Index(current) + (backwards ? -1 : 1);
                if ((uint)index < _cells.Count) MoveTo(index, backwards);
                else ReturnToDocument(key, true);
                return;
            }
        }
        var structure = StructureTarget(current);
        if (_selection != null)
        {
            if (key == Key.Escape) CancelTracking();
            if (key is Key.Delete or Key.Back && Keyboard.Modifiers is ModifierKeys.None or ModifierKeys.Control)
            {
                e.Handled = true;
                ReplaceRange("");
                return;
            }
            if (key is Key.Escape or Key.Left or Key.Right or Key.Up or Key.Down or Key.Tab or Key.Enter)
                ClearRange();
        }
        if (Keyboard.Modifiers == ModifierKeys.Alt && key is Key.Up or Key.Down or Key.Left or Key.Right)
        {
            e.Handled = true;
            var delta = key is Key.Up or Key.Left ? -1 : 1;
            if (key is Key.Up or Key.Down)
            {
                var row = structure.Row + delta;
                if (structure.Row > 0 && row > 0 && row < _layout.Rows.Count) ExecuteAt(structure, TableAction.MoveRow, row);
            }
            else if ((uint)(structure.Column + delta) < _layout.Columns.Count)
                ExecuteAt(structure, TableAction.MoveColumn, structure.Column + delta);
        }
        else if (Keyboard.Modifiers == ModifierKeys.Shift && e.Key == Key.Enter && sender is TextBox target)
        {
            e.Handled = true;
            MarkdownTableBreaks.Insert(target);
        }
        else if (Keyboard.Modifiers == ModifierKeys.None && sender is TextBox input &&
            (e.Key is Key.Back or Key.Delete && MarkdownTableBreaks.Remove(input, e.Key) || NavigateCell(current, input, e.Key)))
            e.Handled = true;
        else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.Enter)
        {
            ExecuteAt(structure, TableAction.InsertBelow, firstColumn: true);
            e.Handled = true;
        }
        else if (Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.Back ||
                 Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift | ModifierKeys.Alt) &&
                 (e.Key == Key.System ? e.SystemKey : e.Key) == Key.L)
        {
            Execute(TableAction.DeleteRow);
            e.Handled = true;
        }
        else if (e.Key == Key.Tab && Keyboard.Modifiers is ModifierKeys.None or ModifierKeys.Shift)
        {
            var step = Keyboard.Modifiers == ModifierKeys.Shift ? -1 : 1;
            var next = current.Row * _layout.Columns.Count + current.Column + step;
            if (next >= 0 && next < _cells.Count && _layout.Rows[_cells[next].Row].Cells[_cells[next].Column].CanEdit)
            {
                Activate(_cells[next]);
                _sourceEditor!.SelectAll();
            }
            else if (next < 0 || next == _cells.Count) Execute(TableAction.InsertBelow, firstColumn: true);
            else ReturnToDocument();
            e.Handled = true;
        }
        else if (Keyboard.Modifiers == ModifierKeys.None && e.Key is Key.Enter or Key.Escape)
        {
            e.Handled = true;
            ReturnToDocument();
        }
    }

    private void ReplaceActiveText(TextBox input)
    {
        if (_updating || _activeCell is not { } active) return;
        var old = _layout.Rows[active.Row].Cells[active.Column];
        var value = input.Text.ReplaceLineEndings("");
        if (MarkdownTableLayout.NormalizeInput(value) == old.Text)
        {
            if (input.Text.Length != value.Length || value.Contains("<br", StringComparison.OrdinalIgnoreCase))
            {
                _updating = true;
                try { MarkdownTableBreaks.Refresh(input, value); }
                finally { _updating = false; }
            }
            return;
        }
        if (TryReplacement(active, value, out var edit, out var next) ||
            TryReplacement(active, EscapeCellSyntax(value), out edit, out next))
        {
            _updating = true;
            var grouped = TextBoxHistory.OpenCell(input, HostEditor, _cellEdits);
            try
            {
                if (_replace(_layout.Source, [edit], next!.Source))
                {
                    UpdateLayoutSource(next);
                    MarkdownTableBreaks.Refresh(input, value);
                    return;
                }
            }
            finally
            {
                if (grouped) _cellEdits.Close(0);
                _updating = false;
            }
        }
        SetInput(input, old.Text);
    }

    private bool TryReplacement(Cell active, string value, out MarkdownTableEdit edit, out MarkdownTableLayout? next)
    {
        next = null;
        if (!_layout.TryGetEdit(active.Row, active.Column, value, out edit)) return false;
        var source = _layout.Source;
        next = MarkdownTableLayout.Parse(string.Concat(source.AsSpan(0, edit.Start), edit.Text, source.AsSpan(edit.Start + edit.Length)));
        if (next is null || !CanReuse(next)) return false;
        foreach (var cell in _cells)
            if (!ReferenceEquals(cell, active) &&
                _layout.Rows[cell.Row].Cells[cell.Column].Markdown != next.Rows[cell.Row].Cells[cell.Column].Markdown)
                return false;
        return true;
    }

    private static string EscapeCellSyntax(string value)
    {
        // An unfinished inline token can otherwise use a delimiter from another cell.
        var escaped = new StringBuilder(value.Length);
        foreach (var c in value)
        {
            if (c is '`' or '[' or ']' or '$' or '\\') escaped.Append('\\');
            escaped.Append(c);
        }
        return escaped.ToString();
    }

    private void SetInput(TextBox input, string text, int? position = null, int selectionLength = 0)
    {
        var caret = position ?? input.CaretIndex;
        _updating = true;
        try
        {
            input.Text = MarkdownTableBreaks.Expand(text);
            // Position the new selection before attaching the shared editor.
            input.Select(Math.Min(caret, input.Text.Length), selectionLength);
        }
        finally { _updating = false; }
    }

    internal void SetReadOnly(bool value)
    {
        if (IsHitTestVisible == !value) return;
        if (value)
        {
            CancelTracking();
            CloseCell();
        }
        // Leave the surrounding horizontal ScrollViewer and its thumb active.
        IsHitTestVisible = !value;
    }

    private void CloseCell(bool hide = true)
    {
        ClearRange();
        if (hide) HideTools();
        if (_activeCell is not { } cell) return;
        _activeCell = null;
        var preview = _activePreview;
        _activePreview = null;
        cell.Container.Child = preview ?? Preview(cell);
        SetCellAppearance(cell, false);
    }

    private void ReturnToDocument(Key key = Key.None, bool control = false)
    {
        _returnToDocument(key, control);
        // Ctrl+End may land in the last cell of this same table.
        if (!control || _sourceEditor?.IsKeyboardFocused != true) CloseCell();
    }

    private sealed record Cell(int Row, int Column, CellBorder Container, bool Header, TextAlignment Alignment)
    {
        internal FrameworkElement? PreviewView { get; set; }
        internal double FormulaWidth { get; set; }
    }
}
