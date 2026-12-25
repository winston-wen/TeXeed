using System.Reflection;
using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using System.Text;

// Inspect the normal build output without loading Windows or macOS runtime dependencies.
if (args.Length != 2 || args[0] is not ("windows" or "macos") || !File.Exists(args[1]))
{
    Console.Error.WriteLine("dotnet run --project prompts/tests -- <windows|macos> <compiled DLL>");
    return 2;
}

var expected = new Dictionary<string, string>(StringComparer.Ordinal);
foreach (var name in new[] { "common", args[0] })
{
    using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name + ".sha256")!;
    using var reader = new StreamReader(stream);
    while (reader.ReadLine() is { } line)
    {
        if (line.StartsWith('#') || line.Length == 0) continue;
        var pair = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        expected.Add(pair[1], pair[0]);
    }
}

using var file = File.OpenRead(args[1]);
using var pe = new PEReader(file);
var metadata = pe.GetMetadataReader();
var checkedCount = 0;
var failed = false;
foreach (var typeHandle in metadata.TypeDefinitions)
{
    var type = metadata.GetTypeDefinition(typeHandle);
    var ns = metadata.GetString(type.Namespace);
    if (ns is not ("TeXeed.App.AI" or "TeXeed.Mac.Bridge")) continue;
    var typeName = metadata.GetString(type.Name);
    foreach (var fieldHandle in type.GetFields())
    {
        var field = metadata.GetFieldDefinition(fieldHandle);
        var key = typeName + "." + metadata.GetString(field.Name);
        if (!expected.TryGetValue(key, out var hash) || field.GetDefaultValue().IsNil) continue;
        var value = metadata.GetConstant(field.GetDefaultValue());
        if (value.TypeCode != ConstantTypeCode.String) continue;
        var text = Encoding.Unicode.GetString(metadata.GetBlobBytes(value.Value));
        var actual = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(text)));
        expected.Remove(key);
        checkedCount++;
        if (actual == hash) continue;
        failed = true;
        Console.Error.WriteLine($"{key} changed (UTF-8 SHA-256 {actual})");
    }
}
foreach (var key in expected.Keys) Console.Error.WriteLine($"Missing prompt constant {key}");
if (failed || expected.Count != 0 || checkedCount == 0) return 1;
Console.WriteLine($"PASS {args[0]}: {checkedCount} compiled prompt fingerprints");
return 0;
