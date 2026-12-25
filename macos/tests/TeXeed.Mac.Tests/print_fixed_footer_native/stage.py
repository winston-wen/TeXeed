from pathlib import Path
for name in ('before','after'):
    inputs=Path(name)
    output=Path(name+'-probe')
    output.mkdir(exist_ok=True)
    for path in inputs.glob('*.swift'):
        text=path.read_text()
        if path.name=='TeXeedWindow.swift':
            marker='class TeXeedWindow: NSWindow {'
            assert text.count(marker)==1
            text=text.replace(marker,marker+'''
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        alphaValue = 0
        setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
''',1)
        if path.name=='AdvancedPrintWindow.swift':
            assert text.count('        realWindow.center()')==1
            text=text.replace('        realWindow.center()','        realWindow.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))',1)
            start=text.index('        let source = self.source\n        preview.image = nil',text.index('    private func showFace()'))
            end=text.index('\n    }\n\n    @objc private func previousFace()',start)
            text=text[:start]+'''        // Do not create a preview bitmap in the AppKit container exercise.
        preview.image = nil'''+text[end:]
            a='''        let selected = device.titleOfSelectedItem ?? NSPrintInfo.shared.printer.name
        let names = NSPrinter.printerNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }'''
            assert text.count(a)==1
            text=text.replace(a,'        let selected = ""\n        let names = [String]()',1)
        (output/path.name).write_text(text)
