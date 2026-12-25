namespace TeXeed.App.AI;

public enum AiPermission { FullAccess, AskBeforeShell, ReadOnly }

internal sealed record AiPermissionChoice(AiPermission Value, string Name, string Description)
{
    public override string ToString() => Name;
    internal static readonly AiPermissionChoice[] Choices =
    [
        new(AiPermission.FullAccess, "完全访问", "按明确指令直接改稿。自动执行命令、修改文件、访问网络，使用当前 Windows 用户权限。"),
        new(AiPermission.AskBeforeShell, "执行前询问", "保存 AI 会话改稿及执行 Shell 命令前确认。项目源码编辑、保存和编译自动执行。"),
        new(AiPermission.ReadOnly, "只读", "仅使用项目读取与搜索工具；禁止修改、保存、编译及 Shell。")
    ];
    internal static bool Allows(AiPermission permission, string tool) => permission switch
    {
        AiPermission.FullAccess or AiPermission.AskBeforeShell => tool is "ask_user" or "list_files" or "list_directory" or "read_source" or "search_source" or "replace_source" or "create_source" or "save_project" or "compile_project" or "shell" or "list_attachments" or "list_attachment_directory" or "read_attachment" or "read_attachment_media" or "search_attachments",
        _ => tool is "ask_user" or "list_files" or "list_directory" or "read_source" or "search_source" or "list_attachments" or "list_attachment_directory" or "read_attachment" or "read_attachment_media" or "search_attachments"
    };
    internal static string Instructions(AiPermission permission) => permission switch
    {
        AiPermission.FullAccess => BuiltInPrompts.WindowsFullAccess,
        AiPermission.AskBeforeShell => BuiltInPrompts.WindowsConfirmCommands,
        _ => BuiltInPrompts.WindowsReadOnly
    };
}
