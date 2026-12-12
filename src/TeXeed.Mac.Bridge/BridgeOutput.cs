using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading.Channels;

namespace TeXeed.Mac.Bridge;

internal sealed class BridgeOutput
{
    private static readonly byte[] Newline = [10];
    private readonly Channel<ProgressFrame> progress = Channel.CreateBounded<ProgressFrame>(new BoundedChannelOptions(128)
    {
        SingleReader = true,
        SingleWriter = true
    });
    private readonly Task writer;
    private readonly JsonSerializerOptions options;
    private object? result;
    private bool acceptsProgress = true;

    internal BridgeOutput(JsonSerializerOptions options)
    {
        this.options = options;
        writer = Task.Run(WriteAsync);
    }

    internal void Publish(ProgressFrame frame)
    {
        // Preserve a consistent prefix if a reader stops keeping up. The final
        // persisted snapshot supersedes all provisional text.
        if (acceptsProgress && !progress.Writer.TryWrite(frame)) acceptsProgress = false;
    }

    // A host operation has a matching reply. It cannot be dropped with transient progress.
    internal ValueTask PublishRequiredAsync(ProgressFrame frame, CancellationToken token)
        => progress.Writer.WriteAsync(frame, token);

    internal async Task CompleteAsync(object finalResult)
    {
        result = finalResult;
        progress.Writer.TryComplete();
        try { await writer.WaitAsync(TimeSpan.FromSeconds(3)); }
        catch (Exception error) when (error is IOException or TimeoutException) { }
    }

    private async Task WriteAsync()
    {
        var destination = Console.OpenStandardOutput();
        async Task WriteFrameAsync(object value)
        {
            await JsonSerializer.SerializeAsync(destination, value, options);
            await destination.WriteAsync(Newline);
            await destination.FlushAsync();
        }
        await foreach (var frame in progress.Reader.ReadAllAsync()) await WriteFrameAsync(frame);
        if (result is not null) await WriteFrameAsync(result);
    }

    internal sealed record QuestionCheckpoint(string Text, bool ContainsReferences,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] object? SentQuestion = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] object[]? References = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] string? SentTime = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] object? PendingReferences = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] object? PendingAttachments = null);

    internal sealed record ProgressFrame(string Event, string Text,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] string? Id = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] bool? Append = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] bool? Reset = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] string? Details = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] string? DisplayTime = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] QuestionCheckpoint? Question = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] object? Notebook = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] IReadOnlyDictionary<string, object>? PracticeForms = null);
}
