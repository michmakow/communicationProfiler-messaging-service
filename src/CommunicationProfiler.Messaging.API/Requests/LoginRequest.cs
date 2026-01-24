namespace CommunicationProfiler.Messaging.API.Requests;

public sealed record LoginRequest
{
    public long Number { get; init; }
}
