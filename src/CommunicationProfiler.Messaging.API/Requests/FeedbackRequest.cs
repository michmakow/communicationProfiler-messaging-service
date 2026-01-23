using Microsoft.AspNetCore.Http;

namespace CommunicationProfiler.Messaging.API.Requests;

public sealed record FeedbackRequest
{
    public long UserId { get; init; }

    public int? Stars { get; init; }

    public string? Message { get; init; }

    public List<IFormFile> Images { get; init; } = new();
}
