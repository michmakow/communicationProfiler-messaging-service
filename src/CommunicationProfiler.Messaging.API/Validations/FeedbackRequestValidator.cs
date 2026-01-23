using CommunicationProfiler.Messaging.API.Requests;
using FluentValidation;

namespace CommunicationProfiler.Messaging.API.Validations;

public sealed class FeedbackRequestValidator : AbstractValidator<FeedbackRequest>
{
    private const string InvalidUserIdMessage = "UserId must be greater than 0.";
    private const string InvalidStarsMessage = "Stars must be between 1 and 5.";
    private const string EmptyFeedbackMessage = "Feedback must include stars, message, or images.";

    public FeedbackRequestValidator()
    {
        RuleFor(x => x).NotNull();

        RuleFor(x => x.UserId)
            .GreaterThan(0)
            .WithMessage(InvalidUserIdMessage);

        RuleFor(x => x.Stars)
            .InclusiveBetween(1, 5)
            .When(x => x.Stars.HasValue)
            .WithMessage(InvalidStarsMessage);

        RuleFor(x => x)
            .Must(HasContent)
            .WithMessage(EmptyFeedbackMessage)
            .When(x => x is not null);
    }

    private static bool HasContent(FeedbackRequest request)
    {
        if (request.Stars.HasValue)
        {
            return true;
        }

        if (!string.IsNullOrWhiteSpace(request.Message))
        {
            return true;
        }

        if (request.Images is null || request.Images.Count == 0)
        {
            return false;
        }

        return request.Images.Any(image => image is { Length: > 0 });
    }
}
