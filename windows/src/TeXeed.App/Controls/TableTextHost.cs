using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace TeXeed.App.Controls;

// Keep the measured table and its document alive, but leave offscreen text
// out of the composition tree. Never disconnect a subtree during a drag.
public sealed class TableTextHost : Decorator
{
    private bool _parked;
    internal bool Parked => _parked;
    protected override int VisualChildrenCount => _parked ? 0 : base.VisualChildrenCount;
    protected override Visual GetVisualChild(int index) =>
        _parked ? throw new ArgumentOutOfRangeException(nameof(index)) : base.GetVisualChild(index);

    internal void Park(bool value)
    {
        if (_parked == value || Child == null || value && (IsKeyboardFocusWithin || IsMouseCaptureWithin)) return;
        _parked = value;
        if (value) RemoveVisualChild(Child);
        else AddVisualChild(Child);
    }

    protected override Size MeasureOverride(Size constraint)
    {
        Park(false);
        return base.MeasureOverride(constraint);
    }
}
