namespace TeXeed.App.AI;

internal static class AiAgentPrompt
{
    internal const string WorkspaceTaskInstructions = BuiltInPrompts.WorkspaceTask;

    internal const string ProjectDiscoveryInstructions = BuiltInPrompts.ProjectDiscovery;

    private const string WindowsCommandAndDecisionInstructions = BuiltInPrompts.WindowsCommandAndDecision;

    internal const string PreciseEditingInstructions = BuiltInPrompts.PreciseEditing;

    internal const string VerificationAndDataInstructions = BuiltInPrompts.VerificationAndData;

    internal const string Instructions = WorkspaceTaskInstructions + "\n\n" + ProjectDiscoveryInstructions + "\n\n" +
        WindowsCommandAndDecisionInstructions + "\n\n" + PreciseEditingInstructions + "\n\n" + VerificationAndDataInstructions;
}
