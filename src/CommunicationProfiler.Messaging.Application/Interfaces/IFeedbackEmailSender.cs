using CommunicationProfiler.Messaging.Application.Contracts;

namespace CommunicationProfiler.Messaging.Application.Interfaces;

public interface IFeedbackEmailService
{
    Task SendFeedbackAsync(FeedbackSubmission feedback, CancellationToken ct = default);
}
