using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;
using TeXeed.App.Services;

namespace TeXeed.App.AI;

internal sealed class AiRevisionConflict() : IOException("其他窗口已更新此目录的 AI 会话。请保留当前草稿，重新打开项目后再保存。");
internal sealed record AiTurnBody(List<AiTurn> Turns, List<AiTurn> InheritedTurns)
{
    internal string? SourceDigest { get; set; }
}
internal sealed record AiBodySummary(string[] TurnIds, string[] RevisedTurnIds, int InheritedCount, DateTimeOffset? LastSend, long SentPdfBytes);
internal sealed record AiDeferredBody(string Path, string Id, AiBodySummary Summary)
{
    internal AiTurnBody Read()
    {
        using var db = new AiNotebookDatabase(Path);
        return ReadInTransaction(db);
    }

    internal AiTurnBody ReadInTransaction(AiNotebookDatabase db)
    {
        var json = db.Read("SELECT body FROM transcripts WHERE id=?", Id)
            ?? throw new InvalidDataException("找不到会话正文：" + Id);
        var body = JsonSerializer.Deserialize<AiTurnBody>(json) ?? throw new InvalidDataException("会话正文无效。");
        body.SourceDigest = db.Read("SELECT digest FROM transcripts WHERE id=?", Id);
        return body;
    }
}

internal sealed record AiReadingText(string Segment, string Revision, int Offset, int Length, double Y, double Width);
internal sealed record AiReadingPosition(double Offset, string? TurnId, double TurnOffset)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public AiReadingText? Text { get; init; }
    internal static AiReadingPosition From(AiConversation c) => new(c.ReadingOffset, c.ReadingTurnId, c.ReadingTurnOffset) { Text = c.ReadingText };
    internal void Apply(AiConversation c) { c.ReadingOffset = Offset; c.ReadingTurnId = TurnId; c.ReadingTurnOffset = TurnOffset; c.ReadingText = Text; }
}

internal static partial class AiStorage
{
    private sealed record Row(AiConversation Header, AiBodySummary Body);
    private sealed record Catalog(string ActiveConversationId, List<Row> Conversations, Dictionary<string, JsonElement>? AdditionalData);
    internal static string NotebookPath(string project) => Path.ChangeExtension(LegacyPath(project), ".db");
    internal static string PositionPath(string project, string id) => NotebookPath(project) + "." + Hash(id) + ".position";

    internal static void SavePosition(string project, string id, AiReadingPosition position)
    {
        var path = PositionPath(project, id);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = File.Create(temp)) { JsonSerializer.Serialize(stream, position); stream.Flush(true); }
            AtomicFile.Replace(temp, path);
        }
        finally { File.Delete(temp); }
    }

    internal static AiNotebook Load(string project) => Load(project, lazy: false);
    internal static AiNotebook Load(string project, bool lazy)
    {
        var path = NotebookPath(project);
        if (!File.Exists(path))
        {
            var legacy = LegacyPath(project);
            var previous = LoadLegacy(project, legacy);
            if (File.Exists(legacy)) previous.RequiresSave = true;
            return previous;
        }
        using var db = new AiNotebookDatabase(path);
        db.Execute("BEGIN");
        var json = db.Read("SELECT value FROM catalog WHERE id=1") ?? throw new InvalidDataException("缺少会话目录。");
        var index = JsonSerializer.Deserialize<Catalog>(json) ?? throw new InvalidDataException("无法读取会话目录。");
        var book = new AiNotebook { ActiveConversationId = index.ActiveConversationId, AdditionalData = index.AdditionalData };
        book.StorageRevision = db.Read("SELECT value FROM catalog WHERE id=3");
        db.Execute("COMMIT");
        foreach (var row in index.Conversations)
        {
            var c = row.Header;
            c.DeferredBody = new(path, c.Id, row.Body);
            if (AtomicFile.ReadTextIfPresent(PositionPath(project, c.Id)) is { } saved)
                JsonSerializer.Deserialize<AiReadingPosition>(saved)?.Apply(c);
            book.Conversations.Add(c);
        }
        AiTurnCheckpoint.Recover(project, book);
        if (!lazy)
            foreach (var c in book.Conversations)
                if (c.DeferredBody is { } source && c.InstallBody(source.Read())) book.RequiresSave = true;
        return book;
    }

    internal static void Save(string project, AiNotebook book)
    {
        var path = NotebookPath(project);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var create = !File.Exists(path);
        var target = create ? path + "." + Guid.NewGuid().ToString("N") + ".tmp" : path;
        var removed = new List<string>();
        var revision = book.StorageRevision;
        var directoryStore = ProjectIdentity.IsWorkspace(project);
        try
        {
            using (var db = new AiNotebookDatabase(target, true))
            {
                db.Execute("BEGIN IMMEDIATE");
                if (create)
                {
                    db.Execute("CREATE TABLE catalog(id INTEGER PRIMARY KEY,value TEXT NOT NULL)");
                    db.Execute("CREATE TABLE changed_quotes(owner TEXT, citing TEXT, entry TEXT, PRIMARY KEY(owner,citing,entry))");
                    db.Execute("CREATE TABLE transcripts(id TEXT PRIMARY KEY,digest TEXT NOT NULL,body TEXT NOT NULL)");
                }
                // A stale second window must never prune a newer directory snapshot.
                if (directoryStore && db.Read("SELECT value FROM catalog WHERE id=3") != revision)
                    throw new AiRevisionConflict();
                db.Execute("CREATE TEMP TABLE retained(id TEXT PRIMARY KEY)");
                var changedBodies = new HashSet<string>();
                var rows = new List<Row>();
                foreach (var c in book.Conversations)
                {
                    db.Execute("INSERT INTO retained VALUES(?)", c.Id);
                    AiBodySummary summary;
                    if (c.DeferredBody is { } deferred && deferred.Path == path && !create)
                        summary = deferred.Summary;
                    else
                    {
                        c.Materialize();
                        var json = JsonSerializer.Serialize(new AiTurnBody(c.Turns, c.InheritedTurns));
                        var digest = Hash(json);
                        c.SourceDigest = digest;
                        if (db.Read("SELECT digest FROM transcripts WHERE id=?", c.Id) != digest)
                        {
                            db.Execute("INSERT OR REPLACE INTO transcripts VALUES(?,?,?)", c.Id, digest, json);
                            changedBodies.Add(c.Id);
                        }
                        summary = c.DescribeBody();
                    }
                    var header = c.Header();
                    if (header.ReadingOffset != 0 || header.ReadingTurnId is not null)
                    {
                        if (!File.Exists(PositionPath(project, c.Id))) SavePosition(project, c.Id, AiReadingPosition.From(c));
                        header.ReadingOffset = header.ReadingTurnOffset = 0;
                        header.ReadingTurnId = null;
                    }
                    rows.Add(new(header, summary));
                }
                while (db.Read("SELECT id FROM transcripts WHERE id NOT IN (SELECT id FROM retained) LIMIT 1") is { } obsolete)
                {
                    db.Execute("DELETE FROM transcripts WHERE id=?", obsolete);
                    removed.Add(obsolete);
                }
                if (changedBodies.Count > 0 || removed.Count > 0) UpdateQuotations(db, book, changedBodies);
                var catalog = JsonSerializer.Serialize(new Catalog(book.ActiveConversationId, rows, book.AdditionalData));
                var catalogChanged = db.Read("SELECT value FROM catalog WHERE id=1") != catalog;
                if (directoryStore && (catalogChanged || changedBodies.Count != 0 || removed.Count != 0))
                {
                    revision = Guid.NewGuid().ToString("N");
                    db.Execute("INSERT OR REPLACE INTO catalog VALUES(3,?)", revision);
                }
                if (catalogChanged)
                    db.Execute("INSERT OR REPLACE INTO catalog VALUES(1,?)", catalog);
                db.Execute("COMMIT");
            }
            if (create)
            {
                try { File.Move(target, path); }
                catch (IOException) when (directoryStore && File.Exists(path)) { throw new AiRevisionConflict(); }
            }
            book.StorageRevision = revision;
            foreach (var id in removed)
            {
                try { File.Delete(PositionPath(project, id)); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                { System.Diagnostics.Trace.TraceWarning("无法移除已删除会话的阅读位置：{0}", ex.Message); }
            }
            AiTurnCheckpoint.RetireSaved(project, book);
        }
        finally { if (create) File.Delete(target); }
    }
}
