using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace TeXeed.App.AI;

// Windows supplies SQLite. Each operation owns its connection and finalizes its statements.
internal sealed class AiNotebookDatabase : IDisposable
{
    private nint _db;
    private const string Library = "winsqlite3";
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern int sqlite3_open_v2(byte[] path, out nint db, int flags, nint vfs);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern int sqlite3_close(nint db);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern nint sqlite3_errmsg(nint db);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern int sqlite3_busy_timeout(nint db, int milliseconds);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern int sqlite3_prepare_v2(nint db, byte[] sql, int bytes, out nint stmt, nint tail);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern int sqlite3_bind_text(nint stmt, int index, byte[] text, int bytes, nint destructor);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern int sqlite3_step(nint stmt);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern nint sqlite3_column_text(nint stmt, int index);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern int sqlite3_column_bytes(nint stmt, int index);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] private static extern int sqlite3_finalize(nint stmt);
    private static byte[] Utf8(string value) => Encoding.UTF8.GetBytes(value + '\0');

    internal AiNotebookDatabase(string path, bool write = false)
    {
        var code = sqlite3_open_v2(Utf8(path), out _db, write ? 6 : 1, 0);
        try { Check(code); Check(sqlite3_busy_timeout(_db, 5000)); }
        catch { Dispose(); throw; }
    }

    private void Check(int code)
    {
        if (code != 0) throw new IOException($"会话数据库读写失败 ({code}) " + Marshal.PtrToStringUTF8(sqlite3_errmsg(_db)));
    }

    private nint Prepare(string sql, string[] args)
    {
        Check(sqlite3_prepare_v2(_db, Utf8(sql), -1, out var stmt, 0));
        try
        {
            for (var i = 0; i < args.Length; i++)
            {
                var value = Utf8(args[i]);
                Check(sqlite3_bind_text(stmt, i + 1, value, value.Length - 1, -1));
            }
            return stmt;
        }
        catch { sqlite3_finalize(stmt); throw; }
    }

    internal string? Read(string sql, params string[] args)
    {
        var stmt = Prepare(sql, args);
        try
        {
            var code = sqlite3_step(stmt);
            if (code == 101) return null;
            if (code != 100) Check(code);
            return Marshal.PtrToStringUTF8(sqlite3_column_text(stmt, 0), sqlite3_column_bytes(stmt, 0));
        }
        finally { sqlite3_finalize(stmt); }
    }

    internal void Execute(string sql, params string[] args)
    {
        var stmt = Prepare(sql, args);
        try { var code = sqlite3_step(stmt); if (code != 101) Check(code); }
        finally { sqlite3_finalize(stmt); }
    }

    public void Dispose() { if (_db != 0) { sqlite3_close(_db); _db = 0; } }
}
