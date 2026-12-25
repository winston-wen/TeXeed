using System.IO;
using System.Windows;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckWebCodePasteAsync(MainWindow window, string output)
    {
        const string html = "<pre><code class='hljs language-python'><span>def</span> f(x):\n    return x + 1\n</code></pre>";
        const string block = "```python\ndef f(x):\n    return x + 1\n```";
        const string single = "<pre><code class='language-c++'>int a;</code></pre>";
        const string one = "```c++\nint a;\n```";
        const string marked = "<pre><code class='lang-md'>```rust\nx\n```</code></pre>";
        static DataObject Data(string fragment)
        {
            var data = new DataObject(DataFormats.UnicodeText, "纯文本备选");
            data.SetData(DataFormats.Html, MarkdownTableClipboard.WrapHtml(fragment));
            return data;
        }
        int n = 0;
        foreach (var nl in new[] { "\n", "\r\n" })
        {
            var original = "前文" + nl + nl + "甲乙" + nl + nl + "后文";
            var file = Path.Combine(output, $"paste-web-{n}.md");
            File.WriteAllText(file, original);
            var editor = await OpenMarkdownFixtureAsync(window, file, original);
            async Task Check(string input, string fragment, string result, string? capture = null, bool resume = false)
            {
                n++;
                var first = input.IndexOf('|');
                var length = input.LastIndexOf('|') - first - 1;
                var source = original.Replace("甲乙", input.Replace("|", ""));
                var changed = original.Replace("甲乙", result.Replace("|", "").ReplaceLineEndings(nl));
                var offset = 2 + nl.Length * 2;
                editor.Text = source;
                Keyboard.Focus(editor.TextArea);
                editor.Select(offset + first, length);
                await SettleMarkdownAsync(window, editor);
                var selected = editor.SelectedText;
                var data = Data(fragment);
                if (!editor.TextArea.IsKeyboardFocused || !ApplicationCommands.Paste.CanExecute(data, editor.TextArea))
                    throw new Exception($"Missing paste focus {n}");
                ApplicationCommands.Paste.Execute(data, editor.TextArea);
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != changed || editor.SelectionLength != 0)
                    throw new Exception($"Web code {n}: {editor.Text} vs {changed}");
                var code = Descendants<MarkdownCodeEditor>(editor).SingleOrDefault(c => c.IsVisible);
                if ((code != null) != (changed.Contains("```") || changed.Contains("~~~")))
                    throw new Exception($"Missing code panel {n}");
                var caret = offset + result[..result.IndexOf('|')].ReplaceLineEndings(nl).Length;
                if (code?.Body.TextArea.IsKeyboardFocused == true)
                {
                    if (code.Body.CaretOffset != 3 || !result.Contains("```|"))
                        throw new Exception($"Language caret {n}: {code.Body.CaretOffset}");
                }
                else if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != caret || result.Contains("```|"))
                    throw new Exception($"Paste caret {n}: {editor.CaretOffset} vs {caret}");
                if (capture != null) Capture(window, Path.Combine(output, $"web-{n}-{capture}.png"));
                if (code?.Body.TextArea.IsKeyboardFocused == true)
                    RevisionShortcut(window, code.Body.TextArea, Key.Z);
                else if (!editor.Undo()) throw new Exception($"Missing undo {n}");
                if (editor.Text != source || editor.SelectedText != selected || !editor.Redo() || editor.Text != changed)
                    throw new Exception($"Web code history {n}: {editor.Text}, selected {editor.SelectedText}");
                if (resume)
                {
                    await SettleMarkdownAsync(window, editor);
                    if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != caret || editor.SelectionLength != 0)
                        throw new Exception($"Web paste redo selection {n}");
                    editor.TextArea.PerformTextInput("Z");
                    await SettleMarkdownAsync(window, editor);
                    if (editor.Text != changed.Insert(caret, "Z") || !editor.Undo() || editor.Text != changed)
                        throw new Exception($"Web paste continuation {n}");
                }
                if (!editor.Undo() || editor.Text != source) throw new Exception($"Final paste undo {n}");
                await SettleMarkdownAsync(window, editor);
            }
            try
            {
                await Check("甲|换|乙", html, "甲|乙\n\n" + block, "python");
                await Check("甲|换|乙", "<pre><!--<li>-->one\ntwo</pre>", "甲|乙\n\n```\none\ntwo\n```");
                await Check("||甲乙", html, block + "\n\n|甲乙");
                await Check("甲乙||", html, "甲乙|\n\n" + block);
                await Check("甲||乙", single, "甲int a;|乙");
                await Check("||甲乙", single, one + "\n\n|甲乙");
                await Check("|甲乙|", single, one.Insert(3, "|"), "language");
                await Check("||", html, block.Insert(3, "|"));
                await Check("甲|换|乙", "<p>头</p>" + html + "<p>尾</p>", "甲头\n\n" + block + "\n\n尾|乙");
                await Check("甲||乙", marked, "甲|乙\n\n~~~md\n```rust\nx\n```\n~~~");
                await Check("甲||乙", "<pre class='language-js'>a &lt; b &amp;&amp; <span>b</span> &gt; c<br>\trun();</pre>",
                    "甲|乙\n\n```js\na < b && b > c\n\trun();\n```");
                await Check("> 甲|换|乙", html, "> 甲|乙\n>\n> " + block.Replace("\n", "\n> "), "quote");
                await Check("- 甲|换|乙", html, "- 甲\n\n- " + block.Replace("\n", "\n  ") + "\n\n- |乙", "list");
                await Check("9. 甲||乙", html, "9. 甲\n\n10. " + block.Replace("\n", "\n    ") + "\n\n11. |乙");
                await Check("- [x] 甲||乙", html, "- [x] 甲\n\n- " + block.Replace("\n", "\n  ") + "\n\n- [ ] |乙");
                await Check("- [x] ||甲", html, "- " + block.Replace("\n", "\n  ") + "\n\n- [x] |甲");
                await Check("- [x] |甲|", html, "- [x] \n  " + block.Insert(3, "|").Replace("\n", "\n  "), "task");
                await Check("- 甲||", html, "- 甲\n\n- " + block.Insert(3, "|").Replace("\n", "\n  "));
                await Check("## ||标题", html, block + "\n\n## |标题");
                await Check("## |标题|", html, block.Insert(3, "|"));
                await Check("甲||乙", "<pre><code class='lang-js'>one</code></pre>\n<pre><code>two</code></pre>",
                    "甲|乙\n\n```js\none\ntwo\n```");
                await Check("甲||乙", "<pre><code>~~~\n```</code></pre>", "甲|乙\n\n~~~~\n~~~\n```\n~~~~");
                await Check("甲||乙", html + "<p>结论</p>", "甲\n\n" + block + "\n\n结论|乙");
                await Check("甲||乙", "<p>示例</p>" + html, "甲示例\n\n" + block + "\n\n|乙");
                await Check("> > 甲||乙", html, "> > 甲|乙\n> >\n> > " + block.Replace("\n", "\n> > "));
                await Check("> - 甲||乙", html, "> - 甲\n>\n> - " + block.Replace("\n", "\n>   ") + "\n>\n> - |乙");
                const string quote = "<blockquote><p>引甲</p><p>引乙</p></blockquote>";
                const string list = "<ul><li>配置<ol start='3'><li>读</li><li>运行 <code>f()</code></li></ol></li><li>检查</li></ul>";
                const string items = "- 配置\n  1. 读\n  2. 运行 `f()`\n- 检查";
                await Check("甲|换|乙", quote, "甲引甲|乙\n\n> 引乙", resume: true);
                await Check("||甲乙", quote, "> 引甲\n>\n> 引乙|甲乙", resume: true);
                await Check("甲||", "<blockquote>行一<br>行二</blockquote>", "甲行一\n行二|", resume: true);
                await Check("|甲乙|", "<blockquote>外层<blockquote>内部</blockquote>小结</blockquote>",
                    "> 外层\n>\n> > 内部\n>\n> 小结|", "nested", true);
                await Check("甲|换|乙", list, "甲|乙\n\n" + items, "steps", true);
                await Check("||甲乙", list, items + "|\n\n甲乙", resume: true);
                await Check("甲||", list, "甲|\n\n" + items, resume: true);
                await Check("|甲乙|", list, items + "|", resume: true);
                await Check("甲||乙", list + "<p>小结</p>", "甲\n\n" + items + "\n\n小结|乙", resume: true);
                await Check("甲||乙", "<p>步骤</p>" + list, "甲步骤\n\n" + items + "|\n\n乙", resume: true);
                await Check("甲||乙", "<h3>小节</h3><p>内容</p>", "甲小节\n\n内容|乙", resume: true);
                await Check("|甲乙|", "<div><h2>小节</h2><blockquote>见 <a href='demo.md'>说明</a></blockquote>" +
                    "<ol><li>打开<ul><li>编辑</li></ul></li><li><b>保存</b></li></ol></div>",
                    "## 小节\n\n> 见 [说明](demo.md)\n\n1. 打开\n   - 编辑\n2. **保存**|", "article", true);
                await Check("|甲乙|", "<ul><li><p>一</p><p>二</p></li><li>三</li></ul>", "- 一\n\n  二\n\n- 三|", resume: true);
                await Check("|甲乙|", "<h2>代码</h2><pre>one\n\ntwo</pre>", "## 代码\n\n```|\none\n\ntwo\n```");
                foreach (var source in new[] { "甲`inline`乙", "甲$x+1$乙", "甲[示例](#目标)乙" })
                {
                    editor.Text = source;
                    Keyboard.Focus(editor.TextArea);
                    editor.Select(3, 0);
                    await SettleMarkdownAsync(window, editor);
                    if (editor.PasteMarkdownImage(Data(html)) || editor.PasteMarkdownImage(Data(list)) || editor.Text != source)
                        throw new Exception("Block paste inside an inline object");
                }
                editor.Text = original;
                editor.Select(0, 2);
                await SettleMarkdownAsync(window, editor);
                foreach (var bad in new[] { "<pre>open", "<pre><code>x</pre>", "<pre><img src='file:///bad'></pre>",
                    "<pre><script>hidden</script></pre>", "<pre> </pre>", "<li>游离</li>", "<ol>漏项</ol>",
                    "<ul><li>截断</ul>", "<blockquote><a href='javascript:test'>链接</a></blockquote>",
                    "<div><h2>正文</h2><script>hidden</script></div>", "<h3>开头</h2>",
                    string.Concat(Enumerable.Repeat("<blockquote>", 33)) + "深" + string.Concat(Enumerable.Repeat("</blockquote>", 33)) })
                    if (editor.PasteMarkdownImage(Data(bad)) || editor.SelectedText != "前文")
                        throw new Exception("Unsafe partial code import");
            }
            finally { editor.Text = original; editor.Select(0, 0); }
        }
        Console.WriteLine($"PASS: {n} HTML block pastes, code, quotes, lists, headings, undo/redo, typing and fallback.");
    }
}
