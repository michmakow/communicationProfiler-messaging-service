using System.IO;
using System.Text;
using CommunicationProfiler.Messaging.Application.Contracts;
using CommunicationProfiler.Messaging.Application.Interfaces;
using CommunicationProfiler.Messaging.Infrastructure.Configuration;
using MailKit.Net.Smtp;
using MailKit.Security;
using Microsoft.Extensions.Options;
using MimeKit;

namespace CommunicationProfiler.Messaging.Infrastructure.Email;

public sealed class SmtpFeedbackEmailService : IFeedbackEmailService
{
    private const string MissingSettingsMessage = "SMTP settings are missing or incomplete.";
    private const string FeedbackSubject = "CommunicationProfiler feedback";
    private readonly SmtpOptions _smtpOptions;

    public SmtpFeedbackEmailService(
        IOptions<SmtpOptions> smtpOptions)
    {
        _smtpOptions = smtpOptions?.Value ?? throw new ArgumentNullException(nameof(smtpOptions));
    }

    public async Task SendFeedbackAsync(FeedbackSubmission feedback, CancellationToken ct = default)
    {
        if (feedback is null) throw new ArgumentNullException(nameof(feedback));
        ct.ThrowIfCancellationRequested();

        if (string.IsNullOrWhiteSpace(_smtpOptions.Host)
            || string.IsNullOrWhiteSpace(_smtpOptions.FromAddress)
            || string.IsNullOrWhiteSpace(_smtpOptions.ToAddress))
        {
            throw new InvalidOperationException(MissingSettingsMessage);
        }

        var message = new MimeMessage();
        message.From.Add(new MailboxAddress(_smtpOptions.FromName, _smtpOptions.FromAddress));
        message.To.Add(MailboxAddress.Parse(_smtpOptions.ToAddress));
        message.Subject = FeedbackSubject;

        var builder = new BodyBuilder
        {
            TextBody = BuildBody(feedback)
        };

        foreach (var attachment in feedback.Attachments)
        {
            ct.ThrowIfCancellationRequested();
            var fileName = NormalizeFileName(attachment.FileName);
            var contentType = ResolveContentType(attachment.ContentType);
            builder.Attachments.Add(fileName, attachment.Content, contentType);
        }

        message.Body = builder.ToMessageBody();

        using var client = new SmtpClient();
        var secureSocketOptions = ResolveSecureSocketOptions(_smtpOptions);
        await client.ConnectAsync(_smtpOptions.Host, _smtpOptions.Port, secureSocketOptions, ct);
        if (!string.IsNullOrWhiteSpace(_smtpOptions.UserName))
        {
            await client.AuthenticateAsync(_smtpOptions.UserName, _smtpOptions.Password, ct);
        }

        await client.SendAsync(message, ct);
        await client.DisconnectAsync(true, ct);
    }

    private static string NormalizeFileName(string fileName)
    {
        var name = Path.GetFileName(fileName ?? string.Empty);
        if (string.IsNullOrWhiteSpace(name))
        {
            return "attachment";
        }

        return name.Replace('\\', '_').Replace('/', '_');
    }

    private static string BuildBody(FeedbackSubmission feedback)
    {
        var builder = new StringBuilder();
        builder.AppendLine("Feedback submission");
        builder.AppendLine($"UserId: {feedback.UserId}");
        builder.AppendLine($"Stars: {feedback.Stars?.ToString() ?? "n/a"}");
        builder.AppendLine("Message:");
        builder.AppendLine(string.IsNullOrWhiteSpace(feedback.Message) ? "(empty)" : feedback.Message);
        builder.AppendLine("Attachments:");
        if (feedback.Attachments.Count == 0)
        {
            builder.AppendLine("(none)");
        }
        else
        {
            foreach (var attachment in feedback.Attachments)
            {
                var size = attachment.Content?.Length ?? 0;
                builder.AppendLine($"{attachment.FileName} ({attachment.ContentType}, {size} bytes)");
            }
        }
        builder.AppendLine($"SentAtUtc: {DateTime.UtcNow:O}");
        return builder.ToString();
    }

    private static ContentType ResolveContentType(string contentType)
    {
        if (!string.IsNullOrWhiteSpace(contentType)
            && ContentType.TryParse(contentType, out var parsed))
        {
            return parsed;
        }

        return new ContentType("application", "octet-stream");
    }

    private static SecureSocketOptions ResolveSecureSocketOptions(SmtpOptions options)
    {
        if (!options.UseSsl)
        {
            return SecureSocketOptions.None;
        }

        return options.Port == 465 ? SecureSocketOptions.SslOnConnect : SecureSocketOptions.StartTls;
    }
}
