using CommunicationProfiler.Messaging.API.Requests;
using CommunicationProfiler.Messaging.Application.Contracts;
using CommunicationProfiler.Messaging.Application.Interfaces;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.Logging;

namespace CommunicationProfiler.Messaging.API.Controllers;

[ApiController]
[Route("api/[controller]")]
public sealed class FeedbackController(
    IFeedbackEmailService feedbackEmailService,
    ILogger<FeedbackController> logger) : ControllerBase
{
    private const string SendFeedbackLog = "Sending feedback for UserId {UserId} with Stars {Stars}.";
    private const string SendFeedbackSuccessLog = "Sent feedback for UserId {UserId}.";
    private readonly IFeedbackEmailService _feedbackEmailService = feedbackEmailService ?? throw new ArgumentNullException(nameof(feedbackEmailService));
    private readonly ILogger<FeedbackController> _logger = logger ?? throw new ArgumentNullException(nameof(logger));

    [HttpPost]
    [Consumes("multipart/form-data")]
    [ProducesResponseType(StatusCodes.Status202Accepted)]
    [ProducesResponseType(StatusCodes.Status400BadRequest)]
    public async Task<IActionResult> SendFeedback([FromForm] FeedbackRequest request, CancellationToken ct)
    {
        var message = string.IsNullOrWhiteSpace(request.Message) ? null : request.Message.Trim();
        var attachments = await ReadAttachmentsAsync(request.Images, ct);
        var payload = new FeedbackSubmission
        {
            UserId = request.UserId,
            Stars = request.Stars,
            Message = message,
            Attachments = attachments
        };

        _logger.LogInformation(SendFeedbackLog, request.UserId, request.Stars);
        await _feedbackEmailService.SendFeedbackAsync(payload, ct);
        _logger.LogInformation(SendFeedbackSuccessLog, request.UserId);

        return Accepted();
    }

    private static async Task<IReadOnlyList<FeedbackAttachment>> ReadAttachmentsAsync(
        IReadOnlyList<IFormFile> images,
        CancellationToken ct)
    {
        if (images.Count == 0)
        {
            return Array.Empty<FeedbackAttachment>();
        }

        var attachments = new List<FeedbackAttachment>(images.Count);
        foreach (var image in images)
        {
            if (image.Length <= 0)
            {
                continue;
            }

            await using var stream = new MemoryStream();
            await image.CopyToAsync(stream, ct);
            attachments.Add(new FeedbackAttachment
            {
                FileName = image.FileName,
                ContentType = string.IsNullOrWhiteSpace(image.ContentType)
                    ? "application/octet-stream"
                    : image.ContentType,
                Content = stream.ToArray()
            });
        }

        return attachments;
    }
}
