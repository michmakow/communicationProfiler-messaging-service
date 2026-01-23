namespace CommunicationProfiler.Messaging.Application.Contracts;

public sealed record FeedbackSubmission
{
    public long UserId { get; init; }

    public int? Stars { get; init; }

    public string? Message { get; init; }

    public IReadOnlyList<FeedbackAttachment> Attachments { get; init; } =
        Array.Empty<FeedbackAttachment>();
}
