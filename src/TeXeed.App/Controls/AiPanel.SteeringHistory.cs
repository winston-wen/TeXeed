using TeXeed.App.AI;

namespace TeXeed.App.Controls;

public partial class AiPanel
{
    private static AiTurn AttachSteeringHistory(AiTurn turn, IReadOnlyList<AiFollowUpMessage> history) => AiSteeringHistory.Attach(turn, history);

    private static AiTurn WithSteeringContext(AiTurn turn, IReadOnlyList<AiFollowUpMessage> history) => AiSteeringHistory.WithContext(turn, history);
}
