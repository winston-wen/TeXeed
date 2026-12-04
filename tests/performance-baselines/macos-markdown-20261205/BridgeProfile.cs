using System.Diagnostics;
using System.Reflection;
using System.Runtime.Loader;
using System.Text.Json;

var fixture = File.ReadAllText(args[2]);
var renders = new[] { CreateRender(args[0], false), CreateRender(args[1], false), CreateRender(args[1], true) };
string[] labels = ["baseline", "candidate-preview-only", "candidate-editable"];
var samples = new List<object>();
for (var i = -2; i < 7; i++)
{
    var order = i % 2 == 0 ? new[] { 0, 1, 2 } : new[] { 2, 1, 0 };
    foreach (var index in order)
    {
        var render = renders[index];
        var allocated = GC.GetTotalAllocatedBytes(precise: true);
        var start = Stopwatch.GetTimestamp();
        for (var j = 0; j < 100; j++) render();
        samples.Add(new { version = labels[index], warmup = i < 0, round = i + 3,
            renderMs = Stopwatch.GetElapsedTime(start).TotalMilliseconds / 100,
            allocatedBytes = (GC.GetTotalAllocatedBytes(precise: true) - allocated) / 100 });
    }
}
Console.WriteLine(JsonSerializer.Serialize(samples, new JsonSerializerOptions { WriteIndented = true }));

Action CreateRender(string path, bool editable)
{
    var method = new RendererContext(path).LoadFromAssemblyPath(path).GetType("TeXeed.Mac.Bridge.MarkdownPreview")!
        .GetMethod("Render", BindingFlags.Static | BindingFlags.NonPublic)!;
    object[] input = method.GetParameters().Length == 1 ? [fixture] : [fixture, editable];
    return () => method.Invoke(null, input);
}

sealed class RendererContext(string path) : AssemblyLoadContext
{
    private readonly AssemblyDependencyResolver resolver = new(path);
    protected override Assembly? Load(AssemblyName name) => resolver.ResolveAssemblyToPath(name) is { } local ? LoadFromAssemblyPath(local) : null;
}
